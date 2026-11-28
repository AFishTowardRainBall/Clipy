//
//  ClipboardSearchPanel.swift
//  Clipy
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

// MARK: - Row Model

enum ClipboardPanelRow {
    case item(title: String, isEnabled: Bool, onSelect: () -> Void)
    case sectionHeader(String)
    case separator

    var isSelectableRow: Bool {
        if case .item(_, let isEnabled, _) = self { return isEnabled }
        return false
    }
}

// MARK: - Panel

/// Borderless panel hosting the search field and results list. Unlike the
/// private NSMenu tracking window it can become the key window, which is what
/// allows third-party IMEs to take over the search field.
final class ClipboardSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        // .statusBar keeps the candidate windows of third-party IMEs visible.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
    }
}

// MARK: - Controller

@MainActor
final class ClipboardSearchPanelController: NSWindowController {

    // MARK: - Callbacks

    /// Called on every search field edit that is not part of an IME composition.
    var onTextChange: ((String) -> Void)?
    /// Called when a folder row is activated; the coordinator switches the
    /// displayed rows via present(rows:).
    var onOpenRows: (([ClipboardPanelRow]) -> Void)?

    // MARK: - Properties

    private let panelWidth: CGFloat = 300
    private let panelHeight: CGFloat = 440
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private var displayedRows: [ClipboardPanelRow] = []
    private var previousApp: NSRunningApplication?
    private var isDismissing = false

    // MARK: - Initialization

    init() {
        let panel = ClipboardSearchPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        )
        super.init(window: panel)
        panel.delegate = self
        setupUI(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Presenting

    func show(at point: NSPoint, rows: [ClipboardPanelRow]) {
        guard let panel = window else { return }

        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = frontmost
        }
        isDismissing = false
        position(panel: panel, near: point)

        // Activating the .accessory app neither steals the menu bar nor adds a
        // Dock icon, but is required for TSM to hand the IME session over.
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        setRows(rows)
    }

    /// Switches the displayed rows (e.g. entering a snippet folder) without
    /// re-activating the app.
    func present(rows: [ClipboardPanelRow]) {
        setRows(rows)
        window?.makeFirstResponder(searchField)
    }

    func applyRows(_ rows: [ClipboardPanelRow]) {
        setRows(rows)
    }

    func clearSearchText() {
        searchField.stringValue = ""
    }

    private func setRows(_ rows: [ClipboardPanelRow]) {
        displayedRows = rows
        tableView.reloadData()
        if let first = displayedRows.firstIndex(where: \.isSelectableRow) {
            tableView.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            tableView.scrollRowToVisible(first)
        } else {
            tableView.deselectAll(nil)
        }
    }

    // MARK: - Dismissal

    func dismiss(restoreFocus: Bool, afterRestore: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        window?.orderOut(nil)

        let targetApp = previousApp
        previousApp = nil
        if restoreFocus, let targetApp {
            targetApp.activate(options: [])
            if let afterRestore {
                // Brief pause so the paste lands in the restored frontmost app.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: afterRestore)
            }
        } else {
            afterRestore?()
        }
    }

    // MARK: - UI

    private func setupUI(in panel: NSPanel) {
        let visualEffect = NSVisualEffectView()
        visualEffect.material = .menu
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 10
        visualEffect.layer?.masksToBounds = true
        panel.contentView = visualEffect

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = String(localized: "Search")
        searchField.sendsWholeSearchString = false
        searchField.focusRingType = .none
        searchField.delegate = self

        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MainColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(handleTableClick)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        visualEffect.addSubview(searchField)
        visualEffect.addSubview(divider)
        visualEffect.addSubview(scrollView)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -10),
            searchField.heightAnchor.constraint(equalToConstant: 24),

            divider.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            divider.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -6)
        ])
    }

    // MARK: - Positioning

    private func position(panel: NSWindow, near point: NSPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var originX = point.x - panelWidth / 2
        var originY = point.y - panelHeight - 4

        if originX + panelWidth > visible.maxX { originX = visible.maxX - panelWidth - 8 }
        if originX < visible.minX { originX = visible.minX + 8 }
        if originY < visible.minY { originY = visible.minY + 8 }
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    // MARK: - Selection

    private func moveSelection(delta: Int) {
        guard !displayedRows.isEmpty else { return }
        var next = tableView.selectedRow
        for _ in 0..<displayedRows.count {
            next = next == -1
                ? (delta > 0 ? 0 : displayedRows.count - 1)
                : (next + delta + displayedRows.count) % displayedRows.count
            if displayedRows[next].isSelectableRow {
                tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
                tableView.scrollRowToVisible(next)
                return
            }
        }
    }

    private func confirmSelection(at row: Int) {
        guard displayedRows.indices.contains(row) else { return }
        guard case let .item(_, _, onSelect) = displayedRows[row] else { return }
        dismiss(restoreFocus: true, afterRestore: onSelect)
    }

    @objc private func handleTableClick() {
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        confirmSelection(at: row)
    }
}

// MARK: - NSWindowDelegate

extension ClipboardSearchPanelController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        dismiss(restoreFocus: false)
    }
}

// MARK: - NSSearchFieldDelegate

extension ClipboardSearchPanelController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        // Skip queries while the IME is composing pinyin.
        guard let editor = searchField.currentEditor() as? NSTextView,
              !editor.hasMarkedText()
        else { return }
        onTextChange?(searchField.stringValue)
    }

    /// Only fires for commands the IME did not consume, so candidate-window
    /// navigation and selection stay with the input method.
    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmSelection(at: tableView.selectedRow)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
                onTextChange?("")
            } else {
                dismiss(restoreFocus: true)
            }
            return true
        default:
            return false
        }
    }
}

// MARK: - NSTableViewDataSource & Delegate

extension ClipboardSearchPanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedRows.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        displayedRows.indices.contains(row) && displayedRows[row].isSelectableRow
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch displayedRows[row] {
        case .item: return 28
        case .sectionHeader: return 22
        case .separator: return 9
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch displayedRows[row] {
        case .separator:
            let container = NSView()
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
                line.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
            return container

        case .sectionHeader(let title):
            let cell = makeTextCell(
                identifier: NSUserInterfaceItemIdentifier("HeaderCell"),
                font: .systemFont(ofSize: 11, weight: .semibold),
                color: .secondaryLabelColor
            )
            cell.textField?.stringValue = title
            return cell

        case .item(let title, _, _):
            let cell = makeTextCell(
                identifier: NSUserInterfaceItemIdentifier("ItemCell"),
                font: .systemFont(ofSize: 13),
                color: .labelColor
            )
            cell.textField?.stringValue = title
            return cell
        }
    }

    private func makeTextCell(
        identifier: NSUserInterfaceItemIdentifier,
        font: NSFont,
        color: NSColor
    ) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier

        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        cell.textField = label
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}