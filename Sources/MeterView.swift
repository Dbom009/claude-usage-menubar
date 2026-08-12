import AppKit

/// One meter section of the popover:
///
///     Current session                     34%
///     ████████░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
///     Resets 3:00 PM
///
/// Read-only — pinning moved to the settings menu, so nothing here is clickable.
final class MeterView: NSView {

    static var height: CGFloat { Theme.Metric.meterHeight }

    private let label = Theme.label(Theme.Font.meterLabel, Theme.Color.primaryText)
    private let percent = Theme.label(Theme.Font.value, Theme.Color.primaryText, alignment: .right)
    private let reset = Theme.label(Theme.Font.secondary, Theme.Color.secondaryText)
    private let bar = BarView()

    /// Everything the row draws. Set it; the row re-renders.
    var bucket: Bucket? { didSet { render() } }

    /// Stale or paused data is dimmed rather than hidden — the numbers are
    /// still the last true ones, they are just not current.
    var dimmed: Bool = false { didSet { render() } }

    /// Top-down maths matches the handoff's padding table.
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Theme.Metric.popoverWidth, height: Self.height))
        for view in [label, percent, reset, bar] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Re-read the clock without touching anything else — the reset line flips
    /// from a weekday to a bare time when the window rolls into today.
    func tick() { render() }

    override func layout() {
        super.layout()
        typealias m = Theme.Metric
        let x = m.sectionPaddingX
        let width = bounds.width - x * 2

        // Row 1: label and percentage share a baseline, so they share a box.
        let percentWidth = min(percent.fittingSize.width, width * 0.4)
        percent.frame = NSRect(x: x + width - percentWidth, y: m.sectionPaddingTop,
                               width: percentWidth, height: m.labelHeight)
        // 8px minimum gap between the two, per the handoff.
        label.frame = NSRect(x: x, y: m.sectionPaddingTop,
                             width: max(0, width - percentWidth - 8), height: m.labelHeight)

        let barY = m.sectionPaddingTop + m.labelHeight + m.sectionGap
        bar.frame = NSRect(x: x, y: barY, width: width, height: m.barHeight)

        reset.frame = NSRect(x: x, y: barY + m.barHeight + m.sectionGap,
                             width: width, height: m.resetHeight)
    }

    private func render() {
        guard let bucket else { return }
        let alpha: CGFloat = dimmed ? 0.5 : 1

        label.textColor = Theme.Color.primaryText.withAlphaComponent(0.95 * alpha)
        percent.textColor = label.textColor
        reset.textColor = Theme.Color.secondaryText.withAlphaComponent(alpha)

        label.setStyledText(bucket.label, tracking: Theme.Font.tracking)
        percent.setStyledText("\(Int(bucket.usedPercent.rounded()))%", tracking: Theme.Font.tracking)
        reset.setStyledText(bucket.resetText() ?? "")

        bar.fraction = max(0, min(1, bucket.usedPercent / 100))
        bar.fillColor = bucket.severity.fillColor.withAlphaComponent(alpha)
        needsLayout = true
    }
}

/// The 5pt progress bar. Fully rounded at that height, which is what the
/// handoff's 3px radius amounts to.
final class BarView: NSView {

    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var fillColor: NSColor = Theme.Color.coral { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2

        Theme.Color.barTrack.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        guard fraction > 0 else { return }
        // Keep a legible sliver at 1% rather than a hairline no one can see.
        let width = max(bounds.height, bounds.width * fraction)
        fillColor.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height),
            xRadius: radius, yRadius: radius
        ).fill()
    }
}

/// A meter section before there is anything to put in it.
///
/// Only ever seen on a genuine cold start — every launch after the first has a
/// persisted snapshot to draw immediately. Its blocks sit on the *same*
/// geometry as `MeterView`'s rows, so when the real numbers land nothing moves;
/// the placeholders are replaced in place.
final class MeterSkeletonView: NSView {

    static var height: CGFloat { MeterView.height }

    /// Varies the block widths per row. Three identical rows read as a
    /// rendering glitch; three different ones read as text that hasn't arrived.
    var index: Int = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    private static let labelWidths: [CGFloat] = [104, 128, 96]
    private static let resetWidths: [CGFloat] = [88, 108, 108]

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Theme.Metric.popoverWidth, height: Self.height))
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A slow opacity pulse, staggered a beat per row so the group reads as
    /// loading rather than as a static grey mock. Nothing else in this UI
    /// animates except the refresh spin, so it is kept deliberately quiet.
    func startPulsing() {
        guard let layer, layer.animation(forKey: "pulse") == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.45
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.timeOffset = Double(index) * 0.18
        layer.add(pulse, forKey: "pulse")
    }

    override func draw(_ dirtyRect: NSRect) {
        typealias m = Theme.Metric
        let x = m.sectionPaddingX
        let width = bounds.width - x * 2

        func block(_ rect: NSRect, radius: CGFloat = 3) {
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }

        Theme.Color.barTrack.withAlphaComponent(0.09).setFill()

        // Row 1 — the label, and the percentage hugging the right edge. Both
        // are 10pt blocks on a 16pt line, which is about the ink a 13pt string
        // actually puts down.
        let row1 = m.sectionPaddingTop + (m.labelHeight - 10) / 2
        block(NSRect(x: x, y: row1, width: Self.labelWidths[index % 3], height: 10))
        block(NSRect(x: x + width - 30, y: row1, width: 30, height: 10))

        // Row 2 — the bar's own track, empty. This one is the real token, not a
        // placeholder: an unfilled track is exactly what 0% looks like.
        let barY = m.sectionPaddingTop + m.labelHeight + m.sectionGap
        Theme.Color.barTrack.setFill()
        block(NSRect(x: x, y: barY, width: width, height: m.barHeight),
              radius: m.barHeight / 2)

        // Row 3 — the reset line.
        Theme.Color.barTrack.withAlphaComponent(0.09).setFill()
        let row3 = barY + m.barHeight + m.sectionGap + (m.resetHeight - 8) / 2
        block(NSRect(x: x, y: row3, width: Self.resetWidths[index % 3], height: 8), radius: 2.5)
    }
}

/// A full-bleed 0.5pt hairline. Its own view so the stack can space on it.
final class DividerView: NSView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Theme.Metric.hairline)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.divider.setFill()
        bounds.fill()
    }
}
