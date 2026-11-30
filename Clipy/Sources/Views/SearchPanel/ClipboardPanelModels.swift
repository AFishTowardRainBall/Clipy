//
//  ClipboardPanelModels.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

enum ClipboardPanelRow {
    case item(
        id: String,
        attributedTitle: NSAttributedString,
        icon: NSImage? = nil,
        toolTip: String? = nil,
        shortcutDigit: Int? = nil,
        keyEquivalentDisplay: String? = nil,
        isEnabled: Bool = true,
        restoresFocus: Bool = true,
        onSelect: @MainActor (NSEvent.ModifierFlags) -> Void
    )
    case folder(
        id: String,
        attributedTitle: NSAttributedString,
        icon: NSImage? = nil,
        children: [ClipboardPanelRow]
    )
    case sectionHeader(String)
    case separator

    var isSelectable: Bool {
        switch self {
        case let .item(_, _, _, _, _, _, isEnabled, _, _):
            return isEnabled
        case .folder:
            return true
        case .sectionHeader, .separator:
            return false
        }
    }
}

enum ClipboardMenuScope: Equatable {
    case main
    case history
    case snippet
    case snippetFolder(id: SnippetFolder.ID)
}

struct ClipboardPanelConfiguration {
    var panelWidth: CGFloat
    /// Nil auto-fits the active screen's visible height (matching native NSMenu without premature clipping).
    var maxPanelHeight: CGFloat?
    var submenuWidth: CGFloat
    /// Nil auto-fits the active screen's visible height.
    var maxSubmenuHeight: CGFloat?
    var debounceInterval: TimeInterval
    var allowBareDigitQuickPaste: Bool
    var allowCommandDigitQuickPaste: Bool
    var pasteRestoreFallbackDelay: TimeInterval
    var pasteActivationSettleDelay: TimeInterval
    var searchPlaceholder: String
    var emptyResultText: String

    init(
        panelWidth: CGFloat = 320,
        maxPanelHeight: CGFloat? = nil,
        submenuWidth: CGFloat = 280,
        maxSubmenuHeight: CGFloat? = nil,
        debounceInterval: TimeInterval = 0.15,
        allowBareDigitQuickPaste: Bool = true,
        allowCommandDigitQuickPaste: Bool = true,
        pasteRestoreFallbackDelay: TimeInterval = 0.15,
        pasteActivationSettleDelay: TimeInterval = 0.02,
        searchPlaceholder: String = String(localized: "Search"),
        emptyResultText: String = String(localized: "No results")
    ) {
        self.panelWidth = panelWidth
        self.maxPanelHeight = maxPanelHeight
        self.submenuWidth = submenuWidth
        self.maxSubmenuHeight = maxSubmenuHeight
        self.debounceInterval = debounceInterval
        self.allowBareDigitQuickPaste = allowBareDigitQuickPaste
        self.allowCommandDigitQuickPaste = allowCommandDigitQuickPaste
        self.pasteRestoreFallbackDelay = pasteRestoreFallbackDelay
        self.pasteActivationSettleDelay = pasteActivationSettleDelay
        self.searchPlaceholder = searchPlaceholder
        self.emptyResultText = emptyResultText
    }
}
