//
//  ClipboardSearchPanelController.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

/// Key-capable NSPanel replacement for NSMenu with native IME support,
/// hover submenus, IME-safe numeric shortcuts, and reliable focus restoration.
@MainActor
final class ClipboardSearchPanelController: NSWindowController {
    typealias AsyncSearchHandler = @MainActor (_ query: String) async -> [ClipboardPanelRow]

    var onOpenSettings: (@MainActor () -> Void)?

    var config: ClipboardPanelConfiguration
    let searchField = NSSearchField()
    let tableView = HoverableTableView()
    let scrollView = NSScrollView()
    let submenuPanel: ClipboardSubmenuPanel

    var defaultRows: [ClipboardPanelRow] = []
    var displayedRows: [ClipboardPanelRow] = []
    var searchHandler: AsyncSearchHandler?
    var activeScope: ClipboardMenuScope = .main
    var lastSubmittedQuery: String = ""

    var previousApp: NSRunningApplication?
    var previousKeyWindow: NSWindow?

    var searchTask: Task<Void, Never>?
    var submenuOpenWorkItem: DispatchWorkItem?
    var submenuCloseWorkItem: DispatchWorkItem?
    var searchGeneration: Int = 0

    var keyMonitor: Any?
    var appActivationObserver: NSObjectProtocol?
    var activationFallbackWorkItem: DispatchWorkItem?
    var pendingRestoreAction: (@MainActor () -> Void)?
    var restoreToken: Int = 0

    var isDismissing: Bool = false
    var lastDismissedAt: Date = .distantPast

    var isVisible: Bool {
        window?.isVisible == true
    }

    init(configuration: ClipboardPanelConfiguration = ClipboardPanelConfiguration()) {
        self.config = configuration
        self.submenuPanel = ClipboardSubmenuPanel(
            width: configuration.submenuWidth,
            maxHeight: configuration.maxSubmenuHeight
        )
        let panel = ClipboardSearchPanel(
            contentRect: NSRect(x: 0, y: 0, width: configuration.panelWidth, height: 320)
        )
        super.init(window: panel)
        panel.delegate = self
        setupUI(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateConfiguration(_ configuration: ClipboardPanelConfiguration) {
        config = configuration
        searchField.placeholderString = configuration.searchPlaceholder
        submenuPanel.updateSizing(width: configuration.submenuWidth, maxHeight: configuration.maxSubmenuHeight)
    }

    func wasDismissedRecently(within interval: TimeInterval = 0.2) -> Bool {
        Date().timeIntervalSince(lastDismissedAt) < interval
    }

    func toggle(
        scope: ClipboardMenuScope,
        at screenPoint: NSPoint = NSEvent.mouseLocation,
        highlightsFirstItem: Bool,
        initialRows: [ClipboardPanelRow],
        searchHandler: @escaping AsyncSearchHandler
    ) {
        if isVisible && activeScope == scope {
            dismiss(restoreFocus: true)
            return
        }
        show(
            scope: scope,
            at: screenPoint,
            highlightsFirstItem: highlightsFirstItem,
            initialRows: initialRows,
            searchHandler: searchHandler
        )
    }

    func toggleFromStatusBar(
        button: NSStatusBarButton,
        highlightsFirstItem: Bool,
        initialRows: [ClipboardPanelRow],
        searchHandler: @escaping AsyncSearchHandler
    ) {
        if isVisible {
            dismiss(restoreFocus: true)
            return
        }
        if wasDismissedRecently() {
            return
        }

        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonRectOnScreen = button.window?.convertToScreen(buttonRectInWindow) ?? .zero
        let anchorPoint = NSPoint(x: buttonRectOnScreen.minX, y: buttonRectOnScreen.minY - 4)
        show(
            scope: .main,
            at: anchorPoint,
            highlightsFirstItem: highlightsFirstItem,
            initialRows: initialRows,
            searchHandler: searchHandler
        )
    }

    func show(
        scope: ClipboardMenuScope,
        at screenPoint: NSPoint,
        highlightsFirstItem: Bool,
        initialRows: [ClipboardPanelRow],
        searchHandler: @escaping AsyncSearchHandler
    ) {
        guard let panel = window else { return }

        cancelPendingFocusRestore()
        captureFocusOrigin(excluding: panel)

        searchTask?.cancel()
        searchTask = nil
        submenuOpenWorkItem?.cancel()
        submenuCloseWorkItem?.cancel()
        submenuPanel.hide()

        searchGeneration += 1
        activeScope = scope
        defaultRows = initialRows
        self.searchHandler = searchHandler
        lastSubmittedQuery = ""
        searchField.stringValue = ""

        tableView.resetHoverState()
        displayedRows = initialRows.isEmpty ? [.sectionHeader(config.emptyResultText)] : initialRows
        tableView.reloadData()

        let targetScreen = NSScreen.screens.first { $0.frame.contains(screenPoint) } ?? NSScreen.main
        let initialHeight = desiredPanelHeight(for: displayedRows, on: targetScreen)
        position(panel: panel, near: screenPoint, height: initialHeight)

        if !displayedRows.isEmpty {
            tableView.scrollRowToVisible(0)
        }
        if highlightsFirstItem {
            highlightFirstSelectableRow()
        } else {
            tableView.deselectAll(nil)
        }

        isDismissing = false
        // Force-activate this LSUIElement app so global hotkey / status bar opens immediately grant key + IME focus.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        focusSearchField()
        installKeyMonitor()

        // Re-assert search field focus on the next runloop turn after status bar click / WindowServer activation settles.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.focusSearchFieldIfVisible()
            }
        }
    }

    func dismiss(restoreFocus: Bool, afterRestore: (@MainActor () -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        lastDismissedAt = Date()

        searchTask?.cancel()
        searchTask = nil
        submenuOpenWorkItem?.cancel()
        submenuCloseWorkItem?.cancel()
        submenuPanel.hide()
        removeKeyMonitor()
        cancelPendingFocusRestore()

        window?.orderOut(nil)

        let targetApp = previousApp
        let targetOwnWindow = previousKeyWindow
        previousApp = nil
        previousKeyWindow = nil

        guard restoreFocus else {
            afterRestore?()
            return
        }

        if let targetApp {
            restoreExternalAppAndRun(targetApp, action: afterRestore)
        } else if let targetOwnWindow {
            targetOwnWindow.makeKeyAndOrderFront(nil)
            scheduleOwnWindowAction(afterRestore)
        } else {
            afterRestore?()
        }
    }

    func focusSearchField() {
        guard let panel = window else { return }
        if panel.firstResponder !== searchField.currentEditor() {
            panel.makeFirstResponder(searchField)
        }
        if let editor = searchField.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
            editor.inputContext?.activate()
        }
    }

    func focusSearchFieldIfVisible() {
        guard isVisible, !isDismissing else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if window?.isKeyWindow == false {
            window?.makeKeyAndOrderFront(nil)
        }
        focusSearchField()
    }
}

// MARK: - Focus & UI Setup
private extension ClipboardSearchPanelController {
    func captureFocusOrigin(excluding panel: NSWindow) {
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = frontApp
            previousKeyWindow = nil
        } else {
            previousApp = nil
            if let keyWin = NSApp.keyWindow, keyWin !== panel, keyWin !== submenuPanel {
                previousKeyWindow = keyWin
            }
        }
    }

    func scheduleOwnWindowAction(_ action: (@MainActor () -> Void)?) {
        guard let action else { return }

        restoreToken += 1
        let token = restoreToken
        pendingRestoreAction = action
        let settleDelay = config.pasteActivationSettleDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay) { [weak self] in
            MainActor.assumeIsolated {
                self?.firePendingRestoreActionIfNeeded(token: token)
            }
        }
    }

    func restoreExternalAppAndRun(
        _ targetApp: NSRunningApplication,
        action: (@MainActor () -> Void)?
    ) {
        guard let action else {
            activateApplication(targetApp)
            return
        }

        restoreToken += 1
        let token = restoreToken
        pendingRestoreAction = action

        let targetPID = targetApp.processIdentifier
        let settleDelay = config.pasteActivationSettleDelay

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  activated.processIdentifier == targetPID else {
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay) { [weak self] in
                MainActor.assumeIsolated {
                    self?.firePendingRestoreActionIfNeeded(token: token)
                }
            }
        }

        activateApplication(targetApp)

        let fallback = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.firePendingRestoreActionIfNeeded(token: token)
            }
        }
        activationFallbackWorkItem = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + config.pasteRestoreFallbackDelay, execute: fallback)
    }

    func firePendingRestoreActionIfNeeded(token: Int) {
        guard restoreToken == token, let action = pendingRestoreAction else { return }
        restoreToken += 1
        cancelPendingFocusRestore()
        action()
    }

    func activateApplication(_ app: NSRunningApplication) {
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [])
        }
    }

    func cancelPendingFocusRestore() {
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
        activationFallbackWorkItem?.cancel()
        activationFallbackWorkItem = nil
        pendingRestoreAction = nil
    }

    func setupUI(in panel: NSPanel) {
        let visualEffect = NSVisualEffectView()
        visualEffect.material = .menu
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 10
        visualEffect.layer?.masksToBounds = true
        panel.contentView = visualEffect

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = config.searchPlaceholder
        searchField.sendsWholeSearchString = false
        searchField.focusRingType = .none
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(handleSearchFieldAction)

        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MainColumn"))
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

        tableView.onHoverRow = { [weak self] row in
            self?.handleMainTableHover(row: row)
        }
        tableView.onRowClick = { [weak self] row in
            self?.handleMainTableClick(row: row, modifierFlags: NSEvent.modifierFlags)
        }

        submenuPanel.onMouseEnter = { [weak self] in
            self?.submenuCloseWorkItem?.cancel()
        }
        submenuPanel.onSelectItem = { [weak self] row, modifiers in
            self?.executeItemRow(row, modifierFlags: modifiers)
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        // Match native NSMenu: hide scrollbar visuals while still allowing trackpad/wheel scrolling when overflowing.
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false

        visualEffect.addSubview(searchField)
        visualEffect.addSubview(divider)
        visualEffect.addSubview(scrollView)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -8),
            searchField.heightAnchor.constraint(equalToConstant: 24),

            divider.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            divider.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 3),
            scrollView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -5)
        ])
    }

    @objc func handleSearchFieldAction() {
        if searchField.stringValue.isEmpty && !lastSubmittedQuery.isEmpty {
            scheduleSearch(for: "")
        }
    }
}
