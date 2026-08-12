import Foundation

/// Start-at-login via a plain LaunchAgent plist.
///
/// Deliberately not `SMAppService`: this app is locally built and unsigned, and
/// a plist you can read and delete by hand is the predictable option. Changes
/// take effect at the next login — we never `launchctl load` a running app,
/// which would leave two copies in the menu bar.
enum LoginItem {

    static let label = "co.steinand.claudeusage"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// Returns the new state.
    @discardableResult
    static func toggle() -> Bool {
        isEnabled ? disable() : enable()
    }

    @discardableResult
    static func enable() -> Bool {
        guard let executable = Bundle.main.executablePath else { return false }

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]

        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try PropertyListSerialization.data(
                fromPropertyList: plist, format: .xml, options: 0
            )
            try data.write(to: plistURL, options: .atomic)
            return true
        } catch {
            NSLog("ClaudeUsage: could not write login item: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    static func disable() -> Bool {
        try? FileManager.default.removeItem(at: plistURL)
        return false
    }
}
