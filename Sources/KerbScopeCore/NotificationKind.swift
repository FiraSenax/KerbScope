import Foundation

/// No credential, cache name or command output is part of a notification.
public enum NotificationKind: String, CaseIterable, Sendable {
    case expiry, preferredSwitch, entraDefault, automaticFailure, temporaryEnded, launchBlocked, platformSignIn

    public var preferenceKey: String {
        // Keep the existing opt-in when upgrading from the single-client launcher.
        if self == .launchBlocked { return "notifications.sapBlocked" }
        return self == .expiry ? "expiryNotifications" : "notifications.\(rawValue)"
    }

    public var identifier: String { "event.\(rawValue)" }

    public var title: String {
        switch self {
        case .expiry: return "Kerberos ticket expiring soon"
        case .preferredSwitch: return "Preferred ticket selected"
        case .entraDefault: return "Microsoft Entra became the default"
        case .automaticFailure: return "Automatic switch failed"
        case .temporaryEnded: return "Temporary switch ended"
        case .launchBlocked: return "Application launch blocked"
        case .platformSignIn: return "Platform SSO session expired"
        }
    }

    public var body: String {
        switch self {
        case .expiry: return "Your default ticket expires in 10 minutes or less."
        case .preferredSwitch: return "KerbScope verified your preferred ticket as the default."
        case .entraDefault: return "KerbScope detected a change to the Entra ticket. Check the current default in the menu."
        case .automaticFailure: return "KerbScope could not confirm the requested default. Check Switching Status."
        case .temporaryEnded: return "The temporary selection has ended. Check your current ticket in KerbScope."
        case .launchBlocked: return "Check the application and ticket selection in KerbScope."
        case .platformSignIn: return "Check Platform SSO Status in KerbScope. Sign in if macOS asks."
        }
    }
}

/// One local alert per confirmed incident. An unreadable or ambiguous sample is not recovery.
public struct PlatformAlerts: Sendable {
    public private(set) var active = false
    private var consecutiveFailures = 0
    public init() {}

    /// An alert can be suppressed between the confirming sample and delivery.
    /// Keep the evidence, but require a new observation before trying again.
    public mutating func discarded(_ identifier: String) {
        if identifier == NotificationKind.platformSignIn.identifier { active = false }
    }

    public mutating func observe(health: PlatformSSOStatus.Health, requiresSignIn: Bool,
                                 threshold: Int = 1, quiet: Bool = false) -> NotificationKind? {
        if health == .current { active = false }
        guard health == .attention, requiresSignIn, !active, (1...12).contains(threshold) else {
            consecutiveFailures = 0
            return nil
        }
        consecutiveFailures = min(consecutiveFailures + 1, threshold)
        // A quiet interval never queues a stale sign-in request. A fresh reading
        // must still confirm expiry once the interval ends.
        guard consecutiveFailures == threshold, !quiet else { return nil }
        active = true
        return .platformSignIn
    }
}

public extension Credential {
    /// Re-read the default after kswitch. A cache can be replaced during renewal.
    func isConfirmedDefault(in tickets: [Credential], at date: Date) -> Bool {
        guard Credential.isConsistentSnapshot(tickets),
              let current = tickets.first(where: \.isDefault) else { return false }
        return current.cacheName == cacheName && current.rawPrincipal == rawPrincipal && current.isValid(at: date)
    }
}

/// Keep only transition flags in memory. Periodic checks should not repeat an alert.
public struct SwitchEvents {
    private var wasEntra: Bool?
    private var failing = false

    public init() {}

    private static func isEntra(_ realm: String) -> Bool {
        realm.caseInsensitiveCompare("KERBEROS.MICROSOFTONLINE.COM") == .orderedSame
    }

    /// Observe the default *before* any automatic correction, then record our own changes silently.
    public mutating func observe(_ tickets: [Credential], intentional: Bool = false) -> NotificationKind? {
        guard let current = tickets.first(where: \.isDefault) else { return nil }
        let nowEntra = Self.isEntra(current.realm)
        defer { wasEntra = nowEntra }
        return !intentional && wasEntra == false && nowEntra ? .entraDefault : nil
    }

    public mutating func automaticCheck(failed: Bool) -> NotificationKind? {
        defer { failing = failed }
        return failed && !failing ? .automaticFailure : nil
    }

    /// Call after verifying a change to the configured realm. Entra itself can be preferred.
    public static func preferredSwitch(realm: String?) -> NotificationKind? {
        guard let realm, !realm.isEmpty, !isEntra(realm) else { return nil }
        return .preferredSwitch
    }
}
