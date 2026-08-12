import AppKit

/// Builds the menu bar item's title: `● 34% · W 61% · F 78% · 3h 29m`.
///
/// Split out from the controller because it is the one piece of this UI with
/// real branching — four pin combinations, the countdown switch, the degraded
/// state — and it is the only piece that can be rendered without a status item.
enum StatusTitle {

    private static let textSize: CGFloat = 13
    private static let dotSize: CGFloat = 9

    /// The design specifies `rgba(255,255,255,0.9)` for the numbers, which is a
    /// dark-menu-bar assumption. The real menu bar is translucent: in Light Mode
    /// over a dark wallpaper it *looks* dark, but a hard-coded white vanishes
    /// the moment the wallpaper is light, and `labelColor` resolves to black and
    /// vanishes the other way. There is no dynamic colour that tracks it.
    ///
    /// So the numbers set **no** foreground colour at all and let AppKit paint
    /// the button — which is what keeps the system's own menu extras readable.
    /// The design's 0.9/0.72 hierarchy survives as `systemGray` on the secondary
    /// runs, which reads on either background, and the dot keeps its exact
    /// coral/amber, both of which also read on either.
    static func make(_ state: AppState) -> NSAttributedString {
        // Grey is for numbers that can no longer be trusted — stale, auth,
        // offline, error, or monitoring deliberately paused.
        let isDegraded = (state.snapshot?.isStale ?? false)
            || state.paused
            || !state.status.isTrustworthy

        func run(_ string: String, secondary: Bool) -> NSAttributedString {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: textSize, weight: .medium),
                .kern: Theme.Font.tracking,
            ]
            // No entry at all means "whatever colour the button is using".
            if isDegraded || secondary { attributes[.foregroundColor] = NSColor.systemGray }
            return NSAttributedString(string: string, attributes: attributes)
        }

        let title = NSMutableAttributedString()

        guard let snapshot = state.snapshot, let session = snapshot.session else {
            title.append(dot(color: .systemGray))
            title.append(run(" Claude", secondary: true))
            return title
        }

        // The dot is the session meter's colour and is always present — it is
        // the one thing left when every meter is unpinned.
        title.append(dot(color: isDegraded ? .systemGray : session.severity.fillColor))

        var segments: [NSAttributedString] = []
        for bucket in snapshot.pinned {
            let segment = NSMutableAttributedString()
            // `W`, `F` — the session's own segment goes unprefixed, since the
            // dot in front of it already says which meter it is.
            if let prefix = bucket.pinPrefix {
                segment.append(run("\(prefix) ", secondary: true))
            }
            segment.append(run("\(Int(bucket.usedPercent.rounded()))%", secondary: false))
            segments.append(segment)
        }

        // The countdown is the session's, shown however many meters are pinned,
        // and always last — at the far right of the item.
        if Prefs.showCountdown, let countdown = session.countdown() {
            segments.append(run(countdown, secondary: true))
        }

        for (index, segment) in segments.enumerated() {
            title.append(run(index == 0 ? " " : " · ", secondary: true))
            title.append(segment)
        }

        return title
    }

    /// A 9×9 filled circle as a text attachment. An attachment rather than a `●`
    /// glyph so the diameter is exactly the design's 9pt and the gap after it is
    /// a spacing decision rather than whatever the font's sidebearing happens to
    /// be.
    private static func dot(color: NSColor) -> NSAttributedString {
        let side = dotSize
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        // Nudged onto the optical centre of the 13pt text beside it.
        attachment.bounds = NSRect(x: 0, y: -1, width: side, height: side)
        return NSAttributedString(attachment: attachment)
    }
}
