import Combine
import Foundation
import KerbScopeCore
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
    private var platformTask: Task<Void, Never>?
    private var platformAlerts = PlatformAlerts()
    private var platformAlertActive = false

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
        if kind == .platformSignIn {
            platformAlerts = PlatformAlerts()
            platformAlertActive = false
            monitorPlatformSSO()
        }
        refreshAuthorization()
    }

    // Opt-in only. Keep the two decision signals, never retain a status report or identity.
    func monitorPlatformSSO(suspended: Bool = false) {
        platformTask?.cancel()
        platformTask = nil
        guard !suspended, isEnabled(.platformSignIn) else { return }
        platformTask = Task { [weak self] in
            while !Task.isCancelled, self?.isEnabled(.platformSignIn) == true {
                let (health, required) = await Task.detached(priority: .utility) {
                    let status = PlatformSSOStatus.read()
                    return (status.health, status.requiresUserSignIn)
                }.value
                guard !Task.isCancelled, self?.isEnabled(.platformSignIn) == true else { return }
                self?.receivePlatformState(health, required: required)
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    private func receivePlatformState(_ health: PlatformSSOStatus.Health, required: Bool) {
        if let kind = platformAlerts.observe(health: health, requiresSignIn: required) {
            platformAlertActive = true
            post(kind)
        } else if health == .current, platformAlertActive {
            platformAlertActive = false
            let id = NotificationKind.platformSignIn.identifier
            pending.removeAll { $0.identifier == id }
            cancel([id])
        }
    }

    func post(_ kind: NotificationKind) {
        guard kind != .expiry, isEnabled(kind) else { return }
        enqueue(kind.identifier, title: kind.title, body: kind.body)
    }

    func sendTest() {
        askOnOptIn = true
        enqueue(testID, title: "KerbScope test notification", body: "Notifications are working on this Mac.")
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

    private func discardUndelivered() {
        if pending.contains(where: { $0.identifier == NotificationKind.platformSignIn.identifier }) {
            platformAlerts = PlatformAlerts()
            platformAlertActive = false
        }
        pending.removeAll()
    }

    func refreshAuthorization() {
        guard let center else {
            discardUndelivered()
            statusMessage = "Open KerbScope.app to enable notifications."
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
                    discardUndelivered()
                    statusMessage = "Could not request notification permission."
                    continue
                }
                guard !needsUpdate else { continue }
                if !allowed { discardUndelivered() }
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
                        if request.identifier == NotificationKind.platformSignIn.identifier {
                            platformAlerts = PlatformAlerts()
                            platformAlertActive = false
                        }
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
            statusMessage = "Allow KerbScope in System Settings → Notifications."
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
        if id == NotificationKind.platformSignIn.identifier { return platformAlertActive && isEnabled(.platformSignIn) }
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
