//
//  ClipboardPanelViews.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Copyright © 2015-2026 Clipy Project.
//

import AppKit

// MARK: - Key-capable Borderless Search Panel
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
        // Keep level below third-party IME candidate windows (.popUpMenu can cover IMK panels).
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
    }
}

// MARK: - Native Menu-Style Highlight Row View
/// Forces emphasized macOS menu pill selection (system accent fill + white foreground)
/// even while NSSearchField holds first responder or inside a non-key submenu panel.
final class MenuHighlightRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected ? .emphasized : .normal
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let selectionRect = bounds.insetBy(dx: 5, dy: 0.5)
        let path = NSBezierPath(roundedRect: selectionRect, xRadius: 5, yRadius: 5)
        NSColor.controlAccentColor.setFill()
        path.fill()
    }
}

// MARK: - Hoverable TableView (Preserves SearchField First Responder)
final class HoverableTableView: NSTableView {
    var onHoverRow: ((Int) -> Void)?
    var onMouseEnterTable: (() -> Void)?
    var onMouseExitTable: (() -> Void)?
    var onRowClick: ((Int) -> Void)?

    private var hoverTrackingArea: NSTrackingArea?
    private var lastHoveredRow: Int = -1

    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }

        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onMouseEnterTable?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        lastHoveredRow = -1
        onMouseExitTable?()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let hovered = row(at: point)
        guard hovered != lastHoveredRow else { return }
        lastHoveredRow = hovered
        onHoverRow?(hovered)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        if clicked >= 0 {
            onRowClick?(clicked)
        }
    }

    func resetHoverState() {
        lastHoveredRow = -1
    }
}

// MARK: - Menu Row Cell
final class MenuRowCellView: NSTableCellView {
    private enum RowKind {
        case sectionHeader
        case item(isEnabled: Bool)
        case folder
    }

    private static let maxPreviewWidth: CGFloat = 120
    private static let maxPreviewHeight: CGFloat = 64

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let accessoryLabel = NSTextField(labelWithString: "")
    private let chevronImageView = NSImageView()
    private let trailingStack = NSStackView()

    private var iconWidthConstraint: NSLayoutConstraint!
    private var iconHeightConstraint: NSLayoutConstraint!
    private var titleLeadingConstraint: NSLayoutConstraint!

    private var rowKind: RowKind = .item(isEnabled: true)
    private var rawAttributedTitle = NSAttributedString()
    private var isTemplateIcon: Bool = false

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            updateColorsForCurrentStyle()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configureAsSectionHeader(title: String) {
        rowKind = .sectionHeader
        setIcon(nil)
        rawAttributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]
        )
        accessoryLabel.stringValue = ""
        accessoryLabel.isHidden = true
        chevronImageView.isHidden = true
        toolTip = nil
        updateColorsForCurrentStyle()
    }

    func configureAsItem(
        attributedTitle: NSAttributedString,
        icon: NSImage?,
        toolTip: String?,
        keyEquivalentDisplay: String?,
        isEnabled: Bool
    ) {
        rowKind = .item(isEnabled: isEnabled)
        setIcon(icon)
        rawAttributedTitle = attributedTitle
        if let display = keyEquivalentDisplay, !display.isEmpty {
            accessoryLabel.stringValue = display
            accessoryLabel.isHidden = false
        } else {
            accessoryLabel.stringValue = ""
            accessoryLabel.isHidden = true
        }
        chevronImageView.isHidden = true
        self.toolTip = toolTip
        updateColorsForCurrentStyle()
    }

    func configureAsFolder(attributedTitle: NSAttributedString, icon: NSImage?) {
        rowKind = .folder
        setIcon(icon)
        rawAttributedTitle = attributedTitle
        accessoryLabel.stringValue = ""
        accessoryLabel.isHidden = true
        chevronImageView.isHidden = false
        toolTip = nil
        updateColorsForCurrentStyle()
    }
}

private extension MenuRowCellView {
    func setupViews() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.isHidden = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        accessoryLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        accessoryLabel.textColor = .secondaryLabelColor
        accessoryLabel.setContentHuggingPriority(.required, for: .horizontal)
        accessoryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessoryLabel.isHidden = true

        chevronImageView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevronImageView.contentTintColor = .secondaryLabelColor
        chevronImageView.translatesAutoresizingMaskIntoConstraints = false
        chevronImageView.isHidden = true
        chevronImageView.setContentHuggingPriority(.required, for: .horizontal)

        trailingStack.translatesAutoresizingMaskIntoConstraints = false
        trailingStack.orientation = .horizontal
        trailingStack.alignment = .centerY
        trailingStack.spacing = 4
        trailingStack.detachesHiddenViews = true
        trailingStack.addArrangedSubview(accessoryLabel)
        trailingStack.addArrangedSubview(chevronImageView)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(trailingStack)

        iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: 0)
        iconHeightConstraint = iconView.heightAnchor.constraint(equalToConstant: 15)
        titleLeadingConstraint = titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 0)

        NSLayoutConstraint.activate([
            chevronImageView.widthAnchor.constraint(equalToConstant: 10),
            chevronImageView.heightAnchor.constraint(equalToConstant: 11),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidthConstraint,
            iconHeightConstraint,

            titleLeadingConstraint,
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -8),

            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func setIcon(_ image: NSImage?) {
        if let image {
            let fittedSize = Self.displaySize(for: image)
            isTemplateIcon = image.isTemplate
            iconView.image = image
            iconView.isHidden = false
            iconWidthConstraint.constant = fittedSize.width
            iconHeightConstraint.constant = fittedSize.height
            titleLeadingConstraint.constant = 7
        } else {
            isTemplateIcon = false
            iconView.image = nil
            iconView.contentTintColor = nil
            iconView.isHidden = true
            iconWidthConstraint.constant = 0
            iconHeightConstraint.constant = 15
            titleLeadingConstraint.constant = 0
        }
    }

    func updateColorsForCurrentStyle() {
        let isHighlighted = (backgroundStyle == .emphasized)

        switch rowKind {
        case .sectionHeader:
            titleLabel.attributedStringValue = styledAttributedTitle(
                rawAttributedTitle,
                color: .secondaryLabelColor
            )
            iconView.contentTintColor = nil
            chevronImageView.contentTintColor = .secondaryLabelColor

        case let .item(isEnabled):
            let titleColor: NSColor = isHighlighted
                ? .white
                : (isEnabled ? .labelColor : .tertiaryLabelColor)
            titleLabel.attributedStringValue = styledAttributedTitle(rawAttributedTitle, color: titleColor)
            accessoryLabel.textColor = isHighlighted
                ? NSColor.white.withAlphaComponent(0.85)
                : (isEnabled ? .secondaryLabelColor : .tertiaryLabelColor)
            iconView.contentTintColor = isTemplateIcon ? (isHighlighted ? .white : .labelColor) : nil
            chevronImageView.contentTintColor = isHighlighted ? .white : .secondaryLabelColor

        case .folder:
            titleLabel.attributedStringValue = styledAttributedTitle(
                rawAttributedTitle,
                color: isHighlighted ? .white : .labelColor
            )
            iconView.contentTintColor = isTemplateIcon ? (isHighlighted ? .white : .labelColor) : nil
            chevronImageView.contentTintColor = isHighlighted ? .white : .secondaryLabelColor
        }
    }

    func styledAttributedTitle(_ source: NSAttributedString, color: NSColor) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        let baseFont = NSFont.menuFont(ofSize: 13)
        mutable.enumerateAttribute(.font, in: fullRange) { existing, range, _ in
            if existing == nil {
                mutable.addAttribute(.font, value: baseFont, range: range)
            }
        }
        mutable.addAttribute(.foregroundColor, value: color, range: fullRange)
        return mutable
    }

    static func displaySize(for image: NSImage) -> NSSize {
        let width = max(image.size.width, 15)
        let height = max(image.size.height, 13)
        let scale = min(min(maxPreviewWidth / width, maxPreviewHeight / height), 1)
        return NSSize(
            width: max(15, floor(width * scale)),
            height: max(13, floor(height * scale))
        )
    }
}

// MARK: - Shared Row Renderer
@MainActor
enum ClipboardRowRenderer {
    static let rowCellID = NSUserInterfaceItemIdentifier("ClipboardMenuRowCell")
    static let separatorCellID = NSUserInterfaceItemIdentifier("ClipboardSeparatorCell")
    static let intercellVerticalSpacing: CGFloat = 0

    static func height(for row: ClipboardPanelRow) -> CGFloat {
        switch row {
        case let .item(_, _, icon, _, _, _, _, _, _):
            if let icon, icon.size.height > 18 {
                return min(64, ceil(icon.size.height)) + 4
            }
            return 22
        case .folder:
            return 22
        case .sectionHeader:
            return 20
        case .separator:
            return 9
        }
    }

    static func totalContentHeight(for rows: [ClipboardPanelRow]) -> CGFloat {
        rows.reduce(CGFloat(0)) { total, row in
            total + height(for: row) + intercellVerticalSpacing
        }
    }

    static func makeView(for row: ClipboardPanelRow, in tableView: NSTableView, owner: Any?) -> NSView {
        switch row {
        case .separator:
            if let reused = tableView.makeView(withIdentifier: separatorCellID, owner: owner) {
                return reused
            }

            let container = NSView()
            container.identifier = separatorCellID
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
                line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
                line.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
            return container

        case let .sectionHeader(title):
            let cell = dequeueRowCell(in: tableView, owner: owner)
            cell.configureAsSectionHeader(title: title)
            return cell

        case let .item(_, attributedTitle, icon, toolTip, _, keyEquivalentDisplay, isEnabled, _, _):
            let cell = dequeueRowCell(in: tableView, owner: owner)
            cell.configureAsItem(
                attributedTitle: attributedTitle,
                icon: icon,
                toolTip: toolTip,
                keyEquivalentDisplay: keyEquivalentDisplay,
                isEnabled: isEnabled
            )
            return cell

        case let .folder(_, attributedTitle, icon, _):
            let cell = dequeueRowCell(in: tableView, owner: owner)
            cell.configureAsFolder(attributedTitle: attributedTitle, icon: icon)
            return cell
        }
    }

    private static func dequeueRowCell(in tableView: NSTableView, owner: Any?) -> MenuRowCellView {
        if let reused = tableView.makeView(withIdentifier: rowCellID, owner: owner) as? MenuRowCellView {
            return reused
        }

        let cell = MenuRowCellView()
        cell.identifier = rowCellID
        return cell
    }
}
