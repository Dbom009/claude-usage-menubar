import AppKit

/// The popover's vibrancy material, which also owns the body's frame.
///
/// It lays the body out from its own `bounds` rather than letting an
/// autoresizing mask do it. That mask resizes a subview by the *delta* between
/// the superview's old and new size, and this view is born at zero size —
/// `NSPopover` only gives it real dimensions when it first displays. Growing
/// 0×0 → 320×255 left the body mis-framed, so the first open of a launch drew
/// an empty popover; the second was fine, because by then there was no resize
/// left to get wrong.
final class PopoverBackgroundView: NSVisualEffectView {
    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
    }
}

/// The 320pt popover body: the meter sections, the collapsible attribution
/// section, then the footer.
///
/// Vertical layout is done by hand rather than with a stack view — the sections
/// are fixed-height, the dividers are 0.5pt, and `NSStackView` rounds spacing to
/// whole points, which loses the hairlines.
final class PopoverContentView: NSView {

    var onRefresh: (() -> Void)?
    var onOpenClaude: (() -> Void)?
    /// Passed the gear itself, so the settings menu can anchor to it.
    var onSettings: ((NSView) -> Void)?
    var onToggleBreakdown: (() -> Void)?
    var onSelectWindow: ((UsageWindow) -> Void)?

    private var meters: [MeterView] = []
    private var skeletons: [MeterSkeletonView] = []
    private var dividers: [DividerView] = []

    /// How many rows the skeleton stands in for. The design's three — and after
    /// the first successful fetch the persisted snapshot means the skeleton is
    /// never seen again, so guessing wrong costs one launch, once.
    private static let skeletonRows = 3

    private var showsSkeleton = false {
        didSet {
            guard showsSkeleton != oldValue else { return }
            rebuildSkeleton()
        }
    }
    private let emptyLabel = Theme.label(Theme.Font.meterLabel, Theme.Color.secondaryText,
                                         alignment: .center)

    private let breakdownDivider = DividerView()
    private let breakdown = BreakdownView()

    private let footerDivider = DividerView()
    /// "0.2.0 (b4cb1c5)". Static for the life of the process — the bundle it
    /// reads cannot change under a running app — so it is set once, in `init`.
    private let versionLabel = Theme.label(Theme.Font.caption, Theme.Color.secondaryText)
    private let gearButton: FooterButton
    private let refreshButton: FooterButton
    private let openButton: FooterButton

    /// Bucket ids the meters are currently built for. Rebuilding only when this
    /// changes keeps the popover from flickering on every one-second tick.
    private var renderedIDs: [String] = []

    override var isFlipped: Bool { true }

    init() {
        gearButton = FooterButton(
            symbol: "gearshape",
            iconSide: .leading,
            iconSize: 15,
            padding: NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6),
            iconColor: Theme.Color.icon,
            hoverIconColor: Theme.Color.iconHover,
            accessibilityLabel: "Settings"
        )
        refreshButton = FooterButton(
            symbol: "arrow.clockwise",
            title: "Updated just now",
            iconSide: .leading,
            iconSize: 13,
            font: Theme.Font.secondary,
            padding: NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6),
            textColor: Theme.Color.secondaryText,
            hoverTextColor: Theme.Color.secondaryTextHover,
            accessibilityLabel: "Refresh"
        )
        openButton = FooterButton(
            symbol: "arrow.up.forward.app",
            title: "Open Claude",
            iconSide: .trailing,
            iconSize: 11,
            padding: NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7),
            accessibilityLabel: "Open Claude"
        )

        super.init(frame: NSRect(x: 0, y: 0, width: Theme.Metric.popoverWidth, height: 100))

        emptyLabel.setStyledText("No usage data yet")
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        versionLabel.setStyledText(Version.display)
        versionLabel.toolTip = "Version and the commit this build came from"
        addSubview(versionLabel)

        addSubview(breakdownDivider)
        addSubview(breakdown)
        breakdown.onToggleExpanded = { [weak self] in self?.onToggleBreakdown?() }
        breakdown.onSelectWindow = { [weak self] window in self?.onSelectWindow?(window) }

        addSubview(footerDivider)
        addSubview(gearButton)
        addSubview(refreshButton)
        addSubview(openButton)

        gearButton.onClick = { [weak self] in
            guard let self else { return }
            self.onSettings?(self.gearButton)
        }
        refreshButton.onClick = { [weak self] in self?.onRefresh?() }
        openButton.onClick = { [weak self] in self?.onOpenClaude?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Sizing

    private var footerHeight: CGFloat {
        Theme.Metric.footerPadding * 2 + max(gearButton.intrinsicContentSize.height,
                                             openButton.intrinsicContentSize.height)
    }

    /// Height for the sections currently built. The popover reads this to size
    /// itself, so it has to be exact rather than approximate.
    var fittingHeight: CGFloat {
        let rows = meters.isEmpty ? (showsSkeleton ? skeletons.count : 1) : meters.count
        // One between each pair of meters, one above the attribution section,
        // one above the footer.
        let hairlines = CGFloat(dividers.count + 2) * Theme.Metric.hairline
        return CGFloat(rows) * MeterView.height + hairlines + breakdown.fittingHeight
            + footerHeight + versionStripHeight
    }

    /// The stamp's own strip. Kept separate from `footerHeight` because the
    /// footer's padding centres the buttons in their row, and folding the two
    /// together would push the buttons off-centre.
    private var versionStripHeight: CGFloat {
        Theme.Metric.versionHeight + Theme.Metric.versionPaddingBottom
    }

    // MARK: - Rendering

    func render(_ state: AppState) {
        let buckets = state.snapshot?.buckets ?? []
        let ids = buckets.map(\.id)
        if ids != renderedIDs {
            rebuildMeters(count: buckets.count)
            renderedIDs = ids
        }

        // No data *and* no reason to think it isn't coming — the first fetch of
        // the first launch. Anything else with no data is a failure, and a
        // skeleton there would promise numbers that are not on their way.
        showsSkeleton = buckets.isEmpty && state.status.isTrustworthy && !state.paused
        emptyLabel.isHidden = !buckets.isEmpty || showsSkeleton
        // Paused numbers are as suspect as stale ones: nothing is refreshing
        // them. Dimming is the answer to the handoff's open question 1.
        let dimmed = state.isStale
            || state.paused
            || !state.status.isTrustworthy

        for (meter, bucket) in zip(meters, buckets) {
            meter.bucket = bucket
            meter.dimmed = dimmed
        }

        renderFooter(state)
        needsLayout = true
    }

    /// The attribution section, which is driven by the transcript scan rather
    /// than by the poller — separate call, separate cadence.
    func renderBreakdown(expanded: Bool, window: UsageWindow,
                         data: LocalUsageBreakdown?, scanning: Bool) {
        breakdown.render(expanded: expanded, window: window,
                         breakdown: data, scanning: scanning)
        needsLayout = true
    }

    /// Only the parts that change second to second.
    func tick(_ state: AppState) {
        meters.forEach { $0.tick() }
        renderFooter(state)
    }

    private func renderFooter(_ state: AppState) {
        refreshButton.setSpinning(state.refreshing)

        if state.refreshing {
            refreshButton.setTitle("Updating…", color: Theme.Color.secondaryText)
        } else if state.paused {
            // Both facts matter while paused: that nothing is polling, and how
            // old the numbers on screen actually are. Pausing is a deliberate
            // act, so it outranks whatever the last poll came back with.
            let age = state.snapshot.map { " · \(Format.age($0.age))" } ?? ""
            refreshButton.setTitle("Paused\(age)", color: Theme.Color.secondaryText)
        } else if let failure = state.status.failureLabel {
            // Not in the design; the handoff asks for exactly this treatment in
            // its open question 2 — same 11pt slot, amber. The countdown is the
            // load-bearing half during a 429: without it the control reads as
            // broken, because clicking it inside the cool-off does nothing.
            var wait = ""
            if let until = state.retryAfter, until > Date() {
                wait = " · retry \(Bucket.format(duration: until.timeIntervalSinceNow))"
            }
            refreshButton.setTitle(failure + wait, color: Theme.Color.amber)
        } else if let snapshot = state.snapshot {
            refreshButton.setTitle("Updated \(Format.age(snapshot.age))",
                                   color: Theme.Color.secondaryText)
        } else if showsSkeleton {
            // The skeleton is on screen saying "numbers are coming"; "No data
            // yet" underneath it would say the opposite.
            refreshButton.setTitle("Loading…", color: Theme.Color.secondaryText)
        } else {
            refreshButton.setTitle("No data yet", color: Theme.Color.secondaryText)
        }

        refreshButton.toolTip = state.status.detail
        needsLayout = true
    }

    private func rebuildMeters(count: Int) {
        (meters as [NSView] + dividers as [NSView]).forEach { $0.removeFromSuperview() }
        meters = (0..<count).map { _ in MeterView() }
        // One hairline *between* sections; the footer brings its own.
        dividers = (0..<max(0, count - 1)).map { _ in DividerView() }
        (meters as [NSView] + dividers as [NSView]).forEach(addSubview)
    }

    private func rebuildSkeleton() {
        skeletons.forEach { $0.removeFromSuperview() }
        skeletons = []
        guard showsSkeleton else { return }

        skeletons = (0..<Self.skeletonRows).map { index in
            let row = MeterSkeletonView()
            row.index = index
            addSubview(row)
            return row
        }
        // Dividers are shared with the real rows, and `rebuildMeters` sized
        // them for zero buckets — the skeleton needs its own set.
        dividers.forEach { $0.removeFromSuperview() }
        dividers = (0..<(Self.skeletonRows - 1)).map { _ in
            let divider = DividerView()
            addSubview(divider)
            return divider
        }
        skeletons.forEach { $0.startPulsing() }
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        var y: CGFloat = 0

        // Real rows and skeleton rows are mutually exclusive and share the same
        // stride, so one loop lays out whichever is present.
        let rows: [NSView] = meters.isEmpty ? skeletons : meters

        if rows.isEmpty {
            emptyLabel.frame = NSRect(x: 0, y: (MeterView.height - 16) / 2, width: width, height: 16)
            y = MeterView.height
        } else {
            for (index, row) in rows.enumerated() {
                row.frame = NSRect(x: 0, y: y, width: width, height: MeterView.height)
                y += MeterView.height
                if index < dividers.count {
                    dividers[index].frame = NSRect(x: 0, y: y, width: width,
                                                   height: Theme.Metric.hairline)
                    y += Theme.Metric.hairline
                }
            }
        }

        breakdownDivider.frame = NSRect(x: 0, y: y, width: width, height: Theme.Metric.hairline)
        y += Theme.Metric.hairline

        let breakdownHeight = breakdown.fittingHeight
        breakdown.frame = NSRect(x: 0, y: y, width: width, height: breakdownHeight)
        y += breakdownHeight

        footerDivider.frame = NSRect(x: 0, y: y, width: width, height: Theme.Metric.hairline)
        y += Theme.Metric.hairline

        let padding = Theme.Metric.footerPadding
        let rowHeight = footerHeight - padding * 2

        // A flexible spacer pushes the last button to the right edge; its left
        // edge is also the wall the other two are not allowed through.
        let openSize = openButton.intrinsicContentSize
        let openX = width - padding - openSize.width
        var x = padding

        for button in [gearButton, refreshButton] {
            // The refresh label is the one that grows — "Rate limited · retry
            // 58m" is half again the width of "Updated just now" — so it is
            // clamped to the space actually left, and truncates inside that.
            let available = max(0, openX - Theme.Metric.footerGap - x)
            let size = button.intrinsicContentSize
            let clamped = min(size.width, available)
            button.frame = NSRect(x: x, y: y + padding + (rowHeight - size.height) / 2,
                                  width: clamped, height: size.height)
            x += clamped + Theme.Metric.footerGap
        }

        openButton.frame = NSRect(x: openX,
                                  y: y + padding + (rowHeight - openSize.height) / 2,
                                  width: openSize.width, height: openSize.height)

        // Under the gear, on the content margin the meters use — so it reads as
        // the bottom of the same column rather than as a stray line.
        let stampX = Theme.Metric.sectionPaddingX
        versionLabel.frame = NSRect(x: stampX,
                                    y: y + footerHeight,
                                    width: max(0, width - stampX * 2),
                                    height: Theme.Metric.versionHeight)
    }
}
