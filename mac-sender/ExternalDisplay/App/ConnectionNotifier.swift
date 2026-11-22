// =============================================================================
// ConnectionNotifier.swift — "‘Office PC’ connected" as a macOS notification
// =============================================================================
// DEVICES.md D6: a connection you did not start gets noticed. Only when the
// app runs as an app bundle: a bare executable (run from Xcode) has no bundle
// identifier, and the notification center refuses such a process. The line in
// the window shows the same text in both cases.
// =============================================================================

import Foundation
import UserNotifications

final class ConnectionNotifier {
    private let available = Bundle.main.bundleIdentifier != nil

    /// Main thread. Asks for permission the first time; silent if refused.
    func post(_ text: String) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "External Display"
            content.body = text
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
