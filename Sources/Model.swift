import AppKit
import Foundation

// MARK: - Buckets

/// One rate-limit window as reported by the usage endpoint.
///
/// `id` is the *raw key* the API used, kept verbatim so a rename upstream shows
/// up as an unknown bucket rather than silently mapping onto the wrong bar.
struct Bucket: Codable {
    let id: String
    let label: String
    let usedPercent: Double
    let resetsAt: Date?

    static let sessionID = "five_hour"
    static let weeklyID = "seven_day"
    static let scopedPrefix = "weekly_scoped:"

    /// The session drives the menu bar dot and the countdown, so it is asked
    /// about by role rather than by position in the list.
    var isSession: Bool { id == Self.sessionID }

    var severity: Severity { Severity(percent: usedPercent) }

    /// Menu bar prefix — `W`eekly, `F`able. Nil for the session, which the
    /// coloured dot already stands for.
    ///
    /// Derived from the `id`, not the label: "Weekly — all models" and
    /// "Weekly — Fable" share a first letter, and taking it from the label
    /// would print `W` for both.
    var pinPrefix: String? {
        if isSession { return nil }
        if id == Self.weeklyID { return "W" }
        if id.hasPrefix(Self.scopedPrefix) {
            return id.dropFirst(Self.scopedPrefix.count).first.map { String($0).uppercased() }
        }
        return label.first.map { String($0).uppercased() }
    }

    /// "Resets 3:00 PM" / "Resets Thu 9:00 AM", or nil when the window has no
    /// reset date.
    func resetText(now: Date = Date()) -> String? {
        resetsAt.map { "Resets \(Format.reset($0, now: now))" }
    }

    /// "3h 29m", or nil when the window has no reset or has already passed.
    func countdown(now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        return Self.format(duration: remaining)
    }

    static func format(duration: TimeInterval) -> String {
        let total = Int(duration.rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }
}

/// A single poll's worth of data. Persisted verbatim so the bar shows real
/// numbers at login, before the first fetch returns.
struct UsageSnapshot: Codable {
    let buckets: [Bucket]
    let fetchedAt: Date

    /// The buckets the user has pinned into the menu bar title. The popover
    /// always shows all of them.
    var pinned: [Bucket] { buckets.filter(Prefs.isPinned) }

    /// Whose reset the menu bar counts down, and whose colour the dot takes:
    /// always the session, pinned or not — the handoff shows the countdown
    /// "regardless of how many meters are pinned". Falls back to the first
    /// bucket for a response that has no session window at all.
    var session: Bucket? { buckets.first(where: \.isSession) ?? buckets.first }

    var age: TimeInterval { Date().timeIntervalSince(fetchedAt) }

    /// Past this, the UI dims itself and shows the age rather than implying the
    /// numbers are current.
    ///
    /// Two polls, floored at five minutes. The threshold has to move with the
    /// cadence: at a ten-minute poll a fixed five-minute limit would spend most
    /// of its life calling the freshest data that exists stale.
    func isStale(pollInterval: TimeInterval) -> Bool {
        age > max(5 * 60, pollInterval * 2)
    }
}

// MARK: - Severity

/// Two states, not three: the design has one amber threshold (`Prefs.warnAt`,
/// default 80%) and nothing above it.
enum Severity {
    case normal
    case warning

    init(percent: Double, threshold: Int = Prefs.warnAt) {
        self = percent >= Double(threshold) ? .warning : .normal
    }

    /// Coral below the threshold, amber at or above it. Both read on the dark
    /// popover material *and* on a translucent menu bar in either appearance,
    /// which is why the dot is allowed to carry an explicit colour where the
    /// text beside it is not.
    var fillColor: NSColor {
        switch self {
        case .normal: return Theme.Color.coral
        case .warning: return Theme.Color.amber
        }
    }
}

// MARK: - App state

/// What the poller is currently able to tell the UI. Every case except `.ok`
/// still renders the last-known snapshot — the app never shows an empty bar.
enum FetchStatus: Equatable {
    case ok
    case authStale
    case rateLimited
    case offline
    case failed(String)

    /// Whether the numbers on screen can still be trusted. A 429 is exempt:
    /// those numbers are as fresh as the last poll — the endpoint only asked us
    /// to slow down.
    var isTrustworthy: Bool { self == .ok || self == .rateLimited }

    /// What the popover footer shows instead of the age. Every failure names
    /// itself now: a 429 rendering as "Updated 20m ago" is what hid twenty
    /// minutes of rejected polls behind a reassuring label.
    var failureLabel: String? {
        switch self {
        case .ok: return nil
        case .authStale: return "Sign-in expired"
        case .rateLimited: return "Rate limited"
        case .offline: return "Offline"
        case .failed: return "Couldn't update"
        }
    }

    var detail: String? {
        switch self {
        case .failed(let why): return why
        case .authStale: return "Run Claude Code once to refresh the token."
        case .rateLimited: return "Backing off so /usage keeps working."
        case .offline: return "No network — showing last known values."
        case .ok: return nil
        }
    }
}

struct AppState {
    var snapshot: UsageSnapshot?
    var status: FetchStatus = .ok
    /// Drives the footer's "Updating…" label and the spinning icon.
    var refreshing: Bool = false
    /// When a 429's cool-off ends, so the footer can count it down. Nil
    /// whenever the endpoint is not holding us off.
    var retryAfter: Date?
    var paused: Bool = Prefs.paused
    /// The cadence the poller is currently keeping. Only `isStale` reads it —
    /// the UI has to know what "on time" means before it can call anything late.
    var pollInterval: TimeInterval = 180

    var isStale: Bool { snapshot?.isStale(pollInterval: pollInterval) ?? false }
}

// MARK: - Formatting

enum Format {
    // Templates, not fixed formats: `j` resolves to 12- or 24-hour per the
    // user's own clock setting, which "h:mm a" would silently override.
    static let resetTime: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f
    }()

    static let resetDayTime: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEjmm")
        return f
    }()

    /// Same-day resets read better without the weekday.
    static func reset(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        return cal.isDate(date, inSameDayAs: now)
            ? resetTime.string(from: date)
            : resetDayTime.string(from: date)
    }

    /// The footer's freshness copy: "just now" / "1 min ago" / "12 min ago".
    static func age(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 45 { return "just now" }
        if s < 90 { return "1 min ago" }
        if s < 3600 { return "\((s + 30) / 60) min ago" }
        if s < 86_400 { return "\(s / 3600) hr ago" }
        return "\(s / 86_400) d ago"
    }
}
