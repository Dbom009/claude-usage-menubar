import AppKit

/// The status item, its title, the popover it opens, and the gear menu.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let poller = Poller()

    private let popover = NSPopover()
    private let content = PopoverContentView()

    /// Reads Claude Code's transcripts. Nothing to do with the poller — this
    /// side of the popover costs no API budget, so it has no cadence, no
    /// backoff and no pause.
    private let scanner = TranscriptScanner()
    private var breakdownExpanded = false
    private var breakdown: LocalUsageBreakdown?
    private var scanning = false

    private var titleTimer: Timer?
    private var popoverTimer: Timer?
    private var clickOutMonitor: Any?
    private var renderedTitle: String = ""

    private var state = AppState()

    func start() {
        configureStatusItem()
        configurePopover()

        poller.onChange = { [weak self] newState in
            guard let self else { return }
            self.state = newState
            self.updateTitle(force: true)
            if self.popover.isShown {
                self.content.render(newState)
                // A poll that adds or drops a bucket changes the popover's
                // height while it is open — re-size, or the last meter is
                // clipped until the next time it is opened.
                self.sizePopover()
            }
            Notifier.check(newState.snapshot)
        }

        state = poller.state
        updateTitle(force: true)
        poller.start()

        // The countdown ticks locally off the stored reset epoch, so it stays
        // accurate with zero network traffic between polls.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateTitle(force: false) }
        }
        // The countdown has minute granularity; half a second of jitter is
        // invisible and lets the kernel coalesce the wakeups.
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        titleTimer = t
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked)
        // Right-click goes straight to the gear menu, which is what a menu bar
        // utility is expected to do; the popover is the left-click.
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("Claude Usage")
    }

    private func configurePopover() {
        content.onRefresh = { [weak self] in self?.refresh() }
        content.onOpenClaude = { [weak self] in self?.openClaude() }
        content.onSettings = { [weak self] gear in self?.showSettingsMenu(from: gear) }
        content.onToggleBreakdown = { [weak self] in self?.toggleBreakdown() }
        content.onSelectWindow = { [weak self] window in self?.selectWindow(window) }

        // The handoff's translucent dark material. Pinning the appearance is
        // what lets everything inside use the literal white-alpha tokens: the
        // popover is dark on a light desktop too, exactly as designed.
        // Sized up front as well as laid out in `layout()`: the view controller
        // hands this frame to the popover as its initial content size, and a
        // zero-size one makes the first `show` a resize rather than a draw.
        let background = PopoverBackgroundView(
            frame: NSRect(x: 0, y: 0, width: Theme.Metric.popoverWidth, height: content.fittingHeight)
        )
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)

        background.addSubview(content)

        let controller = NSViewController()
        controller.view = background

        popover.contentViewController = controller
        popover.behavior = .transient          // click-out and Esc dismiss it
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
    }

    // MARK: - Menu bar title

    /// `● 34% · W 61% · F 78% · 3h 29m` — see `StatusTitle`.
    private func updateTitle(force: Bool) {
        let title = StatusTitle.make(state)
        guard force || title.string != renderedTitle else { return }
        renderedTitle = title.string
        statusItem.button?.attributedTitle = title
    }

    // MARK: - Popover

    @objc private func statusItemClicked() {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showSettingsMenu(from: statusItem.button)
            return
        }
        popover.isShown ? closePopover() : showPopover()
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }

        content.render(state)
        renderBreakdown()
        sizePopover()

        // Without this the popover cannot become key, and Esc does nothing.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        button.highlight(true)

        // "Poll on an interval plus on popover open" — but without clearing the
        // backoff a 429 earned, and never while paused.
        poller.refreshIfStale(olderThan: 60)
        scanBreakdown()

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.content.tick(self.state)
            }
        }
        // The freshness label ticks in whole seconds — keep jitter under one.
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        popoverTimer = t

        // `.transient` alone is not enough for a status-item popover in an
        // accessory app: under macOS 14's cooperative activation the app may
        // never actually become active, so the popover never notices outside
        // clicks. A global monitor only sees other apps' events — clicks inside
        // the popover or on our own menus never reach it.
        clickOutMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }
    }

    /// The body's height depends on how many buckets came back, so the popover
    /// is measured before every show. Setting `contentSize` resizes the
    /// background, which reframes the body from its `layout()`.
    private func sizePopover() {
        popover.contentSize = NSSize(width: Theme.Metric.popoverWidth,
                                     height: content.fittingHeight)
        popover.contentViewController?.view.layoutSubtreeIfNeeded()
    }

    private func closePopover() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        popoverTimer?.invalidate()
        popoverTimer = nil
        if let monitor = clickOutMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutMonitor = nil
        }
        statusItem.button?.highlight(false)
    }

    // MARK: - Settings menu

    private func showSettingsMenu(from anchor: NSView?) {
        guard let anchor else { return }
        let menu = buildSettingsMenu()

        // The design anchors the menu 4pt below the popover's bottom-left, 2pt
        // in from its left edge. The gear itself sits 6pt in from both, so from
        // the gear that is 10pt down and 4pt back.
        //
        // `popUp` places the menu's top-left at this point, in the anchor's own
        // coordinate system — and the two anchors disagree about which way is
        // down. The gear is a flipped view (bottom edge at `height`); the status
        // item's button is not (bottom edge at 0).
        let drop: CGFloat = popover.isShown ? 10 : 4
        let point = NSPoint(
            x: popover.isShown ? -4 : 0,
            y: anchor.isFlipped ? anchor.bounds.height + drop : -drop
        )

        guard popover.isShown else {
            menu.popUp(positioning: nil, at: point, in: anchor)
            return
        }

        // Menu tracking runs its own event loop, and a transient popover reads
        // the first click in it as a click-out — closing underneath the menu it
        // just opened. Holding the popover open for the duration is the fix;
        // `popUp` blocks until the menu is dismissed, so `defer` restores it as
        // soon as tracking ends.
        popover.behavior = .applicationDefined
        defer { popover.behavior = .transient }
        menu.popUp(positioning: nil, at: point, in: anchor)
    }

    private func buildSettingsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let buckets = state.snapshot?.buckets ?? []
        if !buckets.isEmpty {
            menu.addItem(sectionHeader("Pin in menu bar"))
            for bucket in buckets {
                let item = NSMenuItem(title: bucket.label,
                                      action: #selector(togglePin(_:)), keyEquivalent: "")
                item.target = self
                item.state = Prefs.isPinned(bucket) ? .on : .off
                item.representedObject = bucket.id
                menu.addItem(item)
            }
        }

        menu.addItem(toggle("Show reset countdown", on: Prefs.showCountdown,
                            action: #selector(toggleCountdown)))

        menu.addItem(.separator())

        menu.addItem(toggle("Notify at \(Prefs.warnAt)%", on: Prefs.notifyAtThreshold,
                            action: #selector(toggleNotify)))
        menu.addItem(toggle("Launch at login", on: LoginItem.isEnabled,
                            action: #selector(toggleLogin)))
        menu.addItem(toggle("Pause monitoring", on: Prefs.paused,
                            action: #selector(togglePaused)))

        menu.addItem(.separator())

        // Designed but not specified: the window it opens does not exist yet
        // (handoff open question 3), so the row is present and inert rather
        // than present and lying.
        let preferences = NSMenuItem(title: "Preferences…", action: nil, keyEquivalent: "")
        preferences.isEnabled = false
        preferences.toolTip = "Not built yet."
        menu.addItem(preferences)

        let quit = NSMenuItem(title: "Quit Claude Usage", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    private func sectionHeader(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return item
    }

    private func toggle(_ title: String, on: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    // MARK: - Actions

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let bucket = state.snapshot?.buckets.first(where: { $0.id == id }) else { return }
        let pinned = Prefs.togglePin(bucket, in: state.snapshot?.buckets ?? [])
        sender.state = pinned ? .on : .off
        updateTitle(force: true)
    }

    @objc private func toggleCountdown(_ sender: NSMenuItem) {
        Prefs.showCountdown.toggle()
        sender.state = Prefs.showCountdown ? .on : .off
        updateTitle(force: true)
    }

    @objc private func toggleNotify(_ sender: NSMenuItem) {
        Prefs.notifyAtThreshold.toggle()
        sender.state = Prefs.notifyAtThreshold ? .on : .off
        if Prefs.notifyAtThreshold {
            Notifier.requestAuthorizationIfNeeded()
            Notifier.check(state.snapshot)
        }
    }

    @objc private func toggleLogin(_ sender: NSMenuItem) {
        sender.state = LoginItem.toggle() ? .on : .off
    }

    @objc private func togglePaused(_ sender: NSMenuItem) {
        Prefs.paused.toggle()
        sender.state = Prefs.paused ? .on : .off
        poller.setPaused(Prefs.paused)
    }

    // MARK: - Local attribution

    private func renderBreakdown() {
        content.renderBreakdown(expanded: breakdownExpanded,
                                window: Prefs.breakdownWindow,
                                data: breakdown,
                                scanning: scanning)
    }

    private func toggleBreakdown() {
        breakdownExpanded.toggle()
        renderBreakdown()
        sizePopover()
        scanBreakdown()
    }

    private func selectWindow(_ window: UsageWindow) {
        guard window != Prefs.breakdownWindow else { return }
        Prefs.breakdownWindow = window
        // Day and Week are summed from the same per-day tallies, so this is a
        // re-aggregate rather than a re-read. The rows already on screen stay
        // up for the instant it takes, which beats blanking them.
        renderBreakdown()
        scanBreakdown()
    }

    /// Start a scan and fold the result in when it lands.
    ///
    /// Only ever while the section is open. A cold pass reads every transcript
    /// touched in the last week, and somebody who never opens the section
    /// should never pay for it — least of all on a launch, where it would
    /// compete with the first fetch.
    private func scanBreakdown() {
        guard breakdownExpanded, !scanning else { return }
        scanning = true
        renderBreakdown()

        Task { [weak self] in
            guard let self else { return }
            let requested = Prefs.breakdownWindow
            let result = await self.scanner.breakdown(window: requested, maxAge: 120)
            self.scanning = false
            // The toggle may have moved while the scan was out. A result for
            // the span nobody is looking at any more is dropped, and the scan
            // it has been replaced by starts here.
            guard requested == Prefs.breakdownWindow else { return self.scanBreakdown() }
            self.breakdown = result
            self.renderBreakdown()
            if self.popover.isShown { self.sizePopover() }
        }
    }

    private func refresh() {
        guard !state.refreshing else { return }   // repeat clicks ignored in flight
        poller.refreshNow()
    }

    /// The desktop app if it is installed, the web app otherwise.
    private func openClaude() {
        closePopover()
        let workspace = NSWorkspace.shared
        for bundleID in ["com.anthropic.claudefordesktop", "com.anthropic.claude"] {
            if let url = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        workspace.open(URL(string: "https://claude.ai")!)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
