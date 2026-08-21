import AppKit

/// A footer control: an SF Symbol, a label, or both, on a rounded hover fill.
///
/// Not an `NSButton` — the three footer controls differ in icon side, text
/// size, padding and hover colours, and a bezel-less `NSButton` fights every
/// one of those. Drawing the background here is less code than overriding a
/// cell, and it is the only place the spin animation needs to live.
final class FooterButton: NSControl {

    enum IconSide { case leading, trailing }

    private let iconView = NSImageView()
    private let titleField = Theme.label(Theme.Font.control, Theme.Color.buttonText)

    private var iconSide: IconSide = .leading
    private var iconSize: CGFloat = 15
    private var gap: CGFloat = 5
    private var padding: NSEdgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)

    private var restingIconColor = Theme.Color.icon
    private var hoverIconColor = Theme.Color.iconHover
    private var restingTextColor = Theme.Color.buttonText
    private var hoverTextColor = Theme.Color.buttonTextHover

    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            applyColors()
            needsDisplay = true
        }
    }

    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }

    /// - Parameters:
    ///   - symbol: SF Symbol name. `nil` for a text-only control.
    ///   - title: `nil` for an icon-only control.
    init(symbol: String?,
         title: String? = nil,
         iconSide: IconSide = .leading,
         iconSize: CGFloat = 15,
         font: NSFont = Theme.Font.control,
         gap: CGFloat = 5,
         padding: NSEdgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6),
         textColor: NSColor = Theme.Color.buttonText,
         hoverTextColor: NSColor = Theme.Color.buttonTextHover,
         iconColor: NSColor? = nil,
         hoverIconColor: NSColor? = nil,
         accessibilityLabel: String? = nil) {
        super.init(frame: .zero)

        self.iconSide = iconSide
        self.iconSize = iconSize
        self.gap = gap
        self.padding = padding
        self.restingTextColor = textColor
        self.hoverTextColor = hoverTextColor
        // Icon-with-text controls tint the glyph to match their text; the
        // icon-only gear is the one that uses the dedicated icon colours.
        self.restingIconColor = iconColor ?? textColor
        self.hoverIconColor = hoverIconColor ?? hoverTextColor

        titleField.font = font
        if let title {
            titleField.setStyledText(title, tracking: font.pointSize >= 13 ? Theme.Font.tracking : 0)
            addSubview(titleField)
        }

        if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityLabel)
            iconView.symbolConfiguration = NSImage.SymbolConfiguration(
                pointSize: iconSize, weight: .regular
            )
            iconView.imageScaling = .scaleProportionallyUpOrDown
            // Tinting needs a template image; SF Symbols already are, but an
            // explicit set survives a symbol that is not.
            iconView.image?.isTemplate = true
            iconView.wantsLayer = true
            addSubview(iconView)
        }

        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel ?? title)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Replace the label in place. Used by the refresh control, whose text
    /// changes on every tick.
    func setTitle(_ title: String, color: NSColor? = nil) {
        if let color {
            restingTextColor = color
            if !hasIconOnly { restingIconColor = color }
        }
        titleField.textColor = isHovered ? hoverTextColor : restingTextColor
        titleField.setStyledText(title, tracking: (titleField.font?.pointSize ?? 13) >= 13
                                 ? Theme.Font.tracking : 0)
        if titleField.superview == nil { addSubview(titleField) }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private var hasIconOnly: Bool { titleField.superview == nil }

    private func applyColors() {
        iconView.contentTintColor = isHovered ? hoverIconColor : restingIconColor
        titleField.textColor = isHovered ? hoverTextColor : restingTextColor
    }

    // MARK: - Layout

    override var intrinsicContentSize: NSSize {
        var width = padding.left + padding.right
        var height: CGFloat = 0

        if iconView.superview != nil {
            width += iconSize
            height = max(height, iconSize)
        }
        if titleField.superview != nil {
            let size = titleField.fittingSize
            width += size.width + (iconView.superview != nil ? gap : 0)
            height = max(height, size.height)
        }
        return NSSize(width: ceil(width), height: ceil(height + padding.top + padding.bottom))
    }

    override func layout() {
        super.layout()
        let contentHeight = bounds.height - padding.top - padding.bottom
        var x = padding.left

        func placeIcon() {
            guard iconView.superview != nil else { return }
            iconView.frame = NSRect(x: x, y: (bounds.height - iconSize) / 2,
                                    width: iconSize, height: iconSize)
            x += iconSize + (titleField.superview != nil ? gap : 0)
        }
        func placeTitle() {
            guard titleField.superview != nil else { return }
            // Never wider than the frame allows. The field truncates on the
            // tail, so a label the footer cannot fit ellipsizes rather than
            // drawing straight through the control next to it.
            let trailingIcon = iconSide == .trailing && iconView.superview != nil
            let available = max(0, bounds.width - x - padding.right
                                - (trailingIcon ? iconSize + gap : 0))
            let width = min(titleField.fittingSize.width, available)
            titleField.frame = NSRect(x: x, y: padding.top, width: width, height: contentHeight)
            x += width + (iconView.superview != nil ? gap : 0)
        }

        if iconSide == .leading { placeIcon(); placeTitle() } else { placeTitle(); placeIcon() }
    }

    // MARK: - Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    /// The cursor stays the default arrow on every control — native app
    /// behaviour, not a web pointer. Overriding this with nothing is what stops
    /// an inherited cursor rect from taking effect.
    override func resetCursorRects() {}

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        Theme.Color.hoverFill.setFill()
        NSBezierPath(roundedRect: bounds,
                     xRadius: Theme.Metric.buttonRadius,
                     yRadius: Theme.Metric.buttonRadius).fill()
    }

    // MARK: - Spin

    private static let spinKey = "spin"

    /// 360°, 0.7s, linear, infinite — only while a refresh is in flight.
    func setSpinning(_ spinning: Bool) {
        guard let layer = iconView.layer else { return }
        if spinning {
            guard layer.animation(forKey: Self.spinKey) == nil else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -Double.pi * 2      // clockwise on screen
            spin.duration = 0.7
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            layer.add(spin, forKey: Self.spinKey)
        } else {
            layer.removeAnimation(forKey: Self.spinKey)
        }
    }
}
