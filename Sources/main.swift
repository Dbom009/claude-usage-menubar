import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = MenuBarController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }
}

// A LaunchAgent plus a manual launch would otherwise put two items in the bar.
let bundleID = Bundle.main.bundleIdentifier ?? LoginItem.label
let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
if !others.isEmpty {
    NSLog("ClaudeUsage: already running, exiting.")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // no Dock icon, no menu bar menu

// Top-level code isn't statically main-actor isolated in Swift 5 mode, but it
// does run on the main thread — which is exactly what `assumeIsolated` asserts.
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
