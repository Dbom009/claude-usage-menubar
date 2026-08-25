import AppKit

/// Design tokens from `docs/design_handoff_claude_usage_menubar`.
///
/// The popover and the settings menu pin themselves to a dark appearance (the
/// handoff's "translucent dark" material), so the literal white-alpha values
/// below are correct *inside* them and need no light-mode variant.
///
/// The menu bar is the one place they are not used — it is translucent over the
/// wallpaper, and a hard-coded white there disappears on a light desktop. See
/// `MenuBarController.makeTitle`.
enum Theme {

    enum Color {
        /// Progress fill, status dot.
        static let coral = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
        /// Progress fill and dot at or above the warning threshold.
        static let amber = NSColor(srgbRed: 0xE0 / 255, green: 0xA3 / 255, blue: 0x3B / 255, alpha: 1)

        /// Meter labels, percentages, menu rows.
        static let primaryText = NSColor(white: 1, alpha: 0.95)
        /// "Open Claude".
        static let buttonText = NSColor(white: 1, alpha: 0.92)
        static let buttonTextHover = NSColor.white
        /// Reset text, updated label, section label, ⌘Q. ≈5.9:1 on the popover
        /// material — do not darken it without re-checking 4.5:1.
        static let secondaryText = NSColor(srgbRed: 0x9E / 255, green: 0x9E / 255, blue: 0x9E / 255, alpha: 1)
        static let secondaryTextHover = NSColor(srgbRed: 0xC8 / 255, green: 0xC8 / 255, blue: 0xC8 / 255, alpha: 1)

        static let icon = NSColor(white: 1, alpha: 0.72)
        static let iconHover = NSColor.white

        static let barTrack = NSColor(white: 1, alpha: 0.13)
        static let divider = NSColor(white: 1, alpha: 0.12)
        static let hoverFill = NSColor(white: 1, alpha: 0.10)
    }

    enum Metric {
        static let popoverWidth: CGFloat = 320

        /// Section padding is `12 12 13`; the three rows inside sit 6 apart.
        static let sectionPaddingTop: CGFloat = 12
        static let sectionPaddingX: CGFloat = 12
        static let sectionPaddingBottom: CGFloat = 13
        static let sectionGap: CGFloat = 6

        static let labelHeight: CGFloat = 16
        static let barHeight: CGFloat = 5
        static let resetHeight: CGFloat = 14

        static let footerPadding: CGFloat = 6
        static let footerGap: CGFloat = 2

        /// The build stamp's strip below the footer row: 13pt for the line,
        /// then 7pt of breathing room to the popover's bottom edge.
        static let versionHeight: CGFloat = 13
        static let versionPaddingBottom: CGFloat = 7

        static let hairline: CGFloat = 0.5
        static let buttonRadius: CGFloat = 5

        /// 12 + 16 + 6 + 5 + 6 + 14 + 13.
        static var meterHeight: CGFloat {
            sectionPaddingTop + labelHeight + sectionGap + barHeight
                + sectionGap + resetHeight + sectionPaddingBottom
        }
    }

    enum Font {
        /// 13 / 16, weight 590 — SF Pro semibold is what 590 resolves to.
        static let meterLabel = NSFont.systemFont(ofSize: 13, weight: .semibold)
        /// 13 / 16, weight 500, tabular.
        static let value = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        /// 13 / 16, weight 500 — buttons and menu rows.
        static let control = NSFont.systemFont(ofSize: 13, weight: .medium)
        /// 11 / 14 — reset text, updated label, section label.
        static let secondary = NSFont.systemFont(ofSize: 11, weight: .regular)
        /// 10 / 13 — the build stamp. Smaller than `secondary` because it is
        /// reference information, not something anyone reads twice. It keeps
        /// `secondaryText`'s colour rather than a dimmer one: shrinking the
        /// type is enough to make it quiet, and dropping the contrast below
        /// 4.5:1 to make it quieter would not be.
        static let caption = NSFont.systemFont(ofSize: 10, weight: .regular)

        /// The handoff's −0.08px tracking, applied to 13pt text.
        static let tracking: CGFloat = -0.08
    }

    /// A label styled once, so every text field in the popover starts identical.
    /// Text goes in through `setStyledText`, which is the only path that keeps
    /// the handoff's tracking.
    static func label(_ font: NSFont, _ color: NSColor,
                      alignment: NSTextAlignment = .left) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = font
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        return field
    }
}

extension NSTextField {
    /// Set the string, carrying the field's own font/colour/alignment and the
    /// handoff's tracking. Plain `stringValue` drops kerning.
    func setStyledText(_ string: String, tracking: CGFloat = 0) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: textColor ?? NSColor.labelColor,
            .paragraphStyle: style,
        ]
        if tracking != 0 { attributes[.kern] = tracking }
        attributedStringValue = NSAttributedString(string: string, attributes: attributes)
    }
}
