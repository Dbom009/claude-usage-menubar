import Foundation

/// Tallies Claude Code's own transcripts into "what drove this week".
///
/// An actor because a cold pass reads a couple of hundred megabytes and decodes
/// tens of thousands of records: correct work for a background thread, fatal on
/// the one drawing the popover.
///
/// The expensive pass happens roughly once. Transcripts are append-only and
/// named per session, so a file's `(size, mtime)` pair is a sound identity —
/// if neither moved, its contribution cannot have changed, and the cached
/// per-day tally stands in for re-reading it. In practice one session file is
/// live at a time, so a warm scan re-reads that one file and skips the rest.
actor TranscriptScanner {

    /// Where the CLI keeps them. Not configurable: this is Claude Code's own
    /// layout, and a wrong path here should read as "no data" rather than as a
    /// setting somebody has to get right.
    private static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude", isDirectory: true)
        .appendingPathComponent("projects", isDirectory: true)

    /// The widest window is 7 days; the extra day covers a scan running either
    /// side of local midnight.
    private static let retentionDays = 8

    /// Rows per table. The CLI's panel shows six skills and five subagents;
    /// past that the tail is all sub-1% rows nobody acts on.
    static let maxRows = 6

    private static let newline = Data([0x0A])
    /// Cheap gate before the expensive decode. Transcripts are compact JSON —
    /// no space after the colon — and every record carries a top-level `type`.
    /// A false positive here costs one wasted decode; the check after it is
    /// what actually decides.
    private static let assistantMarker = Data(#""type":"assistant""#.utf8)

    private struct FileEntry: Codable {
        var size: Int64
        var modified: Double
        var days: [String: DayTally]
    }

    private struct Cache: Codable {
        var version: Int
        var files: [String: FileEntry]
    }

    /// Bump to discard every cached tally — the right move whenever the
    /// weighting or the parse changes, since old entries were computed under
    /// the old rules and would otherwise be blended with new ones.
    private static let cacheVersion = 3

    private var files: [String: FileEntry] = [:]
    private var loadedCache = false
    private var lastScan: Date?

    // MARK: - Public

    /// The breakdown for one window, rescanning only if the last pass is older
    /// than `maxAge`. Switching Day ⇄ Week costs nothing: both are summed from
    /// the same per-day tallies.
    func breakdown(window: UsageWindow, maxAge: TimeInterval) -> LocalUsageBreakdown {
        if lastScan == nil || Date().timeIntervalSince(lastScan!) > maxAge {
            refresh()
        }
        var days: [String: DayTally] = [:]
        for entry in files.values {
            for (day, tally) in entry.days {
                days[day, default: DayTally()].add(tally)
            }
        }
        return days.breakdown(window: window,
                              today: localDayIndex(Date()),
                              limit: Self.maxRows)
    }

    // MARK: - Scan

    private func refresh() {
        loadCacheIfNeeded()

        let now = Date()
        let cutoffDay = localDayIndex(now) - (Self.retentionDays - 1)
        // A transcript untouched since before the window cannot hold a record
        // inside it — the CLI only ever appends — so its mtime alone rules it
        // out without opening it. This is what keeps a 600MB store cheap.
        let cutoffDate = now.addingTimeInterval(-Double(Self.retentionDays) * 86_400)

        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(
            at: Self.root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }   // an unreadable project is not a reason to abandon the rest
        ) else {
            files = [:]
            lastScan = now
            return
        }

        // Built fresh rather than mutated, so a file that was deleted or has
        // aged out of the window drops out of the cache by omission.
        var fresh: [String: FileEntry] = [:]
        var resolver = DayResolver()

        for case let url as URL in walker {
            guard url.pathExtension == "jsonl" else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  let modified = values.contentModificationDate,
                  modified > cutoffDate else { continue }

            let path = url.path
            let stamp = modified.timeIntervalSince1970
            if let cached = files[path], cached.size == Int64(size), cached.modified == stamp {
                fresh[path] = cached
                continue
            }
            fresh[path] = FileEntry(size: Int64(size),
                                    modified: stamp,
                                    days: tally(url: url, cutoffDay: cutoffDay, days: &resolver))
        }

        files = fresh
        lastScan = now
        saveCache()
    }

    /// One transcript's contribution, keyed by local day.
    ///
    /// The resolver is passed in rather than made here so its zone-offset cache
    /// is built once for the whole pass instead of once per file.
    private func tally(url: URL, cutoffDay: Int, days resolver: inout DayResolver) -> [String: DayTally] {
        // Mapped rather than read: the largest session files run to several
        // megabytes, and there is no reason for all of one to be resident at
        // once when the pass is a single forward scan.
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [:] }

        /// One API request, still being assembled.
        struct Pending {
            var usage: RequestUsage
            var model: String
            var day: Int
            var skill: String?
            var agent: String?
        }

        // Streaming writes several records per request: the input and cache
        // counts repeat verbatim while `output_tokens` climbs toward its final
        // value. Summing the rows would multiply one request into three, so
        // each `requestId` keeps only its furthest-along row.
        var pending: [String: Pending] = [:]

        var lineStart = data.startIndex
        let end = data.endIndex

        while lineStart < end {
            let lineEnd = data.range(of: Self.newline, in: lineStart..<end)?.lowerBound ?? end
            let line = data[lineStart..<lineEnd]
            lineStart = lineEnd < end ? data.index(after: lineEnd) : end

            guard !line.isEmpty, line.range(of: Self.assistantMarker) != nil else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  let model = message["model"] as? String,
                  let counts = message["usage"] as? [String: Any],
                  let stamp = object["timestamp"] as? String,
                  let day = resolver.day(from: stamp) else { continue }

            guard day >= cutoffDay else { continue }

            var usage = RequestUsage()
            usage.input = counts["input_tokens"] as? Int ?? 0
            usage.output = counts["output_tokens"] as? Int ?? 0
            usage.cacheRead = counts["cache_read_input_tokens"] as? Int ?? 0
            if let creation = counts["cache_creation"] as? [String: Any] {
                usage.cacheWrite5m = creation["ephemeral_5m_input_tokens"] as? Int ?? 0
                usage.cacheWrite1h = creation["ephemeral_1h_input_tokens"] as? Int ?? 0
            } else {
                // Older records carry only the flat total. Pricing it as a
                // 5-minute write is the conservative read: the 1-hour rate is
                // higher, and guessing high would inflate whatever wrote it.
                usage.cacheWrite5m = counts["cache_creation_input_tokens"] as? Int ?? 0
            }

            // `uuid` is the fallback identity for a record with no request id:
            // it is unique per row, so such a record counts once rather than
            // colliding with its neighbours under a shared empty key.
            let key = object["requestId"] as? String ?? object["uuid"] as? String ?? UUID().uuidString
            if let existing = pending[key], existing.usage.output >= usage.output { continue }
            pending[key] = Pending(usage: usage,
                                   model: model,
                                   day: day,
                                   skill: object["attributionSkill"] as? String,
                                   agent: object["attributionAgent"] as? String)
        }

        var days: [String: DayTally] = [:]
        for item in pending.values {
            days[String(item.day), default: DayTally()].record(
                weight: item.usage.weight(model: item.model),
                skill: item.skill,
                agent: item.agent
            )
        }
        return days
    }

    // MARK: - Cache

    private var cacheURL: URL {
        SnapshotStore.directory.appendingPathComponent("attribution-cache.json")
    }

    private func loadCacheIfNeeded() {
        guard !loadedCache else { return }
        loadedCache = true
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data),
              cache.version == Self.cacheVersion else { return }
        files = cache.files
    }

    private func saveCache() {
        let cache = Cache(version: Self.cacheVersion, files: files)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        do {
            try FileManager.default.createDirectory(
                at: SnapshotStore.directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: cacheURL, options: .atomic)
            // It names every project directory on the machine, which is the
            // user's business and nobody else's on a shared Mac.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: cacheURL.path
            )
        } catch {
            // A cache that cannot be written costs a slow scan next time and
            // nothing else, so there is nothing here worth interrupting for.
        }
    }
}
