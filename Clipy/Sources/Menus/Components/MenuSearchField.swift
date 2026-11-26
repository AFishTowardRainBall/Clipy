//
//  MenuSearchField.swift
//  Clipy
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

/// The search field embedded at the top of native menus.
///
/// The field becomes the first responder as soon as its menu window shows up,
/// so typed characters land in the field instead of being consumed by the
/// menu's key equivalent matching. While the field is empty, digits keep
/// pasting the matching history item; arrow keys drive the menu highlight and
/// Return pastes the highlighted item.
@MainActor
final class MenuSearchField: NSSearchField {

    // MARK: - Properties

    var onTextChange: (() -> Void)?
    let firstHistoryItemNumber: Int

    private static let returnKeyCode: UInt16 = 36
    private static let keypadEnterKeyCode: UInt16 = 76
    private static let escapeKeyCode: UInt16 = 53
    private static let downArrowKeyCode: UInt16 = 125
    private static let upArrowKeyCode: UInt16 = 126
    private static let highlightItemSelector = NSSelectorFromString("highlightItem:")

    // MARK: - Initialization

    init(firstHistoryItemNumber: Int) {
        self.firstHistoryItemNumber = firstHistoryItemNumber
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        let placeholder = String(localized: "Search")
        placeholderString = placeholder
        (cell as? NSSearchFieldCell)?.placeholderString = placeholder
        sendsWholeSearchString = false
        bezelStyle = .roundedBezel
        isBordered = true
        focusRingType = .none
        delegate = self
        autoresizingMask = [.width]
    }

    // MARK: - Focus

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfNeeded()
    }

    func focusIfNeeded() {
        guard window != nil, window?.firstResponder !== self else { return }
        Task { [weak self] in
            guard let self, let window = self.window, window.isVisible else { return }
            window.makeFirstResponder(self)
            // The IME only receives events once the field editor's input
            // context is active.
            (self.currentEditor() as? NSTextView)?.inputContext?.activate()
        }
    }

    // MARK: - Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
        // Let the cell place the insertion point at the clicked position.
        super.mouseDown(with: event)
    }

    // MARK: - Key Equivalents

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let editor = currentEditor() as? NSTextView

        // While an IME composition is in progress let the input method consume
        // the event first: the candidate window owns arrows, Return, Escape and
        // digits during composition.
        if editor?.hasMarkedText() == true,
           editor?.inputContext?.handleEvent(event) == true {
            return true
        }

        switch event.keyCode {
        case Self.escapeKeyCode:
            // With a query: clear it. Empty: let the menu close itself.
            guard !stringValue.isEmpty else { return false }
            stringValue = ""
            onTextChange?()
            return true
        case Self.downArrowKeyCode, Self.upArrowKeyCode:
            moveMenuHighlight(down: event.keyCode == Self.downArrowKeyCode)
            return true
        case Self.returnKeyCode, Self.keypadEnterKeyCode:
            return performReturn()
        default:
            break
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.subtracting([.shift, .capsLock]).isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        guard let characters = event.characters, !characters.isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        let scalars = Array(characters.unicodeScalars)
        guard scalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return super.performKeyEquivalent(with: event)
        }
        // Empty field: digits keep pasting the matching history item.
        if stringValue.isEmpty, scalars.allSatisfy({ (0x30...0x39).contains($0.value) }),
           let number = Int(characters) {
            performHistoryItem(number: number)
            return true
        }
        guard let editor else {
            return super.performKeyEquivalent(with: event)
        }
        // Hand the raw event to the input context first: it is the official IME
        // entry point and starts the marked-text composition. Fall back to the
        // field editor for plain text insertion.
        if editor.inputContext?.handleEvent(event) == true {
            return true
        }
        editor.keyDown(with: event)
        return true
    }

    // MARK: - Menu Navigation

    func moveMenuHighlight(down: Bool) {
        guard let menu, !menu.items.isEmpty else { return }
        let selectable = menu.items.filter(\.isSelectableInMenu)
        guard !selectable.isEmpty else { return }

        if let highlighted = menu.highlightedItem,
           let position = selectable.firstIndex(where: { $0 === highlighted }) {
            let next = down ? position + 1 : position - 1
            guard selectable.indices.contains(next) else { return }
            highlight(selectable[next], in: menu)
            return
        }
        highlight(down ? selectable[0] : selectable[selectable.count - 1], in: menu)
    }

    func performHistoryItem(number: Int) {
        guard let menu, number >= 0 else {
            NSSound.beep()
            return
        }
        let historyItems = menu.items.filter { $0.representedObject is PasteboardHistory.ID }
        // Numeric key equivalents are regenerated for filtered results, so prefer them.
        if let item = historyItems.first(where: { $0.keyEquivalent == String(number) }) {
            perform(item, in: menu)
            return
        }
        let index = number - firstHistoryItemNumber
        guard historyItems.indices.contains(index) else {
            NSSound.beep()
            return
        }
        perform(historyItems[index], in: menu)
    }

    private func performReturn() -> Bool {
        guard let menu else { return true }
        if let highlighted = menu.highlightedItem {
            // Let the menu open the highlighted folder by itself.
            if highlighted.action == nil, highlighted.submenu != nil {
                return false
            }
            if highlighted.action != nil {
                perform(highlighted, in: menu)
            }
            return true
        }
        // With a query and no highlight: paste the first result.
        guard !stringValue.isEmpty, let first = menu.items.first(where: \.isSelectableInMenu) else {
            return true
        }
        perform(first, in: menu)
        return true
    }

    private func perform(_ item: NSMenuItem, in menu: NSMenu) {
        guard let action = item.action else { return }
        menu.cancelTracking()
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private func highlight(_ item: NSMenuItem, in menu: NSMenu) {
        guard menu.responds(to: Self.highlightItemSelector) else { return }
        menu.perform(Self.highlightItemSelector, with: item)
    }
}

// MARK: - Text Observation

extension MenuSearchField: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        onTextChange?()
    }
}

// MARK: - NSMenuItem Extensions

private extension NSMenuItem {
    var isSelectableInMenu: Bool {
        if isSeparatorItem || isHidden || !isEnabled { return false }
        return action != nil || submenu != nil
    }
}