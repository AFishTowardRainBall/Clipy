//
//  MenuSearchCoordinator.swift
//  Clipy
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit
import Combine
import Dependencies
import Sharing

/// Builds and owns the in-menu search state for every prepared menu.
///
/// Each registered menu takes a snapshot of its initial items. Tracking a menu
/// resets it to the snapshot and focuses the search field; typing filters the
/// items down to the matching histories and snippets while keeping the bottom
/// action items in place.

final class MenuSearchCoordinator {

    // MARK: - Constants

    private static let maximumHistoryResults = 10
    private static let maximumSnippetResults = 10
    private static let debounceInterval: Duration = .milliseconds(150)

    // MARK: - Properties

    private let builder: NSMenuBuilder
    private var contexts: [ObjectIdentifier: Context] = [:]

    @Dependency(\.pasteboardHistoryRepository)
    private var pasteboardHistoryRepository
    @Dependency(\.snippetRepository)
    private var snippetRepository

    @Shared(.reordersClipsAfterPasting)
    private var reordersClipsAfterPasting
    @Shared(.showsImagesInMenu)
    private var showsImagesInMenu
    @Shared(.showsColorPreviewInMenu)
    private var showsColorPreviewInMenu

    // MARK: - Initialization

    init(builder: NSMenuBuilder) {
        self.builder = builder
    }

    // MARK: - Registration

    /// Drops the contexts of menus that are no longer prepared.
    @MainActor
    func prepareForRegistration() {
        contexts.removeAll()
    }

    @MainActor
    func register(menu: NSMenu) {
        let snapshot = menu.items
        guard let searchItem = snapshot.first,
              let searchField = searchItem.view as? MenuSearchField
        else { return }

        let bottomStart = snapshot.firstIndex(where: \.isBottomActionItem)
        let separatorStart = bottomStart
            .map { $0 > 0 && snapshot[$0 - 1].isSeparatorItem ? $0 - 1 : $0 }
        let bottomItems = separatorStart.map { Array(snapshot[$0...]) } ?? []

        let context = Context(
            menu: menu,
            searchItem: searchItem,
            searchField: searchField,
            snapshot: snapshot,
            bottomItems: bottomItems
        )
        context.searchField.onTextChange = { [weak self, weak context] in
            self?.handleTextChange(of: context)
        }
        NotificationCenter.default
            .publisher(for: NSMenu.didBeginTrackingNotification, object: menu)
            .sink { [weak self, weak context] _ in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.reset(context)
                }
            }
            .store(in: &context.cancellables)

        contexts[ObjectIdentifier(menu)] = context
    }

    // MARK: - Search

    @MainActor
    private func reset(_ context: Context?) {
        guard let context else { return }
        context.searchTask?.cancel()
        context.searchTask = nil
        context.query = ""
        context.searchField.stringValue = ""
        replaceItems(of: context, with: context.snapshot)
        highlightFirstSelectableItem(in: context.menu)
    }

    @MainActor
    private func handleTextChange(of context: Context?) {
        guard let context else { return }
        context.searchTask?.cancel()
        let query = context.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        context.query = query
        if query.isEmpty {
            replaceItems(of: context, with: context.snapshot)
            return
        }

        let sortsByCreatedAt = !reordersClipsAfterPasting
        let includesThumbnailAsset = showsImagesInMenu || showsColorPreviewInMenu
        let historyRepository = pasteboardHistoryRepository
        let snippetRepository = self.snippetRepository
        context.searchTask = Task { [weak self, weak context] in
            try? await Task.sleep(for: Self.debounceInterval)
            guard !Task.isCancelled, let self, let context, context.query == query else { return }
            async let histories = Self.searchHistories(
                query,
                sortsByCreatedAt: sortsByCreatedAt,
                includesThumbnailAsset: includesThumbnailAsset,
                repository: historyRepository
            )
            async let snippets = Self.searchSnippets(query, repository: snippetRepository)
            let results = await (histories: histories, snippets: snippets)
            guard !Task.isCancelled, context.query == query else { return }
            self.rebuild(context, histories: results.histories, snippets: results.snippets)
        }
    }

    @concurrent
    nonisolated private static func searchHistories(
        _ query: String,
        sortsByCreatedAt: Bool,
        includesThumbnailAsset: Bool,
        repository: any PasteboardHistoryRepositoryProtocol
    ) async -> [PasteboardHistoryDetail] {
        repository.searchHistoryDetails(
            query: query,
            sortsByCreatedAt: sortsByCreatedAt,
            includesThumbnailAsset: includesThumbnailAsset,
            limit: maximumHistoryResults
        )
    }

    @concurrent
    nonisolated private static func searchSnippets(
        _ query: String,
        repository: any SnippetRepositoryProtocol
    ) async -> [SnippetSearchResult] {
        repository.searchSnippets(query: query, folderID: nil, limit: maximumSnippetResults)
    }

    // MARK: - Rebuilding

    @MainActor
    private func rebuild(
        _ context: Context,
        histories: [PasteboardHistoryDetail],
        snippets: [SnippetSearchResult]
    ) {
        var items: [NSMenuItem] = [context.searchItem]
        if histories.isEmpty && snippets.isEmpty {
            items.append(makeNoResultsItem())
        } else {
            var listNumber = context.searchField.firstHistoryItemNumber
            for (index, detail) in histories.enumerated() {
                items.append(
                    builder.makeClipMenuItem(detail, index: index, listNumber: listNumber, font: context.menu.font)
                )
                listNumber += 1
            }
            if !snippets.isEmpty {
                items.append(.separator())
                items.append(.sectionHeader(title: String(localized: .snippet)))
                for match in snippets {
                    items.append(
                        builder.makeSnippetMenuItem(
                            match.snippet,
                            folderTitle: match.folderTitle,
                            listNumber: listNumber,
                            font: context.menu.font
                        )
                    )
                    listNumber += 1
                }
            }
        }
        if !context.bottomItems.isEmpty {
            items.append(.separator())
            items.append(contentsOf: context.bottomItems)
        }
        replaceItems(of: context, with: items)
        highlightFirstSelectableItem(in: context.menu)
    }

    @MainActor
    private func highlightFirstSelectableItem(in menu: NSMenu) {
        let selector = NSSelectorFromString("highlightItem:")
        guard menu.responds(to: selector) else { return }
        let first = menu.items.first { item in
            !item.isSeparatorItem && !item.isHidden && item.isEnabled
                && (item.action != nil || item.submenu != nil)
        }
        menu.perform(selector, with: first)
    }

    @MainActor
    private func makeNoResultsItem() -> NSMenuItem {
        let title = String(localized: .noSearchResults)
        let item = NSMenuItem(title: title, action: nil)
        item.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        item.isEnabled = false
        return item
    }

    @MainActor
    private func replaceItems(of context: Context, with items: [NSMenuItem]) {
        let menu = context.menu
        menu.removeAllItems()
        for item in items {
            menu.addItem(item)
        }
        context.searchField.focusIfNeeded()
    }
}

// MARK: - Context

private extension MenuSearchCoordinator {
    @MainActor
    final class Context {
        let menu: NSMenu
        let searchItem: NSMenuItem
        let searchField: MenuSearchField
        let snapshot: [NSMenuItem]
        let bottomItems: [NSMenuItem]
        var cancellables: Set<AnyCancellable> = []
        var query = ""
        var searchTask: Task<Void, Never>?

        init(
            menu: NSMenu,
            searchItem: NSMenuItem,
            searchField: MenuSearchField,
            snapshot: [NSMenuItem],
            bottomItems: [NSMenuItem]
        ) {
            self.menu = menu
            self.searchItem = searchItem
            self.searchField = searchField
            self.snapshot = snapshot
            self.bottomItems = bottomItems
        }
    }
}

// MARK: - NSMenuItem Extensions

private extension NSMenuItem {
    /// Bottom action items (clear history, edit snippets, settings, quit) carry
    /// an action without a represented object, unlike clip and snippet items.
    var isBottomActionItem: Bool {
        !isSeparatorItem && !isHidden && action != nil && submenu == nil && representedObject == nil
    }
}