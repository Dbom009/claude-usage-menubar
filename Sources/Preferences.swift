import Foundation

/// Everything the settings menu writes. One `UserDefaults` key per switch, read
/// on demand — there is no in-memory copy to keep in sync.
enum Prefs {

    private static let defaults = UserDefaults.standard

    private enum Key {
        static let pinned = "pinnedBucketIDs"
        static let hideCountdown = "hideCountdown"
        static let notifyAtThreshold = "notifyAtThreshold"
        static let paused = "paused"
        static let warnAt = "warnAt"
        static let notified = "notifiedResets"
        static let breakdownWindow = "breakdownWindow"
    }

    // MARK: - Pins

    /// Which buckets appear in the menu bar title. The dropdown always shows all
    /// of them.
    ///
    /// Stored as an explicit list rather than a set of exclusions: the handoff's
    /// default is *session only*, so a bucket the API adds later — a new
    /// model-scoped cap — must default to **un**pinned instead of silently
    /// widening the title.
    private static var pinnedIDs: Set<String>? {
        get {
            guard let stored = defaults.stringArray(forKey: Key.pinned) else { return nil }
            return Set(stored)
        }
        set { defaults.set(newValue.map { Array($0).sorted() }, forKey: Key.pinned) }
    }

    static func isPinned(_ bucket: Bucket) -> Bool {
        guard let pinnedIDs else { return bucket.isSession }   // first run
        return pinnedIDs.contains(bucket.id)
    }

    /// Returns the new state.
    @discardableResult
    static func togglePin(_ bucket: Bucket, in buckets: [Bucket]) -> Bool {
        // Materialise the implicit first-run default before mutating it, so
        // unpinning the session does not accidentally pin everything else.
        var ids = pinnedIDs ?? Set(buckets.filter(\.isSession).map(\.id))
        let nowPinned = !ids.contains(bucket.id)
        if nowPinned { ids.insert(bucket.id) } else { ids.remove(bucket.id) }
        pinnedIDs = ids
        return nowPinned
    }

    // MARK: - Switches

    /// Defaults to on. `bool(forKey:)` returns false for an absent key, so the
    /// two on-by-default switches store their inverse.
    static var showCountdown: Bool {
        get { !defaults.bool(forKey: Key.hideCountdown) }
        set { defaults.set(!newValue, forKey: Key.hideCountdown) }
    }

    static var notifyAtThreshold: Bool {
        get { defaults.bool(forKey: Key.notifyAtThreshold) }
        set { defaults.set(newValue, forKey: Key.notifyAtThreshold) }
    }

    static var paused: Bool {
        get { defaults.bool(forKey: Key.paused) }
        set { defaults.set(newValue, forKey: Key.paused) }
    }

    /// Percentage at or above which a meter turns amber. No UI yet — the
    /// Preferences… window it belongs in is not designed.
    static var warnAt: Int {
        get {
            let stored = defaults.integer(forKey: Key.warnAt)
            return (1...100).contains(stored) ? stored : 80
        }
        set { defaults.set(min(max(newValue, 1), 100), forKey: Key.warnAt) }
    }

    /// Which span the attribution section is showing. Persisted because it is
    /// a reading preference rather than a state — somebody who works in daily
    /// slices should not re-pick "Day" every launch.
    ///
    /// Whether the section is *open* is deliberately not persisted: it doubles
    /// the popover's height, and that should be something you asked for on the
    /// launch you asked it on.
    static var breakdownWindow: UsageWindow {
        get {
            defaults.string(forKey: Key.breakdownWindow)
                .flatMap(UsageWindow.init(rawValue:)) ?? .week
        }
        set { defaults.set(newValue.rawValue, forKey: Key.breakdownWindow) }
    }

    // MARK: - Notification bookkeeping

    /// Reset date a bucket was last notified for, so a meter that stays over the
    /// threshold fires once per period rather than once per poll.
    static func notifiedReset(for id: String) -> Date? {
        guard let stamps = defaults.dictionary(forKey: Key.notified) as? [String: Double],
              let stamp = stamps[id] else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    static func recordNotified(_ id: String, reset: Date?) {
        var stamps = (defaults.dictionary(forKey: Key.notified) as? [String: Double]) ?? [:]
        // A bucket with no reset date gets the current time, which still stops
        // the notification repeating on the very next poll.
        stamps[id] = (reset ?? Date()).timeIntervalSince1970
        defaults.set(stamps, forKey: Key.notified)
    }
}
