import AppKit
import Foundation
import UserNotifications

/// The good-news notification: a week that just reset, sent once. Permission
/// is asked from settings or the first alert toggle, never as a launch prompt.
enum Notifications {
    static func requestAuthorizationIfNeeded() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    /// "Claude's week reset. You're back to 0% used."
    static func postWeekReset(provider: ProviderID, next: Date?) {
        let nextText = next.map { " Next renewal \($0.formatted(.dateTime.weekday(.wide).hour().minute()))." } ?? ""
        post(id: "night-conductor.reset.\(provider.rawValue)",
             title: "\(provider.displayName)\u{2019}s week renewed",
             body: "Your weekly allowance is fresh again.\(nextText)")
    }

    /// Called only after checking authorization. Refreshing never prompts.
    /// Returning means the notification center accepted the request.
    static func postResetLapse(provider: ProviderID, body: String) async throws {
        guard Bundle.main.bundleURL.pathExtension == "app" else { throw CancellationError() }
        let content = UNMutableNotificationContent()
        content.title = "\(provider.displayName) free reset reminder"
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "night-conductor.lapse.\(provider.rawValue)",
                                            content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }

    private static func post(id: String, title: String, body: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        // Ask in context, the first time a note is actually due, never as a
        // launch prompt (same rule as the budget alerts).
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { center.add(request) }
                }
            case .denied:
                return
            default:
                center.add(request)
            }
        }
    }
}

/// Notification permission for budget alerts, asked from the setup checklist
/// (at a calm moment, with the reason shown) rather than mid-alarm.
enum NotificationPermission {
    static func isAllowed() async -> Bool {
        // Outside an app bundle (tests, offscreen renders) macOS throws on
        // UNUserNotificationCenter.current(); there's nothing to ask there.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return true }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    /// Ask if macOS hasn't asked yet; if the user said no before, macOS won't
    /// ask again, so open the Notifications settings instead.
    static func requestOrOpenSettings() async {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        default:
            await MainActor.run {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
