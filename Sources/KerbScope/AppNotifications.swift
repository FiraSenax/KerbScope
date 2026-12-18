import Combine
import Foundation
import KerbScopeCore
import UserNotifications

@MainActor
final class AppNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var statusMessage: String?
    @Published private(set) var isDenied = false
    @Published private(set) var isAuthorized = false
    @Published private(set) var permitted = ManagedPolicy.current.notificationsEnabled != false
    @Published private(set) var warningMinutes = ManagedPolicy.current.expiryWarningMinutes ?? ExpiryWarning.defaultMinutes
    @Published private(set) var quietHours = ManagedPolicy.current.quietHours
    @Published private(set) var platformThreshold = ManagedPolicy.current.platformFailureThreshold
    var warningInterval: String { ExpiryWarning.intervalLabel(warningMinutes) }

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
    private var waitingForObservation = false
    private var pending: [UNNotificationRequest] = []
    private var askOnOptIn = false
    private var updating = false
    private var needsUpdate = false
    private var platformTask: Task<Void, Never>?
    private var platformAlerts = PlatformAlerts()
    private var suspended = false
    private var loadedPolicy = false

    func refreshManagement(_ policy: ManagedPolicy) {
        let enabled = policy.notificationsEnabled != false
        let minutes = policy.expiryWarningMinutes ?? ExpiryWarning.defaultMinutes
        let platformChanged = platformThreshold != policy.platformFailureThreshold
        let hoursChanged = quietHours != policy.quietHours
        guard !loadedPolicy || permitted != enabled || warningMinutes != minutes || platformChanged || hoursChanged
        else { return }
        loadedPolicy = true
        let changed = permitted != enabled
        permitted = enabled
        warningMinutes = minutes
        platformThreshold = policy.platformFailureThreshold
        quietHours = policy.quietHours
        // Never reschedule against the previous cache. Wait for a fresh observation.
        clearExpiry(keepDelivered: isEnabled(.expiry))
        if !enabled {
            askOnOptIn = false
            discardUndelivered()
            cancel(NotificationKind.allCases.map(\.identifier) + [testID])
        }
        if changed || platformChanged {
            let id = NotificationKind.platformSignIn.identifier
            pending.removeAll { $0.identifier == id }
            cancel([id])
            platformAlerts = PlatformAlerts()
            monitorPlatformSSO(suspended: suspended)
        }
        refreshAuthorization()
    }

    func isEnabled(_ kind: NotificationKind) -> Bool {
        permitted && defaults.bool(forKey: kind.preferenceKey)
    }

    func setEnabled(_ enabled: Bool, for kind: NotificationKind) {
        guard permitted, ManagedPolicy.current.notificationsEnabled != false, isEnabled(kind) != enabled else { return }
        objectWillChange.send()
        defaults.set(enabled, forKey: kind.preferenceKey)
        if enabled {
            askOnOptIn = true
        } else if kind == .expiry {
            clearExpiry(keepDelivered: false)
        } else {
            pending.removeAll { $0.identifier == kind.identifier }
            cancel([kind.identifier])
        }
        if kind == .platformSignIn {
            platformAlerts = PlatformAlerts()
            monitorPlatformSSO()
        }
        refreshAuthorization()
    }

    // Opt-in only. Keep the two decision signals, never retain a status report or identity.
    func monitorPlatformSSO(suspended: Bool = false) {
        self.suspended = suspended
        platformTask?.cancel()
        platformTask = nil
        guard !suspended, isEnabled(.platformSignIn) else { return }
        platformTask = Task { [weak self] in
            while !Task.isCancelled, self?.isEnabled(.platformSignIn) == true,
                  ManagedPolicy.current.notificationsEnabled != false {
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
        let policy = ManagedPolicy.current
        guard policy.notificationsEnabled != false, policy.platformFailureThreshold == platformThreshold else { return }
        let wasActive = platformAlerts.active
        if let kind = platformAlerts.observe(health: health, requiresSignIn: required, threshold: platformThreshold,
                                             quiet: policy.isQuiet(.platformSignIn, at: Date())) {
            post(kind)
        } else if health == .current, wasActive {
            let id = NotificationKind.platformSignIn.identifier
            pending.removeAll { $0.identifier == id }
            cancel([id])
        }
    }

    func post(_ kind: NotificationKind) {
        guard kind != .expiry else { return }
        enqueue(kind.identifier, title: kind.title, body: kind.body)
    }

    func sendTest() {
        guard permitted, ManagedPolicy.current.notificationsEnabled != false else { return }
        askOnOptIn = true
        enqueue(testID, title: "KerbScope test notification", body: "Notifications are working on this Mac.")
    }

    private func enqueue(_ id: String, title: String, body: String) {
        guard allowDelivery(id), !pending.contains(where: { $0.identifier == id }) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        pending.append(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        refreshAuthorization()
    }

    func update(_ credential: Credential?) {
        waitingForObservation = false
        let now = Date()
        let warning = ExpiryWarning(credential, now: now, minutes: warningMinutes)
        target = isEnabled(.expiry) && warning?.permitted(by: .current, now: now) == true ? warning : nil
        guard isEnabled(.expiry) || defaults.object(forKey: registeredKey) != nil else { return }
        refreshAuthorization()
    }

    private func discardUndelivered() {
        for request in pending { platformAlerts.discarded(request.identifier) }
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
                    if !allowed || !waitingForObservation {
                        try await reconcile(allowed ? target : nil, in: center)
                    }
                } catch {
                    statusMessage = "Could not schedule the expiry warning."
                }
                while !needsUpdate, !pending.isEmpty {
                    let request = pending.removeFirst()
                    guard allowDelivery(request.identifier) else { continue }
                    do {
                        try await center.add(request)
                        // The user may have disabled this alert while add() was in flight.
                        if !allowDelivery(request.identifier) { cancel([request.identifier]) }
                    } catch {
                        platformAlerts.discarded(request.identifier)
                        statusMessage = "Could not send a notification."
                    }
                }
            }
        }
    }

    private func canNotify(in center: UNUserNotificationCenter) async throws -> Bool {
        var status = await center.notificationSettings().authorizationStatus
        guard permitted, ManagedPolicy.current.notificationsEnabled != false else {
            askOnOptIn = false
            statusMessage = "Notifications are disabled by your organization."
            return false
        }
        let optedIn = NotificationKind.allCases.contains(where: isEnabled)
        let shouldAsk = askOnOptIn && (optedIn || pending.contains { $0.identifier == testID })
        askOnOptIn = false
        if shouldAsk && status == .notDetermined {
            status = try await center.requestAuthorization(options: .alert) ? .authorized : .denied
            guard permitted, ManagedPolicy.current.notificationsEnabled != false else {
                statusMessage = "Notifications are disabled by your organization."
                return false
            }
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

    private func clearExpiry(keepDelivered: Bool) {
        target = nil
        waitingForObservation = keepDelivered
        let previous = defaults.dictionary(forKey: registeredKey) as? [String: Date] ?? [:]
        let plan = ExpiryWarning.plan(for: nil, registered: previous, now: Date())
        cancel(keepDelivered ? plan.cancel.filter { plan.retained[$0] == nil } : plan.cancel)
        if previous != plan.retained {
            defaults.set(plan.retained.isEmpty ? nil : plan.retained, forKey: registeredKey)
        }
    }

    private func reconcile(_ warning: ExpiryWarning?, in center: UNUserNotificationCenter) async throws {
        let previous = defaults.dictionary(forKey: registeredKey) as? [String: Date] ?? [:]
        let now = Date()
        let plan = ExpiryWarning.plan(for: warning, registered: previous, now: now)
        cancel(plan.cancel)
        var records = plan.retained
        if previous != records { defaults.set(records.isEmpty ? nil : records, forKey: registeredKey) }
        guard let next = plan.schedule, shouldPresent(next.identifier) else { return }

        let content = UNMutableNotificationContent()
        content.title = NotificationKind.expiry.title
        content.body = "Your default ticket expires in \(ExpiryWarning.intervalLabel(next.minutes)) or less."
        let delay = next.delay(at: now)
        let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false) : nil
        try await center.add(UNNotificationRequest(identifier: next.identifier, content: content, trigger: trigger))
        guard shouldPresent(next.identifier) else {
            cancel([next.identifier])
            return
        }
        records[next.identifier] = next.expires
        defaults.set(records, forKey: registeredKey)
    }

    // Quiet hours can begin while waiting for authorization, add(), or foreground presentation.
    private func allowDelivery(_ id: String) -> Bool {
        let allowed = shouldPresent(id)
        if !allowed { platformAlerts.discarded(id) }
        return allowed
    }

    private func shouldPresent(_ id: String) -> Bool {
        let policy = ManagedPolicy.current
        guard permitted, policy.notificationsEnabled != false else { return false }
        if id == testID { return true }
        let now = Date()
        if let target, target.identifier == id {
            return isEnabled(.expiry) && target.permitted(by: policy, now: now)
        }
        guard let kind = NotificationKind.allCases.first(where: { $0.identifier == id }),
              kind != .expiry, isEnabled(kind), !policy.isQuiet(kind, at: now) else { return false }
        return kind != .platformSignIn || (platformAlerts.active && policy.platformFailureThreshold == platformThreshold)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let id = notification.request.identifier
        return await MainActor.run {
            allowDelivery(id) ? [.banner, .list] : []
        }
    }
}
