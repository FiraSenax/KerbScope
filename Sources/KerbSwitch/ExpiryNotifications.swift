import Foundation
import KerbSwitchCore
import UserNotifications

@MainActor
final class ExpiryNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let defaults = UserDefaults.standard
    private let enabledKey = "expiryNotifications"
    private let registeredKey = "registeredExpiryWarnings"
    private lazy var center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()
    private var target: ExpiryWarning?
    private var askOnOptIn = false
    private var updating = false
    private var needsUpdate = false

    var isEnabled: Bool { defaults.bool(forKey: enabledKey) }
    private(set) var statusMessage: String?

    func toggle() {
        defaults.set(!isEnabled, forKey: enabledKey)
        askOnOptIn = isEnabled
        if !isEnabled { update(nil) }
    }

    func update(_ credential: Credential?) {
        target = isEnabled ? ExpiryWarning(credential, now: Date()) : nil
        if !isEnabled {
            statusMessage = nil
            guard updating || defaults.object(forKey: registeredKey) != nil else { return }
        }
        guard let center else {
            statusMessage = isEnabled ? "Open KerbSwitch.app to enable notifications." : nil
            return
        }
        // Serialize submissions. A refresh during a permission prompt or add() wins next.
        needsUpdate = true
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            while needsUpdate {
                needsUpdate = false
                do {
                    let allowed = try await canNotify(in: center)
                    guard !needsUpdate else { continue }
                    statusMessage = isEnabled && !allowed
                        ? "Allow KerbSwitch in System Settings → Notifications." : nil
                    try await reconcile(allowed ? target : nil, in: center)
                } catch {
                    statusMessage = "Could not schedule expiry notifications."
                }
            }
        }
    }

    private func canNotify(in center: UNUserNotificationCenter) async throws -> Bool {
        guard isEnabled else { return false }
        let status = await center.notificationSettings().authorizationStatus
        let shouldAsk = askOnOptIn && status == .notDetermined
        askOnOptIn = false
        if shouldAsk { return try await center.requestAuthorization(options: .alert) }
        return status == .authorized || status == .provisional
    }

    private func reconcile(_ warning: ExpiryWarning?, in center: UNUserNotificationCenter) async throws {
        let previous = defaults.dictionary(forKey: registeredKey) as? [String: Date] ?? [:]
        let now = Date()
        let plan = ExpiryWarning.plan(for: warning, registered: previous, now: now)
        if !plan.cancel.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: plan.cancel)
            center.removeDeliveredNotifications(withIdentifiers: plan.cancel)
        }
        var records = plan.retained
        if previous != records { defaults.set(records.isEmpty ? nil : records, forKey: registeredKey) }
        guard let next = plan.schedule else { return }

        let content = UNMutableNotificationContent()
        content.title = "Kerberos ticket expiring soon"
        content.body = "Your default ticket expires in 10 minutes or less."
        let delay = next.delay(at: now)
        let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false) : nil
        try await center.add(UNNotificationRequest(identifier: next.identifier, content: content, trigger: trigger))
        records[next.identifier] = next.expires
        defaults.set(records, forKey: registeredKey)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let id = notification.request.identifier
        return await MainActor.run {
            guard isEnabled, let target, target.identifier == id, target.expires > Date() else { return [] }
            return [.banner, .list]
        }
    }
}
