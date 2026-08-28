import AppKit
import Foundation
import Network

/// Owns the fetch cadence: one steady interval while somebody could be
/// looking, dormancy when nobody can see the menu bar, backoff when the
/// endpoint pushes back, and an immediate refresh on wake or when the network
/// comes back.
@MainActor
final class Poller {

    /// One flat cadence, whatever the numbers say.
    ///
    /// `/api/oauth/usage` is a *per-account* budget shared with every Claude
    /// Code session on the machine, so a monitor that polls *faster* as the
    /// account fills up is tightening at the exact moment the sessions doing
    /// the work have the least headroom to spare. That is where the 429s
    /// landed: weeks of quiet below the warn threshold, rate limited within
    /// the hour above it.
    ///
    /// The granularity the tighter rungs bought was never worth that. The
    /// countdown ticks locally off the stored reset epoch, and the percentages
    /// move slowly enough that three minutes costs nothing at any level —
    /// including the level where it used to poll twice as hard.
    private static let activeInterval: TimeInterval = 180

    /// While nothing is watching. Deliberately not "never": a resume signal
    /// that never arrives must not leave the app frozen on hour-old numbers,
    /// so dormancy is *rarely*, and it self-heals. 2 requests an hour, not 40.
    private static let dormantInterval: TimeInterval = 1800

    /// Rungs after a 429, taken in order. Step 0 is the base above, so a
    /// recovered poller drops straight back to the normal cadence.
    private static let backoff: [TimeInterval] = [600, 1800]

    /// Nothing waits longer than this, however large a `Retry-After` is.
    private static let maxBackoff: TimeInterval = 3600

    private let client = UsageClient()
    private let pathMonitor = NWPathMonitor()
    private var timer: Timer?
    private var backoffStep = 0
    private var inFlight = false

    /// Nobody can see the menu bar: screen asleep, session switched out, or
    /// the display locked.
    ///
    /// A flag, not a count of the signals asserting it. Those signals do not
    /// reliably pair up — closing a lid fires the screen sleep *and* the system
    /// sleep, and the matching wakes need not both arrive — and an unbalanced
    /// counter fails in the one direction that matters, leaving the app dormant
    /// forever. A flag fails towards an extra poll instead.
    private var isDormant = false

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

    /// The cadence before any backoff: one interval while somebody could be
    /// looking, a much longer one while nobody can.
    private var baseInterval: TimeInterval {
        isDormant ? Self.dormantInterval : Self.activeInterval
    }

    var currentInterval: TimeInterval {
        guard backoffStep > 0 else { return baseInterval }
        return Self.backoff[min(backoffStep - 1, Self.backoff.count - 1)]
    }

    /// Inside a 429's cool-off, where the only correct number of requests to
    /// send is zero.
    var isCoolingOff: Bool {
        guard let retryNotBefore else { return false }
        return Date() < retryNotBefore
    }

    init() {
        state.snapshot = SnapshotStore.load()
        state.paused = Prefs.paused
        state.pollInterval = baseInterval
    }

    func start() {
        observeAttention()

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

    // MARK: - Attention

    /// Everything that changes whether a human can see the menu bar. Polling on
    /// a locked, sleeping or switched-out Mac buys nobody anything and spends
    /// budget the Claude Code sessions need.
    private func observeAttention() {
        let workspace = NSWorkspace.shared.notificationCenter
        let signals: [(Notification.Name, Selector)] = [
            (NSWorkspace.willSleepNotification, #selector(attentionLost)),
            (NSWorkspace.screensDidSleepNotification, #selector(attentionLost)),
            (NSWorkspace.sessionDidResignActiveNotification, #selector(attentionLost)),
            (NSWorkspace.didWakeNotification, #selector(attentionRegained)),
            (NSWorkspace.screensDidWakeNotification, #selector(attentionRegained)),
            (NSWorkspace.sessionDidBecomeActiveNotification, #selector(attentionRegained)),
        ]
        for (name, selector) in signals {
            workspace.addObserver(self, selector: selector, name: name, object: nil)
        }

        // Locking the screen is neither a screen sleep nor a session switch,
        // and it is the common case — a locked Mac with the display still lit
        // is showing the menu bar to nobody. Only the distributed centre
        // carries it.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(attentionLost),
                                name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(attentionRegained),
                                name: .init("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func attentionLost() {
        guard !isDormant else { return }
        isDormant = true
        // Whatever is on the timer was timed for a cadence nobody needs any
        // more. Re-arm at the dormant one — which also means a resume signal
        // that never arrives still self-heals within half an hour.
        if !state.paused { schedule(after: currentInterval) }
    }

    @objc private func attentionRegained() {
        guard isDormant else { return }
        isDormant = false
        // Without this, the first thing you see after opening the lid is an
        // hour-stale number. Deliberately `refresh` and not `refreshNow`:
        // coming back to the machine is not a reason to discard a backoff the
        // endpoint asked for, and it must not override a deliberate pause.
        refresh()
    }

    // MARK: - Refresh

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

    private func schedule(after interval: TimeInterval) {
        timer?.invalidate()
        // The UI's staleness threshold tracks the cadence, so it has to be told
        // when the cadence moves. Assigned only on a change — every write here
        // publishes a new state to the menu bar.
        if state.pollInterval != baseInterval { state.pollInterval = baseInterval }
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
            backoffStep = min(backoffStep + 1, Self.backoff.count)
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
