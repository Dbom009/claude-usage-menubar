import Foundation

/// Fetches one usage snapshot. Stateless by design: the credential is read
/// fresh per call, and nothing about the token survives the function.
struct UsageClient {

    /// Synthetic data for `CLAUDE_USAGE_DEMO=1`, so the UI is fully verifiable
    /// before the endpoint is known.
    static var demoMode: Bool { ProcessInfo.processInfo.environment["CLAUDE_USAGE_DEMO"] == "1" }

    /// Ephemeral, and this is load-bearing — not a default worth copying past.
    ///
    /// `URLSession.shared` writes through a persistent `URLCache`, and the
    /// entry it stores serialises the *request*, headers included. That put
    /// `Authorization: Bearer sk-ant-oat…` in cleartext in
    /// `~/Library/Caches/co.steinand.claudeusage/Cache.db`, readable by any
    /// process running as the user with no Keychain prompt — which is exactly
    /// the exposure the per-poll Keychain read exists to avoid. A request-level
    /// `cachePolicy` does not help: it governs reads from the cache, not writes
    /// to it. The fix has to be at the session.
    ///
    /// `.ephemeral` keeps cache, cookies and credentials in memory only.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    func fetch() async throws -> UsageSnapshot {
        if Self.demoMode { return Self.demoSnapshot() }

        let credential = try CredentialStore.load()
        guard !credential.isExpired else { throw UsageError.auth }

        let request = try UsageEndpoint.makeRequest(credential: credential)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost,
                 .cannotFindHost, .cannotConnectToHost, .timedOut,
                 .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
                throw UsageError.offline
            default:
                throw UsageError.decoding(error.localizedDescription)
            }
        }

        guard let http = response as? HTTPURLResponse else {
            throw UsageError.decoding("non-HTTP response")
        }

        switch http.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw UsageError.auth
        case 429:
            let retry = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init)
            throw UsageError.rateLimited(retryAfter: retry)
        default:
            throw UsageError.badStatus(http.statusCode)
        }

        let buckets = try UsageEndpoint.parse(data)
        guard !buckets.isEmpty else { throw UsageError.decoding("no rate-limit buckets in response") }
        return UsageSnapshot(buckets: buckets, fetchedAt: Date())
    }

    // MARK: - Demo

    /// The three meters from the design handoff, including one over the amber
    /// threshold — the range the design says the UI must handle.
    static func demoSnapshot() -> UsageSnapshot {
        let now = Date()
        return UsageSnapshot(
            buckets: [
                Bucket(id: Bucket.sessionID, label: UsageEndpoint.labels[Bucket.sessionID]!,
                       usedPercent: 34, resetsAt: now.addingTimeInterval(209 * 60)),
                Bucket(id: Bucket.weeklyID, label: UsageEndpoint.labels[Bucket.weeklyID]!,
                       usedPercent: 61, resetsAt: now.addingTimeInterval(2.4 * 86_400)),
                Bucket(id: Bucket.scopedPrefix + "fable", label: UsageEndpoint.scopedLabel("Fable"),
                       usedPercent: 78, resetsAt: now.addingTimeInterval(2.4 * 86_400)),
            ],
            fetchedAt: now
        )
    }
}

// MARK: - Persistence

/// Last good snapshot on disk, so the bar shows real numbers at login before
/// the first fetch returns.
enum SnapshotStore {
    static var directory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeUsage", isDirectory: true)
    }

    /// Demo runs persist to their own file. Sharing one would leave synthetic
    /// numbers in the real store, and the next live launch would show them for
    /// the second before the first fetch returns — exactly the moment this
    /// cache exists to get right.
    static var fileURL: URL {
        directory.appendingPathComponent(UsageClient.demoMode ? "last-demo.json" : "last.json")
    }

    static func load() -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(UsageSnapshot.self, from: data)
    }

    static func save(_ snapshot: UsageSnapshot) {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snapshot).write(to: fileURL, options: .atomic)
            // No token in here, but it is still account data, and the default
            // 0644 hands it to every other account on the machine for free.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: fileURL.path
            )
        } catch {
            // Persistence is a convenience, never a reason to disturb the user.
            NSLog("ClaudeUsage: could not persist snapshot: \(error.localizedDescription)")
        }
    }
}
