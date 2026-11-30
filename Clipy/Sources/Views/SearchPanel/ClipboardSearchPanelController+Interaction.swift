//
//  ClipboardSearchPanelController+Interaction.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

// MARK: - Search, Layout & Navigation
extension ClipboardSearchPanelController {
    func scheduleSearch(for rawQuery: String) {
        searchTask?.cancel()
        searchGeneration += 1
        let currentGen = searchGeneration
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSubmittedQuery = query

        if query.isEmpty {
            applyRows(defaultRows, shouldHighlightFirst: true)
            return
        }

        guard let handler = searchHandler else { return }

        let debounceNanoseconds = UInt64(config.debounceInterval * 1_000_000_000)
        searchTask = Task { @MainActor [weak self] in
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard !Task.isCancelled, let self, self.searchGeneration == currentGen else { return }

            let results = await handler(query)
            guard !Task.isCancelled, self.searchGeneration == currentGen else { return }
            self.applyRows(results, shouldHighlightFirst: true)
        }
    }

    func applyRows(_ rows: [ClipboardPanelRow], shouldHighlightFirst: Bool) {
        submenuOpenWorkItem?.cancel()
        submenuCloseWorkItem?.cancel()
        submenuPanel.hide()
        tableView.resetHoverState()

        displayedRows = rows.isEmpty ? [.sectionHeader(config.emptyResultText)] : rows
        tableView.reloadData()
        updatePanelHeightAnchoredToTop()
        if !displayedRows.isEmpty {
            tableView.scrollRowToVisible(0)
        }
        if shouldHighlightFirst {
            highlightFirstSelectableRow()
        } else {
            tableView.deselectAll(nil)
        }
    }

    func desiredPanelHeight(for rows: [ClipboardPanelRow], on screen: NSScreen?) -> CGFloat {
        let chromeHeight: CGFloat = 47 // 8 top + 24 search + 6 gap + 1 divider + 3 gap + 5 bottom
        let rowsHeight = ClipboardRowRenderer.totalContentHeight(for: rows)
        let visibleHeight = (screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let screenLimit = max(200, visibleHeight - 16)
        let effectiveMax = config.maxPanelHeight.map { min($0, screenLimit) } ?? screenLimit
        return min(max(rowsHeight + chromeHeight, 76), effectiveMax)
    }

    func updatePanelHeightAnchoredToTop() {
        guard let panel = window else { return }

        let targetHeight = desiredPanelHeight(for: displayedRows, on: panel.screen)
        var frame = panel.frame
        let delta = targetHeight - frame.height
        guard abs(delta) > 0.5 else { return }

        frame.origin.y -= delta
        frame.size.height = targetHeight

        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            if frame.minY < visible.minY + 8 {
                frame.origin.y = visible.minY + 8
            }
            if frame.maxY > visible.maxY - 8 {
                frame.origin.y = visible.maxY - 8 - frame.height
            }
        }
        panel.setFrame(frame, display: true)
    }

    func position(panel: NSWindow, near point: NSPoint, height: CGFloat) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = config.panelWidth

        var originX = point.x
        var originY = point.y - height

        if originX + width > visible.maxX - 8 {
            originX = visible.maxX - width - 8
        }
        if originX < visible.minX + 8 {
            originX = visible.minX + 8
        }
        if originY < visible.minY + 8 {
            if point.y + height <= visible.maxY - 8 {
                originY = point.y
            } else {
                originY = visible.minY + 8
            }
        }
        if originY + height > visible.maxY - 8 {
            originY = visible.maxY - height - 8
        }

        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
    }

    func highlightFirstSelectableRow() {
        if let firstIndex = displayedRows.firstIndex(where: \.isSelectable) {
            tableView.selectRowIndexes(IndexSet(integer: firstIndex), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
    }

    func moveSelection(delta: Int) {
        guard !displayedRows.isEmpty else { return }

        var nextIndex = tableView.selectedRow
        for _ in 0..<displayedRows.count {
            if nextIndex == -1 {
                nextIndex = delta > 0 ? 0 : displayedRows.count - 1
            } else {
                nextIndex = (nextIndex + delta + displayedRows.count) % displayedRows.count
            }
            if displayedRows[nextIndex].isSelectable {
                tableView.selectRowIndexes(IndexSet(integer: nextIndex), byExtendingSelection: false)
                tableView.scrollRowToVisible(nextIndex)
                return
            }
        }
    }

    func handleMainTableHover(row: Int) {
        submenuOpenWorkItem?.cancel()
        submenuCloseWorkItem?.cancel()

        guard row >= 0, row < displayedRows.count, displayedRows[row].isSelectable else {
            if !submenuPanel.isVisible {
                tableView.deselectAll(nil)
            }
            return
        }

        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)

        if case let .folder(_, _, _, children) = displayedRows[row] {
            if submenuPanel.isVisible && submenuPanel.parentRowIndex == row {
                return
            }

            let openWork = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.openSubmenu(forRow: row, children: children)
                }
            }
            submenuOpenWorkItem = openWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: openWork)
        } else if submenuPanel.isVisible {
            let closeWork = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.submenuPanel.hide()
                }
            }
            submenuCloseWorkItem = closeWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: closeWork)
        }
    }

    func handleMainTableClick(row: Int, modifierFlags: NSEvent.ModifierFlags) {
        guard row >= 0, row < displayedRows.count, displayedRows[row].isSelectable else { return }
        switch displayedRows[row] {
        case let .folder(_, _, _, children):
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            openSubmenu(forRow: row, children: children)
        case .item:
            executeItemRow(displayedRows[row], modifierFlags: modifierFlags)
        case .sectionHeader, .separator:
            break
        }
    }

    func openSubmenu(forRow row: Int, children: [ClipboardPanelRow]) {
        guard let mainPanel = window, !children.isEmpty else { return }

        let rowRectInTable = tableView.rect(ofRow: row)
        let rowRectInWindow = tableView.convert(rowRectInTable, to: nil)
        let rowRectOnScreen = mainPanel.convertToScreen(rowRectInWindow)
        submenuPanel.show(
            rows: children,
            forParentRow: row,
            anchorScreenRect: rowRectOnScreen,
            parentWindow: mainPanel
        )
    }

    func executeItemRow(_ row: ClipboardPanelRow, modifierFlags: NSEvent.ModifierFlags) {
        guard case let .item(_, _, _, _, _, _, isEnabled, restoresFocus, onSelect) = row, isEnabled else {
            return
        }
        dismiss(restoreFocus: restoresFocus) {
            onSelect(modifierFlags)
        }
    }

    func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.window, event.window === panel else {
                    return event
                }
                if self.handlePanelKeyEvent(event) {
                    return nil
                }
                // Catch IME commits that unmark text without re-firing controlTextDidChange (e.g. Enter committing raw ASCII).
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.syncSearchWithFieldIfCommitted()
                    }
                }
                return event
            }
        }
    }

    func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

// MARK: - Key Monitor Helpers
private extension ClipboardSearchPanelController {
    func syncSearchWithFieldIfCommitted() {
        guard isVisible, !isDismissing else { return }
        if let editor = searchField.currentEditor() as? NSTextView, editor.hasMarkedText() {
            return
        }
        let trimmed = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != lastSubmittedQuery {
            scheduleSearch(for: searchField.stringValue)
        }
    }

    func handlePanelKeyEvent(_ event: NSEvent) -> Bool {
        // Safety net: guarantee searchField is focused before any keystroke is processed.
        if searchField.currentEditor() == nil {
            focusSearchField()
        }

        let mods = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])

        if handleEditingOrSettingsCommand(event: event, mods: mods) {
            return true
        }
        return handleQuickPasteKeyEvent(event: event, mods: mods)
    }

    func handleEditingOrSettingsCommand(event: NSEvent, mods: NSEvent.ModifierFlags) -> Bool {
        guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else {
            return false
        }

        if mods == .command && key == "," {
            guard let onOpenSettings else { return false }
            dismiss(restoreFocus: false, afterRestore: onOpenSettings)
            return true
        }

        // Pure SwiftUI LSUIElement apps lack a standard Edit menu, so route standard text commands explicitly.
        guard let editor = searchField.currentEditor() as? NSTextView else {
            return false
        }

        if mods == .command {
            switch key {
            case "a":
                editor.selectAll(nil)
                return true
            case "c":
                editor.copy(nil)
                return true
            case "v":
                editor.paste(nil)
                return true
            case "x":
                editor.cut(nil)
                return true
            case "z":
                editor.undoManager?.undo()
                return true
            default:
                return false
            }
        }

        if mods == [.command, .shift] && key == "z" {
            editor.undoManager?.redo()
            return true
        }

        return false
    }

    func handleQuickPasteKeyEvent(event: NSEvent, mods: NSEvent.ModifierFlags) -> Bool {
        guard let chars = event.charactersIgnoringModifiers,
              chars.count == 1,
              let digit = Int(chars),
              (0...9).contains(digit) else {
            return false
        }

        let isCommandDigit = (mods == .command) && config.allowCommandDigitQuickPaste
        let isBareDigit = mods.isEmpty && config.allowBareDigitQuickPaste

        if isBareDigit {
            // Never intercept digits while IME has marked text or search field already has content.
            if let editor = searchField.currentEditor() as? NSTextView {
                if editor.markedRange().length > 0 || !editor.string.isEmpty {
                    return false
                }
            }
            if !searchField.stringValue.isEmpty {
                return false
            }
        } else if !isCommandDigit {
            return false
        }

        let targetRows = submenuPanel.isVisible ? submenuPanel.rows : displayedRows
        guard let matched = targetRows.first(where: { row in
            if case let .item(_, _, _, _, shortcut, _, isEnabled, _, _) = row {
                return isEnabled && shortcut == digit
            }
            return false
        }) else {
            return false
        }

        // Strip .command on ⌘+digit shortcuts so PasteService does not misinterpret it as plain-text paste.
        executeItemRow(matched, modifierFlags: [])
        return true
    }
}

// MARK: - NSWindowDelegate
extension ClipboardSearchPanelController: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
        guard !isDismissing else { return }
        focusSearchField()
    }

    func windowDidResignKey(_ notification: Notification) {
        dismiss(restoreFocus: false)
    }
}

// MARK: - NSSearchFieldDelegate
extension ClipboardSearchPanelController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        if submenuPanel.isVisible {
            submenuPanel.hide()
        }
        if let editor = searchField.currentEditor() as? NSTextView, editor.hasMarkedText() {
            return
        }
        scheduleSearch(for: searchField.stringValue)
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            if submenuPanel.isVisible {
                submenuPanel.moveSelection(delta: 1)
            } else {
                moveSelection(delta: 1)
            }
            return true

        case #selector(NSResponder.moveUp(_:)):
            if submenuPanel.isVisible {
                submenuPanel.moveSelection(delta: -1)
            } else {
                moveSelection(delta: -1)
            }
            return true

        case #selector(NSResponder.moveRight(_:)):
            guard searchField.stringValue.isEmpty,
                  !submenuPanel.isVisible,
                  tableView.selectedRow >= 0,
                  tableView.selectedRow < displayedRows.count,
                  case let .folder(_, _, _, children) = displayedRows[tableView.selectedRow] else {
                return false
            }
            openSubmenu(forRow: tableView.selectedRow, children: children)
            return true

        case #selector(NSResponder.moveLeft(_:)):
            guard submenuPanel.isVisible else { return false }
            submenuPanel.hide()
            return true

        case #selector(NSResponder.insertNewline(_:)):
            let modifiers = NSEvent.modifierFlags
            if submenuPanel.isVisible {
                submenuPanel.confirmCurrentSelection(modifierFlags: modifiers)
            } else {
                handleMainTableClick(row: tableView.selectedRow, modifierFlags: modifiers)
            }
            return true

        case #selector(NSResponder.cancelOperation(_:)):
            if submenuPanel.isVisible {
                submenuPanel.hide()
            } else if !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
                scheduleSearch(for: "")
            } else {
                dismiss(restoreFocus: true)
            }
            return true

        default:
            return false
        }
    }
}

// MARK: - NSTableViewDataSource & NSTableViewDelegate
extension ClipboardSearchPanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedRows.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        MenuHighlightRowView()
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        displayedRows[row].isSelectable
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        ClipboardRowRenderer.height(for: displayedRows[row])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        ClipboardRowRenderer.makeView(for: displayedRows[row], in: tableView, owner: self)
    }
}
