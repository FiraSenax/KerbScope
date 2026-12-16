import Combine
import Foundation
import KerbSwitchCore
import UserNotifications

@MainActor
final class AppNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var statusMessage: String?
    @Published private(set) var isDenied = false
    @Published private(set) var isAuthorized = false

    private let defaults = UserDefaults.standard
    private let registeredKey = "registeredExpiryWarnings"
    private let testID = "notification.test"
    private lazy var center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()
    private var target: ExpiryWarning?
    private var pending: [UNNotificationRequest] = []
    private var askOnOptIn = false
    private var updating = false
    private var needsUpdate = false

    func isEnabled(_ kind: NotificationKind) -> Bool {
        defaults.bool(forKey: kind.preferenceKey)
    }

    func setEnabled(_ enabled: Bool, for kind: NotificationKind) {
        guard isEnabled(kind) != enabled else { return }
        objectWillChange.send()
        defaults.set(enabled, forKey: kind.preferenceKey)
        if enabled {
            askOnOptIn = true
        } else if kind == .expiry {
            target = nil
        } else {
            pending.removeAll { $0.identifier == kind.identifier }
            cancel([kind.identifier])
        }
        refreshAuthorization()
    }

    func post(_ kind: NotificationKind) {
        guard kind != .expiry, isEnabled(kind) else { return }
        enqueue(kind.identifier, title: kind.title, body: kind.body)
    }

    func sendTest() {
        askOnOptIn = true
        enqueue(testID, title: "KerbSwitch test notification", body: "Notifications are working on this Mac.")
    }

    private func enqueue(_ id: String, title: String, body: String) {
        guard !pending.contains(where: { $0.identifier == id }) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        pending.append(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        refreshAuthorization()
    }

    func update(_ credential: Credential?) {
        target = isEnabled(.expiry) ? ExpiryWarning(credential, now: Date()) : nil
        guard isEnabled(.expiry) || defaults.object(forKey: registeredKey) != nil else { return }
        refreshAuthorization()
    }

    func refreshAuthorization() {
        guard let center else {
            pending.removeAll()
            statusMessage = "Open KerbSwitch.app to enable notifications."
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
                let allowed: Bool
                do {
                    allowed = try await canNotify(in: center)
                } catch {
                    guard !needsUpdate else { continue }
                    pending.removeAll()
                    statusMessage = "Could not request notification permission."
                    continue
                }
                guard !needsUpdate else { continue }
                if !allowed { pending.removeAll() }
                do {
                    try await reconcile(allowed ? target : nil, in: center)
                } catch {
                    statusMessage = "Could not schedule the expiry warning."
                }
                while !needsUpdate, !pending.isEmpty {
                    let request = pending.removeFirst()
                    do {
                        try await center.add(request)
                        // The user may have disabled this alert while add() was in flight.
                        if !shouldPresent(request.identifier) { cancel([request.identifier]) }
                    } catch {
                        statusMessage = "Could not send a notification."
                    }
                }
            }
        }
    }

    private func canNotify(in center: UNUserNotificationCenter) async throws -> Bool {
        var status = await center.notificationSettings().authorizationStatus
        let optedIn = NotificationKind.allCases.contains(where: isEnabled)
        let shouldAsk = askOnOptIn && (optedIn || pending.contains { $0.identifier == testID })
        askOnOptIn = false
        if shouldAsk && status == .notDetermined {
            status = try await center.requestAuthorization(options: .alert) ? .authorized : .denied
        }
        isDenied = status == .denied
        isAuthorized = status == .authorized || status == .provisional
        if isDenied {
            statusMessage = "Allow KerbSwitch in System Settings → Notifications."
        } else if status == .notDetermined && optedIn {
            statusMessage = "Send a test to request notification permission."
        } else {
            statusMessage = nil
        }
        return isAuthorized
    }

    private func cancel(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center?.removePendingNotificationRequests(withIdentifiers: identifiers)
        center?.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    private func reconcile(_ warning: ExpiryWarning?, in center: UNUserNotificationCenter) async throws {
        let previous = defaults.dictionary(forKey: registeredKey) as? [String: Date] ?? [:]
        let now = Date()
        let plan = ExpiryWarning.plan(for: warning, registered: previous, now: now)
        cancel(plan.cancel)
        var records = plan.retained
        if previous != records { defaults.set(records.isEmpty ? nil : records, forKey: registeredKey) }
        guard let next = plan.schedule else { return }

        let content = UNMutableNotificationContent()
        content.title = NotificationKind.expiry.title
        content.body = NotificationKind.expiry.body
        let delay = next.delay(at: now)
        let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false) : nil
        try await center.add(UNNotificationRequest(identifier: next.identifier, content: content, trigger: trigger))
        records[next.identifier] = next.expires
        defaults.set(records, forKey: registeredKey)
    }

    private func shouldPresent(_ id: String) -> Bool {
        if id == testID { return true }
        if let target, target.identifier == id {
            return isEnabled(.expiry) && target.expires > Date()
        }
        return NotificationKind.allCases.contains { $0 != .expiry && $0.identifier == id && isEnabled($0) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let id = notification.request.identifier
        return await MainActor.run {
            shouldPresent(id) ? [.banner, .list] : []
        }
    }
}
