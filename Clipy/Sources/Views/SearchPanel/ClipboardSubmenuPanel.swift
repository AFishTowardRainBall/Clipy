//
//  ClipboardSubmenuPanel.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

/// Non-key child panel for snippet folders and grouped history ranges.
/// Keeps the main search panel as key window so IME and search typing never disconnect.
@MainActor
final class ClipboardSubmenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    let tableView = HoverableTableView()
    private let scrollView = NSScrollView()

    private(set) var rows: [ClipboardPanelRow] = []
    private(set) var parentRowIndex: Int = -1

    var onSelectItem: ((ClipboardPanelRow, NSEvent.ModifierFlags) -> Void)?
    var onMouseEnter: (() -> Void)?

    private var panelWidth: CGFloat
    private var maxPanelHeight: CGFloat?

    init(width: CGFloat = 280, maxHeight: CGFloat? = nil) {
        self.panelWidth = width
        self.maxPanelHeight = maxHeight
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        setupUI()
    }

    func updateSizing(width: CGFloat, maxHeight: CGFloat?) {
        panelWidth = width
        maxPanelHeight = maxHeight
    }

    func show(
        rows: [ClipboardPanelRow],
        forParentRow rowIndex: Int,
        anchorScreenRect: NSRect,
        parentWindow: NSWindow
    ) {
        self.rows = rows
        self.parentRowIndex = rowIndex
        tableView.resetHoverState()
        tableView.reloadData()

        let screen = parentWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let screenLimit = max(200, visible.height - 16)
        let effectiveMaxHeight = maxPanelHeight.map { min($0, screenLimit) } ?? screenLimit

        let verticalPadding: CGFloat = 10
        let contentHeight = ClipboardRowRenderer.totalContentHeight(for: rows) + verticalPadding
        let finalHeight = min(max(contentHeight, 40), effectiveMaxHeight)

        var originX = parentWindow.frame.maxX + 4
        if originX + panelWidth > visible.maxX - 8 {
            originX = parentWindow.frame.minX - panelWidth - 4
        }
        if originX < visible.minX + 8 {
            originX = visible.minX + 8
        }

        var originY = anchorScreenRect.maxY - finalHeight + 5
        if originY < visible.minY + 8 {
            originY = visible.minY + 8
        }
        if originY + finalHeight > visible.maxY - 8 {
            originY = visible.maxY - finalHeight - 8
        }

        setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: finalHeight), display: true)

        if parent !== parentWindow {
            parentWindow.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
        if !rows.isEmpty {
            tableView.scrollRowToVisible(0)
        }
        highlightFirstSelectable()
    }

    func hide() {
        parent?.removeChildWindow(self)
        orderOut(nil)
        parentRowIndex = -1
        rows = []
    }

    func highlightFirstSelectable() {
        if let firstIndex = rows.firstIndex(where: \.isSelectable) {
            tableView.selectRowIndexes(IndexSet(integer: firstIndex), byExtendingSelection: false)
            tableView.scrollRowToVisible(firstIndex)
        } else {
            tableView.deselectAll(nil)
        }
    }

    func moveSelection(delta: Int) {
        guard !rows.isEmpty else { return }

        var nextIndex = tableView.selectedRow
        for _ in 0..<rows.count {
            if nextIndex == -1 {
                nextIndex = delta > 0 ? 0 : rows.count - 1
            } else {
                nextIndex = (nextIndex + delta + rows.count) % rows.count
            }
            if rows[nextIndex].isSelectable {
                tableView.selectRowIndexes(IndexSet(integer: nextIndex), byExtendingSelection: false)
                tableView.scrollRowToVisible(nextIndex)
                return
            }
        }
    }

    func confirmCurrentSelection(modifierFlags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        confirmSelection(at: tableView.selectedRow, modifierFlags: modifierFlags)
    }
}

private extension ClipboardSubmenuPanel {
    func setupUI() {
        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        contentView = effect

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SubmenuColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.intercellSpacing = NSSize(width: 0, height: ClipboardRowRenderer.intercellVerticalSpacing)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self

        tableView.onMouseEnterTable = { [weak self] in
            self?.onMouseEnter?()
        }
        tableView.onHoverRow = { [weak self] row in
            guard let self else { return }
            if row >= 0, row < self.rows.count, self.rows[row].isSelectable {
                self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                self.tableView.deselectAll(nil)
            }
        }
        tableView.onRowClick = { [weak self] row in
            self?.confirmSelection(at: row, modifierFlags: NSEvent.modifierFlags)
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        // Match native NSMenu: hide scrollbar visuals while still allowing trackpad/wheel scrolling when overflowing.
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        effect.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: effect.topAnchor, constant: 5),
            scrollView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -5)
        ])
    }

    func confirmSelection(at row: Int, modifierFlags: NSEvent.ModifierFlags) {
        guard row >= 0, row < rows.count, rows[row].isSelectable else { return }
        if case .item = rows[row] {
            onSelectItem?(rows[row], modifierFlags)
        }
    }
}

extension ClipboardSubmenuPanel: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        MenuHighlightRowView()
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows[row].isSelectable
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        ClipboardRowRenderer.height(for: rows[row])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        ClipboardRowRenderer.makeView(for: rows[row], in: tableView, owner: self)
    }
}
