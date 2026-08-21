import AppKit
import Foundation
import Network

/// Owns the fetch cadence: a 90s timer, backoff when the endpoint pushes back,
/// and an immediate refresh on wake or when the network comes back.
@MainActor
final class Poller {

    /// 90s normally; 10min then 30min after a 429. Recovers to 90s on the first
    /// success. This is the guard that stops a minute-cadence monitor from
    /// degrading `/usage` — the endpoint's rate limit is shared with it.
    private static let intervals: [TimeInterval] = [90, 600, 1800]

    /// Nothing waits longer than this, however large a `Retry-After` is.
    private static let maxBackoff: TimeInterval = 3600

    private let client = UsageClient()
    private let pathMonitor = NWPathMonitor()
    private var timer: Timer?
    private var backoffStep = 0
    private var inFlight = false

    /// Earliest moment the endpoint may be contacted again, set from a 429.
    /// Every path respects it, the manual refresh included.
    ///
    /// Honouring a small `Retry-After` with no floor is what turned a single
    /// 429 into a ten-second retry loop: 137 rejected polls in half an hour,
    /// which is what kept the limit pinned rather than letting it expire.
    private var retryNotBefore: Date?

    private(set) var state = AppState() {
        didSet { onChange?(state) }
    }

    var onChange: ((AppState) -> Void)?

    var currentInterval: TimeInterval { Self.intervals[min(backoffStep, Self.intervals.count - 1)] }

    /// Inside a 429's cool-off, where the only correct number of requests to
    /// send is zero.
    var isCoolingOff: Bool {
        guard let retryNotBefore else { return false }
        return Date() < retryNotBefore
    }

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
    /// control is an explicit one-shot ask. It does not resume polling.
    ///
    /// The one thing it cannot override is a 429's cool-off — the endpoint has
    /// named a time, and clicking a button does not change it. That refusal is
    /// only acceptable because the footer shows the countdown: a *silent* one
    /// is what made the control look broken.
    func refreshNow() {
        // Clearing the backoff mid-cool-off would discard the escalation those
        // 429s earned. `refresh` makes the call a no-op anyway, and the footer
        // is already showing the countdown, so the click is not silent.
        if !isCoolingOff { backoffStep = 0 }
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
        // A little spread, so a wake — or several machines coming back at once
        // — does not line every poll up on the same second.
        let jittered = max(1, interval) * Double.random(in: 1.0...1.1)
        let t = Timer(timeInterval: jittered, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = min(jittered * 0.1, 30)   // let the kernel coalesce wakeups
        // .common keeps polling alive while the menu is open tracking events.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The next poll is scheduled only after this one resolves, so a 429's
    /// backoff — and the server's own `Retry-After` — govern the very next
    /// request, not the one after it.
    private func refresh(force: Bool = false) {
        guard !inFlight, force || !state.paused else { return }

        // The cool-off binds every caller — timer, wake, network-restored, and
        // the refresh button alike. Re-arm on the way out: a click during the
        // window must not leave the app sitting there with no timer.
        if let retryNotBefore, isCoolingOff {
            if !state.paused { schedule(after: retryNotBefore.timeIntervalSinceNow) }
            return
        }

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
                retryNotBefore = nil
                state.retryAfter = nil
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
        // Only a 429 holds us off. Anything else clears the gate, so a network
        // blip during a cool-off cannot leave the app blocked on a window the
        // endpoint is no longer asking for.
        retryNotBefore = nil
        state.retryAfter = nil

        switch error {
        case UsageError.rateLimited(let retryAfter):
            backoffStep = min(backoffStep + 1, Self.intervals.count - 1)
            state.status = .rateLimited
            // The server's number can only push the next attempt *later*: the
            // ladder is the floor, an hour the ceiling. A `Retry-After` of "1"
            // is a suggestion we are not obliged to take — and taking it is
            // exactly what produced the retry loop.
            let interval = min(max(retryAfter ?? 0, currentInterval), Self.maxBackoff)
            let until = Date().addingTimeInterval(interval)
            retryNotBefore = until
            state.retryAfter = until
            return interval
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
