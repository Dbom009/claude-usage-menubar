import AppKit

/// A two-column table: names on the left, share on the right.
///
/// Hidden entirely when it has no rows — an empty "Skills" heading over
/// nothing reads as a bug, and on a quiet day one of these two is often empty
/// while the other is not.
final class ShareTableView: NSView {

    static let headingHeight: CGFloat = 20
    static let rowHeight: CGFloat = 19

    private let heading = Theme.label(Theme.Font.secondary, Theme.Color.secondaryText)
    private let unit = Theme.label(Theme.Font.secondary, Theme.Color.secondaryText,
                                   alignment: .right)
    private var nameFields: [NSTextField] = []
    private var valueFields: [NSTextField] = []
    private var rows: [UsageShare] = []

    /// Skills are written the way they are invoked — `/build`, not `build` —
    /// so a row is recognisable as the thing you typed. Subagents have no such
    /// spelling and take an empty prefix.
    private let namePrefix: String

    override var isFlipped: Bool { true }

    init(title: String, namePrefix: String) {
        self.namePrefix = namePrefix
        super.init(frame: .zero)
        heading.setStyledText(title)
        unit.setStyledText("% of usage")
        addSubview(heading)
        addSubview(unit)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var fittingHeight: CGFloat {
        rows.isEmpty ? 0 : Self.headingHeight + CGFloat(rows.count) * Self.rowHeight
    }

    func set(_ rows: [UsageShare]) {
        self.rows = rows
        isHidden = rows.isEmpty

        if nameFields.count != rows.count {
            (nameFields + valueFields).forEach { $0.removeFromSuperview() }
            nameFields = rows.map { _ in Theme.label(Theme.Font.secondary, Theme.Color.primaryText) }
            valueFields = rows.map { _ in
                Theme.label(Theme.Font.value, Theme.Color.primaryText, alignment: .right)
            }
            (nameFields + valueFields).forEach(addSubview)
        }

        for (index, row) in rows.enumerated() {
            nameFields[index].setStyledText(namePrefix + row.name)
            nameFields[index].toolTip = namePrefix + row.name
            // Rounded, but never to zero: a row only reaches this table by
            // clearing 0.5%, and printing "0%" beside it would contradict the
            // reason it is on screen at all.
            valueFields[index].setStyledText("\(max(1, Int(row.percent.rounded())))%")
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        // Wide enough for "100%" in tabular figures, with the column edge clear
        // of the longest skill name.
        let valueWidth: CGFloat = 40
        let nameWidth = max(0, width - valueWidth - 8)

        heading.frame = NSRect(x: 0, y: 3, width: nameWidth, height: 14)
        unit.frame = NSRect(x: width - 90, y: 3, width: 90, height: 14)

        var y = Self.headingHeight
        for index in rows.indices {
            nameFields[index].frame = NSRect(x: 0, y: y + 2, width: nameWidth, height: 15)
            valueFields[index].frame = NSRect(x: width - valueWidth, y: y + 2,
                                              width: valueWidth, height: 15)
            y += Self.rowHeight
        }
    }
}

/// The Day / Week segmented control.
///
/// Not an `NSSegmentedControl`: that one brings its own bezel and system
/// accent, both of which fight the popover's dark material and the handoff's
/// coral. Two rects and a stroke is less code than fixing that.
final class WindowToggle: NSControl {

    static let height: CGFloat = 21
    private static let segmentPadding: CGFloat = 11
    private static let gap: CGFloat = 4

    var selection: UsageWindow = .week { didSet { needsDisplay = true } }
    var onSelect: ((UsageWindow) -> Void)?

    override var isFlipped: Bool { true }

    private func width(of window: UsageWindow) -> CGFloat {
        let size = (window.title as NSString).size(withAttributes: [.font: Theme.Font.secondary])
        return ceil(size.width) + Self.segmentPadding * 2
    }

    private func rect(for window: UsageWindow) -> NSRect {
        var x: CGFloat = 0
        for candidate in UsageWindow.allCases {
            let w = width(of: candidate)
            if candidate == window { return NSRect(x: x, y: 0, width: w, height: Self.height) }
            x += w + Self.gap
        }
        return .zero
    }

    override var intrinsicContentSize: NSSize {
        let total = UsageWindow.allCases.reduce(0) { $0 + width(of: $1) }
        return NSSize(width: total + Self.gap * CGFloat(UsageWindow.allCases.count - 1),
                      height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        for window in UsageWindow.allCases {
            let box = rect(for: window)
            let selected = window == selection
            if selected {
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5),
                                        xRadius: Theme.Metric.buttonRadius,
                                        yRadius: Theme.Metric.buttonRadius)
                Theme.Color.coral.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Theme.Font.secondary,
                .foregroundColor: selected ? Theme.Color.primaryText : Theme.Color.secondaryText,
            ]
            let text = window.title as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2),
                      withAttributes: attributes)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = UsageWindow.allCases.first(where: { rect(for: $0).contains(point) }),
              hit != selection else { return }
        selection = hit
        onSelect?(hit)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// "What's contributing to your limits usage?" — the local attribution, folded
/// away until asked for.
///
/// Collapsed by default and collapsed again on every launch is deliberate. The
/// meters are the reason the app is in the menu bar, this is the reason you
/// opened it *this* time, and a section that doubles the popover's height has
/// to be something you asked for rather than the default view.
final class BreakdownView: NSView {

    static let headerHeight: CGFloat = 32

    private static let note = "Approximate, based on local sessions on this machine — "
        + "does not include other devices or claude.ai"

    var onToggleExpanded: (() -> Void)?
    var onSelectWindow: ((UsageWindow) -> Void)?

    private let disclosure = NSImageView()
    private let title = Theme.label(Theme.Font.secondary, Theme.Color.secondaryText)
    private let toggle = WindowToggle()
    private let noteLabel = BreakdownView.wrappingLabel()
    private let spanLabel = Theme.label(Theme.Font.caption, Theme.Color.secondaryText)
    private let statusLabel = Theme.label(Theme.Font.secondary, Theme.Color.secondaryText)
    private let skillsTable = ShareTableView(title: "Skills", namePrefix: "/")
    private let agentsTable = ShareTableView(title: "Subagents", namePrefix: "")

    private var isExpanded = false

    override var isFlipped: Bool { true }

    private static func wrappingLabel() -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = Theme.Font.caption
        field.textColor = Theme.Color.secondaryText
        field.lineBreakMode = .byWordWrapping
        field.cell?.usesSingleLineMode = false
        field.cell?.wraps = true
        field.maximumNumberOfLines = 0
        return field
    }

    init() {
        super.init(frame: .zero)

        disclosure.contentTintColor = Theme.Color.secondaryText
        disclosure.imageScaling = .scaleProportionallyUpOrDown
        addSubview(disclosure)

        // The CLI's own heading, verbatim — somebody who has seen `/usage`
        // should recognise this as the same thing rather than wonder whether it
        // counts something else.
        title.setStyledText("WHAT'S CONTRIBUTING TO YOUR LIMITS USAGE?")
        addSubview(title)

        noteLabel.stringValue = Self.note
        addSubview(noteLabel)

        toggle.onSelect = { [weak self] window in self?.onSelectWindow?(window) }
        addSubview(toggle)
        addSubview(spanLabel)
        addSubview(statusLabel)
        addSubview(skillsTable)
        addSubview(agentsTable)

        setExpanded(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Sizing

    /// Falls back to the popover's fixed width before the first layout: the
    /// popover asks for `fittingHeight` to size itself *before* handing this
    /// view a frame, and a zero width there would measure the wrapped note as
    /// zero lines and clip the section on its first open.
    private var contentWidth: CGFloat {
        let width = bounds.width > 0 ? bounds.width : Theme.Metric.popoverWidth
        return max(0, width - Theme.Metric.sectionPaddingX * 2)
    }

    private var noteHeight: CGFloat {
        guard contentWidth > 0 else { return 0 }
        return ceil(noteLabel.sizeThatFits(
            NSSize(width: contentWidth, height: .greatestFiniteMagnitude)
        ).height)
    }

    var fittingHeight: CGFloat {
        guard isExpanded else { return Self.headerHeight }
        var height = Self.headerHeight
        height += WindowToggle.height + 8
        height += noteHeight + 6
        height += 15 + 8                              // the span caption
        if !statusLabel.isHidden { height += 20 }
        if !skillsTable.isHidden { height += skillsTable.fittingHeight + 8 }
        if !agentsTable.isHidden { height += agentsTable.fittingHeight + 8 }
        return height + Theme.Metric.sectionPaddingBottom
    }

    // MARK: - Rendering

    private func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        disclosure.image = NSImage(
            systemSymbolName: expanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: expanded ? "Collapse" : "Expand"
        )
        disclosure.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        for view in [toggle, noteLabel, spanLabel, statusLabel, skillsTable, agentsTable] as [NSView] {
            view.isHidden = !expanded
        }
    }

    func render(expanded: Bool, window: UsageWindow,
                breakdown: LocalUsageBreakdown?, scanning: Bool) {
        setExpanded(expanded)
        toggle.selection = window
        spanLabel.setStyledText(window.caption)

        // A scan that is refreshing numbers already on screen leaves them
        // there. Blanking the tables for a second every time the popover opens
        // would make a section that is mostly correct look mostly broken.
        let rows = expanded ? breakdown : nil
        skillsTable.set(rows?.skills ?? [])
        agentsTable.set(rows?.agents ?? [])

        var status: String?
        if expanded {
            if breakdown == nil {
                status = scanning ? "Reading local sessions…" : nil
            } else if let breakdown, !breakdown.hasRows {
                // Two different silences, and the difference matters: nothing
                // ran, versus plenty ran but none of it under a skill.
                status = breakdown.requests == 0
                    ? "No local sessions in this window"
                    : "No skill or subagent usage in this window"
            }
        }
        statusLabel.isHidden = status == nil
        if let status { statusLabel.setStyledText(status) }

        needsLayout = true
    }

    // MARK: - Interaction

    private var headerRect: NSRect {
        NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard headerRect.contains(point) else { return }
        onToggleExpanded?()
    }

    override func resetCursorRects() {
        addCursorRect(headerRect, cursor: .pointingHand)
    }

    override func accessibilityLabel() -> String? { "What's contributing to your limits usage" }
    override func accessibilityRole() -> NSAccessibility.Role? { .disclosureTriangle }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let x = Theme.Metric.sectionPaddingX
        let width = contentWidth

        disclosure.frame = NSRect(x: x, y: (Self.headerHeight - 12) / 2, width: 10, height: 12)
        title.frame = NSRect(x: x + 16, y: (Self.headerHeight - 14) / 2,
                             width: max(0, width - 16), height: 14)

        guard isExpanded else { return }
        var y = Self.headerHeight

        let toggleSize = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: x, y: y, width: toggleSize.width, height: WindowToggle.height)
        y += WindowToggle.height + 8

        noteLabel.frame = NSRect(x: x, y: y, width: width, height: noteHeight)
        y += noteHeight + 6

        spanLabel.frame = NSRect(x: x, y: y, width: width, height: 15)
        y += 15 + 8

        if !statusLabel.isHidden {
            statusLabel.frame = NSRect(x: x, y: y, width: width, height: 16)
            y += 20
        }
        for table in [skillsTable, agentsTable] where !table.isHidden {
            table.frame = NSRect(x: x, y: y, width: width, height: table.fittingHeight)
            y += table.fittingHeight + 8
        }
    }
}
