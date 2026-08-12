import Foundation
import UserNotifications

/// Local notification when a meter first crosses the warning threshold.
///
/// "First" is per reset period, not per poll: a bucket that sits at 84% for
/// three hours would otherwise fire every sixty seconds. The reset date of the
/// window it fired for is what gets recorded, so the next period notifies again.
@MainActor
enum Notifier {

    private static var asked = false

    /// Called when the user turns the switch on, so the permission prompt is
    /// tied to an action they just took rather than to launch.
    static func requestAuthorizationIfNeeded() {
        guard !asked, Bundle.main.bundleIdentifier != nil else { return }
        asked = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                NSLog("ClaudeUsage: notification authorization failed: \(error.localizedDescription)")
            }
        }
    }

    static func check(_ snapshot: UsageSnapshot?) {
        guard Prefs.notifyAtThreshold, let snapshot, Bundle.main.bundleIdentifier != nil else { return }
        requestAuthorizationIfNeeded()

        let threshold = Prefs.warnAt
        for bucket in snapshot.buckets where bucket.usedPercent >= Double(threshold) {
            // Same window, already told them.
            if let last = Prefs.notifiedReset(for: bucket.id),
               let reset = bucket.resetsAt, last == reset { continue }
            if bucket.resetsAt == nil, Prefs.notifiedReset(for: bucket.id) != nil { continue }

            post(bucket: bucket, threshold: threshold)
            Prefs.recordNotified(bucket.id, reset: bucket.resetsAt)
        }
    }

    private static func post(bucket: Bucket, threshold: Int) {
        let content = UNMutableNotificationContent()
        content.title = "\(bucket.label) at \(Int(bucket.usedPercent.rounded()))%"
        content.body = bucket.resetText() ?? "Past the \(threshold)% mark."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "threshold-\(bucket.id)-\(bucket.resetsAt?.timeIntervalSince1970 ?? 0)",
            content: content,
            trigger: nil                     // deliver now
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("ClaudeUsage: could not post notification: \(error.localizedDescription)")
            }
        }
    }
}
