import Foundation

// ─────────────────────────────────────────────────────────────────────────────
// What the popover shows *under* the meters, and where it comes from.
//
// None of this is served by `/api/oauth/usage`. That endpoint returns the
// windows and their percentages and nothing else. The attribution — which
// skill, which subagent — is written locally: every request Claude Code makes
// is appended to a JSONL transcript under ~/.claude/projects, and those records
// carry `attributionSkill` and `attributionAgent`. The CLI's own /usage panel
// reads the same files, which is why it says "based on local sessions on this
// machine".
//
// Reading them costs no API budget at all. That is the point rather than a nice
// property: a monitor that spends limit to explain where the limit went would
// be part of the problem it is describing.
// ─────────────────────────────────────────────────────────────────────────────

/// Which span the breakdown covers. The CLI offers the same two.
enum UsageWindow: String, Codable, CaseIterable {
    case day, week

    var days: Int { self == .day ? 1 : 7 }
    var title: String { self == .day ? "Day" : "Week" }
    /// Sits under the toggle, so the numbers are never read against the wrong
    /// span — the two differ by more than a factor of seven on a quiet day.
    var caption: String { self == .day ? "Today" : "Last 7d" }
}

/// One table row: a skill or a subagent, and its share of the window.
struct UsageShare {
    let name: String
    let percent: Double
}

/// A finished scan.
struct LocalUsageBreakdown {
    var skills: [UsageShare] = []
    var agents: [UsageShare] = []
    /// Requests seen in the window, attributed or not. Zero is a real answer —
    /// "you have run nothing today" — and is distinct from never having
    /// scanned, which is `computedAt == nil`.
    var requests = 0
    var computedAt: Date?

    var hasRows: Bool { !skills.isEmpty || !agents.isEmpty }
}

// MARK: - Weighting

/// Per-model list price, dollars per million tokens.
///
/// Used as a *weight*, never shown as money. What an account actually spends is
/// its rate-limit budget, which is not denominated in dollars — but it is
/// model-weighted in the same direction, an Opus token costing more of the week
/// than a Haiku one. List price is the closest honest proxy obtainable without
/// asking the API for anything. Only the ratios reach the screen; an absolute
/// total would be a number this app has no business claiming.
struct ModelRate {
    let input: Double
    let output: Double

    /// Cache is priced off the input rate: a read is a tenth of it, a 5-minute
    /// write a quarter more, a 1-hour write double.
    static let cacheReadFactor = 0.1
    static let cacheWrite5mFactor = 1.25
    static let cacheWrite1hFactor = 2.0

    /// First match wins, so the order below is load-bearing: `sonnet-5` has to
    /// be tested before the generic `sonnet`, or Sonnet 5 gets billed at 4.6's
    /// rate. Matching on `contains` rather than an exact id is what lets a
    /// dated snapshot (`claude-sonnet-4-5-20250929`) land on its family.
    static func matching(_ model: String) -> ModelRate {
        for (needle, rate) in table where model.contains(needle) { return rate }
        // An id this build has never heard of is far more likely to be a new
        // frontier model than a new cheap one, and under-weighting it would
        // quietly shrink whichever skill is using it.
        return ModelRate(input: 5, output: 25)
    }

    private static let table: [(String, ModelRate)] = [
        ("fable",    ModelRate(input: 10, output: 50)),
        ("mythos",   ModelRate(input: 10, output: 50)),
        ("opus",     ModelRate(input: 5,  output: 25)),
        ("sonnet-5", ModelRate(input: 2,  output: 10)),
        ("sonnet",   ModelRate(input: 3,  output: 15)),
        ("haiku",    ModelRate(input: 1,  output: 5)),
    ]
}

/// The token counts of one API request, as a transcript records them.
struct RequestUsage {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite5m = 0
    var cacheWrite1h = 0

    var weightedInput: Double {
        Double(input)
            + Double(cacheRead) * ModelRate.cacheReadFactor
            + Double(cacheWrite5m) * ModelRate.cacheWrite5mFactor
            + Double(cacheWrite1h) * ModelRate.cacheWrite1hFactor
    }

    func weight(model: String) -> Double {
        let rate = ModelRate.matching(model)
        return (weightedInput * rate.input + Double(output) * rate.output) / 1_000_000
    }
}

// MARK: - Tallies

/// One local day's worth of weight. This is both the unit the on-disk cache
/// stores per file and the unit the windows are summed from, so switching
/// Day ⇄ Week re-reads nothing.
struct DayTally: Codable {
    var total: Double = 0
    var requests: Int = 0
    var skills: [String: Double] = [:]
    var agents: [String: Double] = [:]

    mutating func add(_ other: DayTally) {
        total += other.total
        requests += other.requests
        skills.merge(other.skills, uniquingKeysWith: +)
        agents.merge(other.agents, uniquingKeysWith: +)
    }

    /// Route one request into at most one row.
    ///
    /// The two tables partition the attributed work rather than overlapping it,
    /// which is what makes their percentages addable:
    ///
    /// - **Skills** is main-thread work under a skill — a skill record with no
    ///   agent on it.
    /// - **Subagents** is everything a subagent did, keyed by *the skill that
    ///   spawned it* where there was one, and by the agent's own type where
    ///   there was not.
    ///
    /// That second rule is the non-obvious one, and it is why a name like
    /// `build` can appear in both tables: 37% of the week was the build skill
    /// thinking, and another 13% was the subagents it spawned. Keying those
    /// subagents by type instead would scatter one skill's cost across every
    /// reviewer it happened to call, which is the opposite of what the table is
    /// for. Derived by reproducing the CLI's own /usage panel: this rule lands
    /// on its exact row set and ordering, where keying by agent type does not.
    mutating func record(weight: Double, skill: String?, agent: String?) {
        // The denominator is every request, including the unattributed ones —
        // a skill's share is its share of the whole week, not of the part that
        // happened to carry a label.
        total += weight
        requests += 1
        if agent != nil {
            agents[skill ?? agent!, default: 0] += weight
        } else if let skill {
            skills[skill, default: 0] += weight
        }
    }
}

extension Dictionary where Key == String, Value == DayTally {

    /// Sum the last `window.days` local days and turn them into table rows.
    ///
    /// The denominator is *all* weight in the window, not just the attributed
    /// part — a skill's 40% has to mean "40% of everything you spent", which is
    /// what makes the rows comparable to the meters above them. Normalising
    /// against attributed weight alone would inflate every row on a day spent
    /// mostly outside skills.
    func breakdown(window: UsageWindow, today: Int, limit: Int) -> LocalUsageBreakdown {
        var summed = DayTally()
        for offset in 0..<window.days {
            if let day = self[String(today - offset)] { summed.add(day) }
        }
        guard summed.total > 0 else {
            return LocalUsageBreakdown(requests: summed.requests, computedAt: Date())
        }
        func rows(_ source: [String: Double]) -> [UsageShare] {
            source
                .map { UsageShare(name: $0.key, percent: $0.value / summed.total * 100) }
                // A row that rounds to 0% is noise the CLI's panel does not
                // print either; sorting before the filter keeps the cut at the
                // bottom where it belongs.
                .sorted { $0.percent > $1.percent }
                .filter { $0.percent >= 0.5 }
                .prefix(limit)
                .map { $0 }
        }
        return LocalUsageBreakdown(skills: rows(summed.skills),
                                   agents: rows(summed.agents),
                                   requests: summed.requests,
                                   computedAt: Date())
    }
}

/// Local-day index for a moment in time: whole days since the epoch, shifted by
/// the zone offset *at that moment* so a week that crosses a DST change still
/// buckets each record into the day the user actually saw.
func localDayIndex(_ date: Date, zone: TimeZone = .current) -> Int {
    let shifted = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
    return Int(floor(shifted / 86_400))
}

/// Turns a transcript timestamp straight into a local day index.
///
/// Hand-rolled because `ISO8601DateFormatter` was, measurably, the most
/// expensive single thing in a scan — around 45% of it, more than decoding the
/// JSON that contains it — and the only thing this pass wants from a timestamp
/// is which day it landed on. Parsing six integers out of a fixed layout is
/// most of an order of magnitude cheaper than building a `Date` to throw away.
struct DayResolver {

    private let zone: TimeZone
    /// Zone offsets, keyed by whole UTC hour. Bounded by the retention window
    /// (a couple of hundred entries), and exact rather than merely close: real
    /// DST transitions land on hour boundaries, so every record inside one of
    /// these buckets genuinely shares an offset.
    private var offsets: [Int: Int] = [:]

    init(zone: TimeZone = .current) { self.zone = zone }

    mutating func day(from stamp: String) -> Int? {
        guard let (year, month, dayOfMonth, hour, minute, second) = Self.fields(of: stamp) else {
            // Nothing in the current format reaches this, but a stamp that
            // stops matching should cost one slow parse rather than silently
            // dropping the record out of the totals.
            return ISO8601DateFormatter().date(from: stamp).map { localDayIndex($0, zone: zone) }
        }
        let utcSeconds = Self.daysFromCivil(year: year, month: month, day: dayOfMonth) * 86_400
            + hour * 3600 + minute * 60 + second

        let hourKey = Int(floor(Double(utcSeconds) / 3600))
        let offset: Int
        if let cached = offsets[hourKey] {
            offset = cached
        } else {
            offset = zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(utcSeconds)))
            offsets[hourKey] = offset
        }
        return Int(floor(Double(utcSeconds + offset) / 86_400))
    }

    /// The six leading integers of `2026-08-28T17:25:57.353Z`, taken as
    /// whatever digits appear between separators. Written against the shape
    /// rather than an exact template, so the same code reads the form without
    /// fractional seconds.
    private static func fields(of stamp: String) -> (Int, Int, Int, Int, Int, Int)? {
        var parsed = (0, 0, 0, 0, 0, 0)
        var current = 0
        var index = 0
        var sawDigit = false

        for byte in stamp.utf8 {
            if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                current = current * 10 + Int(byte - UInt8(ascii: "0"))
                sawDigit = true
                continue
            }
            guard sawDigit else { continue }
            switch index {
            case 0: parsed.0 = current
            case 1: parsed.1 = current
            case 2: parsed.2 = current
            case 3: parsed.3 = current
            case 4: parsed.4 = current
            default: parsed.5 = current
            }
            index += 1
            current = 0
            sawDigit = false
            if index == 6 { break }
        }
        // A stamp ending on its seconds digits — no fractional part, no `Z` —
        // leaves the last field unterminated.
        if index == 5, sawDigit {
            parsed.5 = current
            index = 6
        }

        guard index == 6,
              parsed.0 > 1970, parsed.1 >= 1, parsed.1 <= 12, parsed.2 >= 1, parsed.2 <= 31,
              parsed.3 <= 23, parsed.4 <= 59, parsed.5 <= 60 else { return nil }
        return parsed
    }

    /// Howard Hinnant's days-from-civil: a calendar date to days since the
    /// epoch, with no calendar object and no allocation.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let shifted = year - (month <= 2 ? 1 : 0)
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400                                  // [0, 399]
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
