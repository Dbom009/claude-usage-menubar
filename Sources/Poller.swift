import AppKit
import Foundation
import Network

/// Owns the fetch cadence: a 60s timer, backoff when the endpoint pushes back,
/// and an immediate refresh on wake or when the network comes back.
@MainActor
final class Poller {

    /// 60s normally; 5min then 15min after a 429. Recovers to 60s on the first
    /// success. This is the guard that stops a minute-cadence monitor from
    /// degrading `/usage` — the endpoint's rate limit is shared with it.
    private static let intervals: [TimeInterval] = [60, 300, 900]

    private let client = UsageClient()
    private let pathMonitor = NWPathMonitor()
    private var timer: Timer?
    private var backoffStep = 0
    private var inFlight = false

    private(set) var state = AppState() {
        didSet { onChange?(state) }
    }

    var onChange: ((AppState) -> Void)?

    var currentInterval: TimeInterval { Self.intervals[min(backoffStep, Self.intervals.count - 1)] }

    init() {
        state.snapshot = SnapshotStore.load()
        state.paused = Prefs.paused
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        // The wake refresh races Wi-Fi re-association and usually loses; this
        // is the rematch. Only a fetch that already failed for lack of network
        // gets retried, so the initial callback at launch and routine
        // interface churn stay quiet.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, path.status == .satisfied, self.state.status == .offline else { return }
                self.refresh()
            }
        }
        pathMonitor.start(queue: .main)

        refresh()
    }

    /// Manual refresh: fetch now and clear any backoff. If a fetch is already
    /// in flight it *is* the refresh, and its completion reschedules.
    ///
    /// Works while paused. Pausing stops the *cadence*; a click on the refresh
    /// control is an explicit one-shot ask, and refusing it silently would look
    /// like a broken button. It does not resume polling.
    func refreshNow() {
        backoffStep = 0
        refresh(force: true)
    }

    /// Opening the popover asks for this. Deliberately *not* `refreshNow`: it
    /// leaves an earned backoff in place, so opening the popover repeatedly
    /// after a 429 cannot hammer the endpoint.
    func refreshIfStale(olderThan seconds: TimeInterval) {
        guard let snapshot = state.snapshot else { return refresh() }
        guard snapshot.age > seconds else { return }
        refresh()
    }

    /// Pause monitoring: stop polling, keep the app running. The last snapshot
    /// stays on screen — the UI dims it, since nothing is refreshing it.
    func setPaused(_ paused: Bool) {
        state.paused = paused
        if paused {
            timer?.invalidate()
            timer = nil
        } else {
            refreshNow()
        }
    }

    @objc private func didWake() {
        // Without this, the first thing you see after opening the lid is an
        // hour-stale number.
        refreshNow()
    }

    private func schedule(after interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = min(interval * 0.1, 30)   // let the kernel coalesce wakeups
        // .common keeps polling alive while the menu is open tracking events.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The next poll is scheduled only after this one resolves, so a 429's
    /// backoff — and the server's own `Retry-After` — govern the very next
    /// request, not the one after it.
    private func refresh(force: Bool = false) {
        guard !inFlight, force || !state.paused else { return }
        inFlight = true
        state.refreshing = true

        Task { @MainActor in
            defer {
                inFlight = false
                state.refreshing = false
            }
            var override: TimeInterval?
            do {
                let snapshot = try await client.fetch()
                SnapshotStore.save(snapshot)
                state.snapshot = snapshot
                state.status = .ok
                backoffStep = 0
            } catch {
                override = apply(error)
            }
            // A forced refresh while paused must not restart the cadence — it
            // was a one-shot, and scheduling here would quietly un-pause.
            if !state.paused { schedule(after: override ?? currentInterval) }
        }
    }

    /// Every failure keeps the last-known snapshot — the app never shows an
    /// empty bar, it shows real numbers plus their age. Returns an interval
    /// that overrides the ladder for the next poll, when the server named one.
    private func apply(_ error: Error) -> TimeInterval? {
        switch error {
        case UsageError.rateLimited(let retryAfter):
            backoffStep = min(backoffStep + 1, Self.intervals.count - 1)
            state.status = .rateLimited
            // The server's number outranks the ladder — clamped so a bogus
            // header can neither hammer the endpoint nor park the app.
            return retryAfter.map { min(max($0, 10), 3600) }
        case UsageError.auth:
            state.status = .authStale
        case UsageError.offline:
            state.status = .offline
        case let credentialError as CredentialError:
            state.status = .failed(credentialError.localizedDescription)
        default:
            state.status = .failed(error.localizedDescription)
        }
        return nil
    }
}
