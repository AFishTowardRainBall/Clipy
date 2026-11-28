//
//  MenuSearchCoordinator.swift
//  Clipy
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit
import Dependencies
import Sharing

/// Drives the search panel that replaces the native menu when the search bar
/// is enabled. Menu items built by `NSMenuBuilder` are bridged into panel rows;
/// folder rows switch the panel to the folder contents and bottom action items
/// stay at the end of the results.
final class MenuSearchCoordinator {

    // MARK: - Constants

    private static let maximumHistoryResults = 10
    private static let maximumSnippetResults = 10
    private static let debounceInterval: Duration = .milliseconds(150)

    // MARK: - Properties

    private let builder: NSMenuBuilder
    private var panelController: ClipboardSearchPanelController?
    private var searchTask: Task<Void, Never>?
    private var query = ""
    private var initialRows: [ClipboardPanelRow] = []
    private var bottomRows: [ClipboardPanelRow] = []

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

    /// Lazily creates the panel controller on the main actor.
    @MainActor
    private func searchPanel() -> ClipboardSearchPanelController {
        if let panelController { return panelController }
        let controller = ClipboardSearchPanelController()
        panelController = controller
        return controller
    }

    // MARK: - Presenting

    @MainActor
    func popUpPanel(for menu: NSMenu?, at point: NSPoint = NSEvent.mouseLocation) {
        guard let menu else { return }
        searchTask?.cancel()
        query = ""

        let snapshot = menu.items
        initialRows = makeRows(from: snapshot)
        let bottomStart = snapshot.firstIndex(where: \.isBottomActionItem)
        let separatorStart = bottomStart
            .map { $0 > 0 && snapshot[$0 - 1].isSeparatorItem ? $0 - 1 : $0 }
        bottomRows = separatorStart.map { makeRows(from: Array(snapshot[$0...])) } ?? []

        let panel = searchPanel()
        panel.onTextChange = { [weak self] text in
            self?.handleTextChange(text)
        }
        panel.onOpenRows = { [weak self] rows in
            self?.searchPanel().present(rows: rows)
        }
        panel.show(at: point, rows: initialRows)
    }

    // MARK: - Rows

    @MainActor
    private func makeRows(from items: [NSMenuItem]) -> [ClipboardPanelRow] {
        items.compactMap { item -> ClipboardPanelRow? in
            if item.isSeparatorItem { return .separator }
            if item.isSectionHeader { return .sectionHeader(item.title) }

            let title = item.attributedTitle?.string ?? item.title
            if let submenu = item.submenu, item.action == nil {
                let folderRows = makeRows(from: submenu.items)
                return .item(
                    title: title,
                    isEnabled: true,
                    onSelect: { [weak self] in
                        self?.searchPanel().present(rows: folderRows)
                    }
                )
            }
            return .item(
                title: title,
                isEnabled: item.isEnabled,
                onSelect: { [weak self] in self?.perform(item) }
            )
        }
    }

    // MARK: - Search

    @MainActor
    private func handleTextChange(_ rawQuery: String) {
        searchTask?.cancel()
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = query
        if query.isEmpty {
            searchPanel().applyRows(initialRows)
            return
        }

        let sortsByCreatedAt = !reordersClipsAfterPasting
        let includesThumbnailAsset = showsImagesInMenu || showsColorPreviewInMenu
        let historyRepository = pasteboardHistoryRepository
        let snippetRepository = self.snippetRepository
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.debounceInterval)
            guard !Task.isCancelled, let self, self.query == query else { return }
            async let histories = Self.searchHistories(
                query,
                sortsByCreatedAt: sortsByCreatedAt,
                includesThumbnailAsset: includesThumbnailAsset,
                repository: historyRepository
            )
            async let snippets = Self.searchSnippets(query, repository: snippetRepository)
            let results = await (histories: histories, snippets: snippets)
            guard !Task.isCancelled, self.query == query else { return }
            self.applySearchResults(results.histories, snippets: results.snippets)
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

    // MARK: - Search Results

    @MainActor
    private func applySearchResults(
        _ histories: [PasteboardHistoryDetail],
        snippets: [SnippetSearchResult]
    ) {
        var items: [NSMenuItem] = []
        if histories.isEmpty && snippets.isEmpty {
            items.append(makeNoResultsItem())
        } else {
            var listNumber = builder.firstItemNumber
            for (index, detail) in histories.enumerated() {
                items.append(
                    builder.makeClipMenuItem(detail, index: index, listNumber: listNumber, font: .menuFont(ofSize: 0))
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
                            font: .menuFont(ofSize: 0)
                        )
                    )
                    listNumber += 1
                }
            }
        }

        var rows = makeRows(from: items)
        rows.append(contentsOf: bottomRows)
        searchPanel().applyRows(rows)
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

    // MARK: - Actions

    /// Runs after the panel restored focus to the previous frontmost app so
    /// simulated Cmd+V pastes land in the right place.
    @MainActor
    private func perform(_ item: NSMenuItem) {
        guard let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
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