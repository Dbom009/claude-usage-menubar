import Foundation

// ─────────────────────────────────────────────────────────────────────────────
// STEP 1 — recorded 2026-08-10 against Claude Code 2.1.226.
//
// Request and response shape both come from a live capture, not from guesswork:
// the CLI issues `GET /api/oauth/usage` (see README § Step 1), and every field
// read below appeared in the recorded body.
// ─────────────────────────────────────────────────────────────────────────────

enum UsageEndpoint {

    static let url = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    /// Labels for the fixed top-level windows. Model-scoped buckets are not in
    /// here — they name themselves from `scope.model.display_name`, so a new
    /// model appears as its own bar without a code change.
    ///
    /// The em dash and its spaces are the design's, verbatim: `Weekly — Fable`.
    static let labels: [String: String] = [
        Bucket.sessionID: "Current session",
        Bucket.weeklyID: "Weekly — all models",
        "seven_day_opus": "Weekly — Opus",
        "seven_day_sonnet": "Weekly — Sonnet",
    ]

    /// A model-scoped week: "Weekly — Fable".
    static func scopedLabel(_ model: String) -> String { "Weekly — \(model)" }

    static func makeRequest(credential: ClaudeCredential) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Reads `limits[]` in preference to the top-level windows.
    ///
    /// Both carry the same numbers for the session and all-models weeks, but
    /// `limits[]` is the only place the model-scoped bucket appears, and it is
    /// uniform — one shape for every row. The top-level keys are the fallback
    /// for a response that omits the array; they are also noisier, mixing in
    /// codenamed buckets (`nimbus_quill`, `cinder_cove`) that mean nothing here.
    static func parse(_ data: Data) throws -> [Bucket] {
        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw UsageError.decoding(describe(error))
        }

        let fromLimits = ordered(payload.limits ?? []).compactMap(bucket(from:))
        return fromLimits.isEmpty ? topLevelBuckets(payload) : fromLimits
    }

    // MARK: - limits[]

    /// Menu bar order: session, then the all-models week, then model-scoped
    /// rows in the order the API listed them. Sorted on an explicit index
    /// because Swift's sort is not stable.
    private static func ordered(_ limits: [Limit]) -> [Limit] {
        limits.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element)
    }

    private static func bucket(from limit: Limit) -> Bucket? {
        guard let percent = limit.percent else { return nil }

        let id: String
        let label: String

        switch limit.kind {
        case "session":
            id = Bucket.sessionID
            label = labels[Bucket.sessionID]!
        case "weekly_all":
            id = Bucket.weeklyID
            label = labels[Bucket.weeklyID]!
        case "weekly_scoped":
            // "Fable", "Opus", … — whatever the account actually has a cap on.
            guard let name = limit.scope?.model?.displayName, !name.isEmpty else { return nil }
            id = Bucket.scopedPrefix + name.lowercased()
            label = scopedLabel(name)
        default:
            // A kind we have not seen. Surfacing it as its own bar is the
            // README's contract — an unknown bucket, never a silent remap.
            id = limit.kind
            label = humanized(limit.kind)
        }

        return Bucket(id: id, label: label, usedPercent: percent, resetsAt: limit.resetsAt?.date)
    }

    // MARK: - Top-level fallback

    private static func topLevelBuckets(_ payload: Payload) -> [Bucket] {
        let windows: [(String, Window?)] = [
            (Bucket.sessionID, payload.fiveHour),
            (Bucket.weeklyID, payload.sevenDay),
            ("seven_day_opus", payload.sevenDayOpus),
            ("seven_day_sonnet", payload.sevenDaySonnet),
        ]
        return windows.compactMap { key, window in
            // A bucket the plan does not include comes back `null`, and one
            // that exists but is unmeasured has a null utilization. Neither is
            // a zero, so neither gets a bar.
            guard let window, let percent = window.utilization else { return nil }
            return Bucket(
                id: key,
                label: labels[key] ?? humanized(key),
                usedPercent: percent,
                resetsAt: window.resetsAt?.date
            )
        }
    }

    // MARK: - Wire format

    private struct Payload: Decodable {
        let limits: [Limit]?
        let fiveHour: Window?
        let sevenDay: Window?
        let sevenDayOpus: Window?
        let sevenDaySonnet: Window?

        enum CodingKeys: String, CodingKey {
            case limits
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
            case sevenDayOpus = "seven_day_opus"
            case sevenDaySonnet = "seven_day_sonnet"
        }
    }

    /// A top-level window. `utilization` is a percentage, 0–100.
    private struct Window: Decodable {
        let utilization: Double?
        let resetsAt: ResetDate?

        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }
    }

    /// One row of `limits[]`. `percent` is 0–100, matching `utilization`.
    private struct Limit: Decodable {
        let kind: String
        let percent: Double?
        let resetsAt: ResetDate?
        let scope: Scope?

        struct Scope: Decodable {
            struct Model: Decodable {
                let displayName: String?
                enum CodingKeys: String, CodingKey { case displayName = "display_name" }
            }
            let model: Model?
        }

        enum CodingKeys: String, CodingKey {
            case kind, percent, scope
            case resetsAt = "resets_at"
        }

        var rank: Int {
            switch kind {
            case "session": return 0
            case "weekly_all": return 1
            case "weekly_scoped": return 2
            default: return 3
            }
        }
    }

    /// `resets_at` is ISO-8601 with **six** fractional digits and a numeric
    /// offset — `2026-08-10T21:40:01.001924+00:00`. `ISO8601DateFormatter`
    /// only accepts three, so the fraction is dropped before parsing; a
    /// countdown that ticks once a second has no use for microseconds.
    ///
    /// A numeric value is read as epoch seconds, which is the other form the
    /// CLI's own projection code tolerates.
    private struct ResetDate: Decodable {
        let date: Date?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                date = nil
            } else if let seconds = try? container.decode(Double.self) {
                date = Date(timeIntervalSince1970: seconds)
            } else if let raw = try? container.decode(String.self) {
                date = UsageEndpoint.timestamp(from: raw)
            } else {
                // An unexpected type here must not sink the whole payload:
                // the percent is the load-bearing datum, the reset decoration.
                date = nil
            }
        }
    }

    static func timestamp(from raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()

        let withoutFraction = raw.replacingOccurrences(
            of: #"\.\d+"#, with: "", options: .regularExpression
        )
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: withoutFraction) { return date }

        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }

    // MARK: - Helpers

    private static func humanized(_ key: String) -> String {
        let words = key.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        switch error {
        case .keyNotFound(let key, _): return "missing field '\(key.stringValue)'"
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx):
            let path = ctx.codingPath.map(\.stringValue).joined(separator: ".")
            return "unexpected type at '\(path.isEmpty ? "root" : path)'"
        case .dataCorrupted(let ctx): return ctx.debugDescription
        @unknown default: return "unreadable response"
        }
    }
}

enum UsageError: LocalizedError {
    case auth
    case rateLimited(retryAfter: TimeInterval?)
    case offline
    case badStatus(Int)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .auth: return "Token rejected (401/403)."
        case .rateLimited: return "Usage endpoint rate limited (429)."
        case .offline: return "Network unavailable."
        case .badStatus(let code): return "Unexpected HTTP \(code)."
        case .decoding(let why): return "Could not read response: \(why)"
        }
    }
}
