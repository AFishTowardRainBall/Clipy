//
//  MenuManager.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Created by Econa77 on 2016/03/08.
//
//  Copyright © 2015-2026 Clipy Project.
//

import Cocoa
import Combine
import Dependencies
import Sharing

final class MenuManager: NSObject {

    // MARK: - Properties
    private lazy var statusBarItem: NSStatusItem = {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.toolTip = Bundle.main.appName
        item.button?.target = self
        item.button?.action = #selector(statusBarButtonClicked(_:))
        return item
    }()

    @MainActor
    private lazy var panelController: ClipboardSearchPanelController = {
        let controller = ClipboardSearchPanelController(configuration: makePanelConfiguration())
        controller.onOpenSettings = {
            NSApp.sendAction(#selector(AppDelegate.showSettingsWindow), to: NSApp.delegate, from: nil)
        }
        return controller
    }()

    // Icon Cache
    private let folderIcon = NSImage(resource: .iconFolder)
    private let snippetIcon = NSImage(resource: .iconText)
    private let kMaxKeyEquivalents = 10
    private let searchQueue = DispatchQueue(label: "com.clipy-app.Clipy.MenuSearch", qos: .userInitiated)

    @Dependency(\.pasteboardHistoryRepository) private var pasteboardHistoryRepository
    @Dependency(\.snippetRepository) private var snippetRepository
    @Dependency(\.pasteService) private var pasteService
    @Dependency(\.clipService) private var clipService
    @Dependency(\.mainQueue) private var mainQueue
    private var cancellables: Set<AnyCancellable> = []
    private var snippetFolderDetails = [SnippetFolderDetail]()

    @Shared(.statusItemDisplayMode) private var statusItemDisplayMode
    @Shared(.reordersClipsAfterPasting) private var reordersClipsAfterPasting
    @Shared(.showsClearHistoryMenuItem) private var showsClearHistoryMenuItem
    @Shared(.maximumHistoryCount) private var maximumHistoryCount
    @Shared(.showsIconsInMenu) private var showsIconsInMenu
    @Shared(.showsSnippetsAboveHistory) private var showsSnippetsAboveHistory
    @Shared(.highlightsFirstItemOnPopUp) private var highlightsFirstItemOnPopUp
    @Shared(.inlineMenuItemLimit) private var inlineMenuItemLimit
    @Shared(.folderMenuItemLimit) private var folderMenuItemLimit
    @Shared(.maximumMenuItemTitleLength) private var maximumMenuItemTitleLength
    @Shared(.startsMenuItemTitlesAtZero) private var startsMenuItemTitlesAtZero
    @Shared(.marksMenuItemsWithNumbers) private var marksMenuItemsWithNumbers
    @Shared(.showsToolTipsOnMenuItems) private var showsToolTipsOnMenuItems
    @Shared(.showsImagesInMenu) private var showsImagesInMenu
    @Shared(.addsNumericKeyEquivalents) private var addsNumericKeyEquivalents
    @Shared(.maximumToolTipLength) private var maximumToolTipLength
    @Shared(.showsColorPreviewInMenu) private var showsColorPreviewInMenu
    @Shared(.thumbnailWidth) private var thumbnailWidth
    @Shared(.thumbnailHeight) private var thumbnailHeight

    // MARK: - Enum Values
    enum StatusType: Int {
        case none, black, white
    }

    // MARK: - Initialize
    override init() {
        super.init()
        folderIcon.isTemplate = true
        folderIcon.size = NSSize(width: 15, height: 13)
        snippetIcon.isTemplate = true
        snippetIcon.size = NSSize(width: 12, height: 13)
    }

    func setup() {
        bind()
    }
}

// MARK: - Popup Menu
extension MenuManager {
    func popUpMenu(_ type: MenuType) {
        runOnMainActor {
            self.panelController.updateConfiguration(self.makePanelConfiguration())
            let scope: ClipboardMenuScope
            let initialRows: [ClipboardPanelRow]
            switch type {
            case .main:
                scope = .main
                initialRows = self.makeMainRows()
            case .history:
                scope = .history
                initialRows = self.makeHistoryRows()
            case .snippet:
                scope = .snippet
                initialRows = self.makeSnippetRows(details: self.snippetFolderDetails)
            }
            self.panelController.toggle(
                scope: scope,
                at: NSEvent.mouseLocation,
                highlightsFirstItem: self.highlightsFirstItemOnPopUp,
                initialRows: initialRows,
                searchHandler: self.makeSearchHandler(for: scope)
            )
        }
    }

    func popUpSnippetFolder(_ folderDetail: SnippetFolderDetail) {
        runOnMainActor {
            self.panelController.updateConfiguration(self.makePanelConfiguration())
            let scope = ClipboardMenuScope.snippetFolder(id: folderDetail.folder.id)
            let initialRows = self.makeSingleSnippetFolderRows(folderDetail)
            self.panelController.toggle(
                scope: scope,
                at: NSEvent.mouseLocation,
                highlightsFirstItem: self.highlightsFirstItemOnPopUp,
                initialRows: initialRows,
                searchHandler: self.makeSingleSnippetFolderSearchHandler(folderDetail)
            )
        }
    }
}

// MARK: - Binding & Status Item
private extension MenuManager {
    func bind() {
        snippetRepository.observeFolderDetails()
            .receive(on: mainQueue)
            .sink { [weak self] folderDetails in
                self?.snippetFolderDetails = folderDetails
            }
            .store(in: &cancellables)
        $statusItemDisplayMode.changes(includingInitialValue: true)
            .receive(on: mainQueue)
            .sink { [weak self] key in
                self?.changeStatusItem(StatusType(rawValue: key) ?? .black)
            }
            .store(in: &cancellables)
    }

    @MainActor
    @objc func statusBarButtonClicked(_ sender: NSStatusBarButton) {
        panelController.updateConfiguration(makePanelConfiguration())
        panelController.toggleFromStatusBar(
            button: sender,
            highlightsFirstItem: highlightsFirstItemOnPopUp,
            initialRows: makeMainRows(),
            searchHandler: makeSearchHandler(for: .main)
        )
    }

    func changeStatusItem(_ type: StatusType) {
        switch type {
        case .black:
            let image = NSImage(resource: .statusbarMenuBlack)
            image.isTemplate = true
            statusBarItem.button?.image = image
            statusBarItem.isVisible = true
        case .white:
            let image = NSImage(resource: .statusbarMenuWhite)
            image.isTemplate = true
            statusBarItem.button?.image = image
            statusBarItem.isVisible = true
        case .none:
            statusBarItem.isVisible = false
        }
    }

    func runOnMainActor(_ operation: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(operation)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(operation)
            }
        }
    }
}

// MARK: - Row Builders
private extension MenuManager {
    func makePanelConfiguration() -> ClipboardPanelConfiguration {
        let computedWidth = min(max(CGFloat(maximumMenuItemTitleLength) * 9 + 140, 280), 460)
        let computedSubmenuWidth = min(max(CGFloat(maximumMenuItemTitleLength) * 9 + 120, 250), 420)
        return ClipboardPanelConfiguration(
            panelWidth: computedWidth,
            submenuWidth: computedSubmenuWidth,
            allowBareDigitQuickPaste: addsNumericKeyEquivalents,
            allowCommandDigitQuickPaste: true
        )
    }

    func makeMainRows() -> [ClipboardPanelRow] {
        var rows = [ClipboardPanelRow]()
        let snippetRows = makeSnippetRows(details: snippetFolderDetails)
        let historyRows = makeHistoryRows()

        if showsSnippetsAboveHistory {
            if !snippetRows.isEmpty {
                rows.append(contentsOf: snippetRows)
                rows.append(.separator)
            }
            rows.append(contentsOf: historyRows)
        } else {
            rows.append(contentsOf: historyRows)
            if !snippetRows.isEmpty {
                rows.append(.separator)
                rows.append(contentsOf: snippetRows)
            }
        }

        rows.append(.separator)
        rows.append(contentsOf: makeFooterRows())
        return rows
    }

    func makeHistoryRows() -> [ClipboardPanelRow] {
        let placeInLine = max(inlineMenuItemLimit, 0)
        let placeInsideFolder = max(folderMenuItemLimit, 1)
        let firstIndex = firstIndexOfMenuItems()

        var rows: [ClipboardPanelRow] = [.sectionHeader(String(localized: "History"))]
        let historyDetails = pasteboardHistoryRepository.fetchHistoryDetails(
            sortsByCreatedAt: !reordersClipsAfterPasting,
            includesThumbnailAsset: showsImagesInMenu || showsColorPreviewInMenu,
            limit: maximumHistoryCount
        )
        guard !historyDetails.isEmpty else { return rows }

        for (offset, detail) in historyDetails.prefix(placeInLine).enumerated() {
            rows.append(makeHistoryRow(detail, shortcutIndex: offset, listNumber: firstIndex + offset))
        }

        if historyDetails.count > placeInLine {
            var folderOffset = placeInLine
            while folderOffset < historyDetails.count {
                let endOffset = min(folderOffset + placeInsideFolder, historyDetails.count)
                let slice = Array(historyDetails[folderOffset..<endOffset])
                let firstNumber = firstIndex + folderOffset
                let folderTitle = MonospacedDigitFormatter.rangeTitle(
                    firstNumber: firstNumber,
                    lastNumber: firstNumber + slice.count - 1
                )
                let children = slice.enumerated().map { subOffset, detail in
                    makeHistoryRow(detail, shortcutIndex: subOffset, listNumber: firstIndex + subOffset)
                }
                rows.append(.folder(
                    id: "history-folder-\(folderOffset)-\(endOffset)",
                    attributedTitle: folderTitle,
                    icon: showsIconsInMenu ? folderIcon : nil,
                    children: children
                ))
                folderOffset = endOffset
            }
        }
        return rows
    }

    func makeSnippetRows(details: [SnippetFolderDetail]) -> [ClipboardPanelRow] {
        let enabledFolders = details.filter { $0.folder.isEnabled }
        guard !enabledFolders.isEmpty else { return [] }

        let firstIndex = firstIndexOfMenuItems()
        var rows: [ClipboardPanelRow] = [.sectionHeader(String(localized: "Snippet"))]
        for detail in enabledFolders {
            let children = detail.snippets.filter(\.isEnabled).enumerated().map { offset, snippet in
                makeSnippetRow(snippet, shortcutIndex: offset, listNumber: firstIndex + offset)
            }
            rows.append(.folder(
                id: "snippet-folder-\(detail.folder.id.rawValue.uuidString)",
                attributedTitle: plainMenuTitle(detail.folder.title),
                icon: showsIconsInMenu ? folderIcon : nil,
                children: children
            ))
        }
        return rows
    }

    func makeSingleSnippetFolderRows(_ folderDetail: SnippetFolderDetail) -> [ClipboardPanelRow] {
        let firstIndex = firstIndexOfMenuItems()
        var rows: [ClipboardPanelRow] = [.sectionHeader(folderDetail.folder.title)]
        for (offset, snippet) in folderDetail.snippets.filter(\.isEnabled).enumerated() {
            rows.append(makeSnippetRow(snippet, shortcutIndex: offset, listNumber: firstIndex + offset))
        }
        return rows
    }

    func makeFooterRows() -> [ClipboardPanelRow] {
        var rows = [ClipboardPanelRow]()
        if showsClearHistoryMenuItem {
            rows.append(.item(id: "action-clear-history", attributedTitle: plainMenuTitle(String(localized: "Clear History")), isEnabled: pasteboardHistoryRepository.hasHistories(), restoresFocus: false) { [weak self] _ in
                self?.clipService.clearAllHistory()
            })
        }
        rows.append(.item(id: "action-edit-snippets", attributedTitle: plainMenuTitle(String(localized: "Edit Snippets")), restoresFocus: false) { _ in
            NSApp.sendAction(#selector(AppDelegate.showSnippetEditorWindow), to: NSApp.delegate, from: nil)
        })
        rows.append(.item(id: "action-settings", attributedTitle: plainMenuTitle(String(localized: "Settings…")), keyEquivalentDisplay: "⌘,", restoresFocus: false) { _ in
            NSApp.sendAction(#selector(AppDelegate.showSettingsWindow), to: NSApp.delegate, from: nil)
        })
        rows.append(.separator)
        rows.append(.item(id: "action-quit", attributedTitle: plainMenuTitle(String(localized: "Quit Clipy")), restoresFocus: false) { _ in
            NSApp.sendAction(#selector(AppDelegate.terminate), to: NSApp.delegate, from: nil)
        })
        return rows
    }

    func makeHistoryRow(_ historyDetail: PasteboardHistoryDetail, shortcutIndex: Int, listNumber: Int) -> ClipboardPanelRow {
        let history = historyDetail.history
        let digit = shortcutDigit(forIndex: shortcutIndex)
        let keyDisplay = (addsNumericKeyEquivalents && digit != nil) ? "⌘\(digit!)" : nil
        let titleWithMark = MonospacedDigitFormatter.numberedTitle(history.typedTitle, listNumber: listNumber, showsNumber: marksMenuItemsWithNumbers)

        var thumbnailImage: NSImage?
        if showsImagesInMenu || showsColorPreviewInMenu,
           let thumbnailAsset = historyDetail.thumbnailAsset,
           let image = NSImage(data: thumbnailAsset.data),
           (thumbnailAsset.kind == .image && showsImagesInMenu) || (thumbnailAsset.kind == .colorCode && showsColorPreviewInMenu) {
            thumbnailImage = image.aspectFitImage(CGFloat(thumbnailWidth), CGFloat(thumbnailHeight))
        }

        let historyID = history.id
        return .item(id: "history-\(historyID.rawValue)", attributedTitle: titleWithMark, icon: thumbnailImage, toolTip: history.toolTip, shortcutDigit: digit, keyEquivalentDisplay: keyDisplay, isEnabled: true, restoresFocus: true) { [weak self] modifiers in
            self?.selectHistory(id: historyID, modifierFlags: modifiers)
        }
    }

    func makeSnippetRow(_ snippet: Snippet, shortcutIndex: Int, listNumber: Int) -> ClipboardPanelRow {
        let digit = shortcutDigit(forIndex: shortcutIndex)
        let keyDisplay = (addsNumericKeyEquivalents && digit != nil) ? "⌘\(digit!)" : nil
        let titleWithMark = MonospacedDigitFormatter.numberedTitle(snippet.title.trimmedMenuTitle, listNumber: listNumber, showsNumber: marksMenuItemsWithNumbers)
        let snippetID = snippet.id

        return .item(id: "snippet-\(snippetID.rawValue.uuidString)", attributedTitle: titleWithMark, icon: showsIconsInMenu ? snippetIcon : nil, toolTip: snippet.toolTip, shortcutDigit: digit, keyEquivalentDisplay: keyDisplay, isEnabled: true, restoresFocus: true) { [weak self] _ in
            self?.selectSnippet(id: snippetID)
        }
    }
}

// MARK: - Search & Selection Actions
private extension MenuManager {
    @MainActor
    func makeSearchHandler(for scope: ClipboardMenuScope) -> ClipboardSearchPanelController.AsyncSearchHandler {
        { [weak self] query in
            guard let self else { return [] }
            return await self.performSearch(query: query, scope: scope)
        }
    }

    @MainActor
    func makeSingleSnippetFolderSearchHandler(_ folderDetail: SnippetFolderDetail) -> ClipboardSearchPanelController.AsyncSearchHandler {
        let enabledSnippets = folderDetail.snippets.filter(\.isEnabled)
        return { [weak self] query in
            guard let self else { return [] }

            let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
            guard !tokens.isEmpty else { return self.makeSingleSnippetFolderRows(folderDetail) }

            let matched = enabledSnippets.filter { snippet in
                tokens.allSatisfy { token in
                    snippet.title.localizedCaseInsensitiveContains(token) || snippet.content.localizedCaseInsensitiveContains(token)
                }
            }
            guard !matched.isEmpty else { return [] }

            let firstIndex = self.firstIndexOfMenuItems()
            var rows: [ClipboardPanelRow] = [.sectionHeader(folderDetail.folder.title)]
            for (offset, snippet) in matched.enumerated() {
                rows.append(self.makeSnippetRow(snippet, shortcutIndex: offset, listNumber: firstIndex + offset))
            }
            return rows
        }
    }

    @MainActor
    func performSearch(query: String, scope: ClipboardMenuScope) async -> [ClipboardPanelRow] {
        let sortsByCreatedAt = !reordersClipsAfterPasting
        let includesThumbnailAsset = showsImagesInMenu || showsColorPreviewInMenu
        let historyLimit = maximumHistoryCount
        let historyRepo = pasteboardHistoryRepository
        let snippetRepo = snippetRepository

        let fetched: (histories: [PasteboardHistoryDetail], snippets: [Snippet]) = await withCheckedContinuation { continuation in
            searchQueue.async {
                let histories: [PasteboardHistoryDetail] = (scope == .main || scope == .history)
                    ? historyRepo.searchHistoryDetails(query: query, sortsByCreatedAt: sortsByCreatedAt, includesThumbnailAsset: includesThumbnailAsset, limit: historyLimit)
                    : []
                let snippets: [Snippet] = (scope == .main || scope == .snippet)
                    ? snippetRepo.searchSnippets(query: query, limit: 50)
                    : []
                continuation.resume(returning: (histories, snippets))
            }
        }
        return buildSearchResultRows(histories: fetched.histories, snippets: fetched.snippets, scope: scope)
    }

    @MainActor
    func buildSearchResultRows(histories: [PasteboardHistoryDetail], snippets: [Snippet], scope: ClipboardMenuScope) -> [ClipboardPanelRow] {
        let firstIndex = firstIndexOfMenuItems()
        var rows = [ClipboardPanelRow]()
        var shortcutCursor = 0

        func appendHistories() {
            guard !histories.isEmpty else { return }
            if !rows.isEmpty { rows.append(.separator) }
            if scope == .main || scope == .history {
                rows.append(.sectionHeader(String(localized: "History")))
            }
            for (offset, detail) in histories.enumerated() {
                rows.append(makeHistoryRow(detail, shortcutIndex: shortcutCursor, listNumber: firstIndex + offset))
                shortcutCursor += 1
            }
        }

        func appendSnippets() {
            guard !snippets.isEmpty else { return }
            if !rows.isEmpty { rows.append(.separator) }
            if scope == .main || scope == .snippet {
                rows.append(.sectionHeader(String(localized: "Snippet")))
            }
            for (offset, snippet) in snippets.enumerated() {
                rows.append(makeSnippetRow(snippet, shortcutIndex: shortcutCursor, listNumber: firstIndex + offset))
                shortcutCursor += 1
            }
        }

        if showsSnippetsAboveHistory {
            appendSnippets()
            appendHistories()
        } else {
            appendHistories()
            appendSnippets()
        }
        return rows
    }

    func selectHistory(id: PasteboardHistory.ID, modifierFlags: NSEvent.ModifierFlags) {
        guard let content = pasteboardHistoryRepository.fetchContent(id: id) else {
            NSSound.beep()
            return
        }
        pasteService.paste(id: id, content: content, modifierFlags: modifierFlags)
    }

    func selectSnippet(id: Snippet.ID) {
        guard let snippet = snippetRepository.fetchSnippet(id: id) else {
            NSSound.beep()
            return
        }
        pasteService.copyToPasteboard(with: snippet.content)
        pasteService.paste()
    }

    func firstIndexOfMenuItems() -> Int {
        startsMenuItemTitlesAtZero ? 0 : 1
    }

    func shortcutDigit(forIndex index: Int) -> Int? {
        guard index >= 0 && index < kMaxKeyEquivalents else { return nil }
        var shortCutNumber = startsMenuItemTitlesAtZero ? index : index + 1
        if shortCutNumber == kMaxKeyEquivalents {
            shortCutNumber = 0
        }
        return shortCutNumber
    }

    func plainMenuTitle(_ title: String) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: title, attributes: [.paragraphStyle: paragraphStyle])
    }
}

extension DependencyValues {
    var menuManager: MenuManager {
        get { self[MenuManagerKey.self] }
        set { self[MenuManagerKey.self] = newValue }
    }

    private enum MenuManagerKey: DependencyKey {
        static let liveValue = MenuManager()
    }
}
