import CoreFoundation
import Foundation

/// Only macOS-enforced preferences are policy. Never elevate a local default to a management rule.
public struct ManagedPolicy: Sendable, Equatable {
    public enum Key: String, CaseIterable, Sendable {
        case readOnly = "ManagedReadOnly"
        case realm = "ManagedPreferredRealm"
        case automatic = "ManagedAutomaticSwitching"
        case interval = "ManagedCheckInterval"
        case network = "ManagedAllowNetworkChecks"
        case export = "ManagedAllowExport"
        case renewal = "ManagedAllowTicketRenewal"
        case updateManagement = "ManagedUpdateManagement"
        case updateChannel = "ManagedUpdateChannel"
        case applications = "ManagedAllowedApplications"
        case redactedExport = "ManagedRequireRedactedExport"
        case notifications = "ManagedNotificationsEnabled"
        case expiryWarning = "ManagedExpiryWarningMinutes"
        case quietHours = "ManagedNotificationQuietHours"
        case platformThreshold = "ManagedPlatformSSOFailureThreshold"
    }

    public enum UpdateManagement: String, Sendable { case user, intune, sparkle }
    public enum UpdateChannel: String, Sendable { case stable, rc }

    public let keys: Set<Key>
    public let invalid: Set<Key>
    public let preferredRealm: String?
    public let automatic: Bool?
    public let interval: Int?
    public let readOnly: Bool
    public let allowsNetwork: Bool
    public let allowsExport: Bool
    private let renewal: Bool?
    /// Old profiles delegated renewal to the network switch. Explicit renewal permission
    /// can override that default, but read-only mode always wins.
    public var allowsTicketRenewal: Bool { !readOnly && (renewal ?? allowsNetwork) }
    public let updateManagement: UpdateManagement
    public let updateChannel: UpdateChannel?
    /// An absent list preserves the user's existing clients. An empty list denies all launches.
    public let allowedApplications: [String: String]?
    public let requiresRedactedExport: Bool
    /// nil leaves notification choices local. true still respects OS permission and per-event opt-ins.
    public let notificationsEnabled: Bool?
    public let expiryWarningMinutes: Int?
    public let quietHours: [NotificationKind: NotificationQuietHours]
    public let platformFailureThreshold: Int

    public static var current: Self {
        let defaults = UserDefaults.standard
        return Self { key in
            guard defaults.objectIsForced(forKey: key.rawValue) else { return nil }
            return defaults.object(forKey: key.rawValue) ?? NSNull()
        }
    }

    init(forced: (Key) -> Any?) {
        var settings: [Key: Any] = [:]
        for key in Key.allCases { settings[key] = forced(key) }
        keys = Set(settings.keys)
        var errors = Set<Key>()
        func read<T>(_ key: Key, using parse: (Any) -> T?) -> T? {
            guard let raw = settings[key] else { return nil }
            guard let value = parse(raw) else {
                errors.insert(key)
                return nil
            }
            return value
        }
        func boolean(_ key: Key) -> Bool? {
            read(key) { raw in
                guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
                return n.boolValue
            }
        }
        func integer(_ key: Key, in range: ClosedRange<Int>) -> Int? {
            read(key) { raw in
                guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      !["f", "d"].contains(String(cString: n.objCType)),
                      let value = Int(exactly: n), range.contains(value) else { return nil }
                return value
            }
        }
        let pause = boolean(.readOnly)
        let network = boolean(.network)
        let export = boolean(.export)
        let switching = boolean(.automatic)
        renewal = boolean(.renewal)
        let redaction = boolean(.redactedExport)
        let notifications = boolean(.notifications)
        interval = integer(.interval, in: 15...300)
        expiryWarningMinutes = integer(.expiryWarning, in: 1...1440)
        platformFailureThreshold = integer(.platformThreshold, in: 1...12) ?? 1
        quietHours = read(.quietHours) { raw -> [NotificationKind: NotificationQuietHours]? in
            guard let entries = raw as? [String: String] else { return nil }
            var schedule: [NotificationKind: NotificationQuietHours] = [:]
            for (event, text) in entries {
                guard let kind = NotificationKind(rawValue: event),
                      let hours = NotificationQuietHours(text) else { return nil }
                schedule[kind] = hours
            }
            return schedule
        } ?? [:]
        preferredRealm = read(.realm) { raw in
            guard let name = raw as? String, EnvironmentChecks.validRealm(name) else { return nil }
            return name
        }
        let management = read(.updateManagement) { ($0 as? String).flatMap(UpdateManagement.init(rawValue:)) }
        let channel = read(.updateChannel) { ($0 as? String).flatMap(UpdateChannel.init(rawValue:)) }
        let applications: [String: String]? = read(.applications) { raw in
            guard let entries = raw as? [String: String], entries.allSatisfy({
                Self.validBundleID($0.key) && EnvironmentChecks.validRealm($0.value)
            }) else { return nil }
            return entries
        }
        // Never start switching to a locally chosen target because a profile enabled automation,
        // or silently reuse a user's previous automation setting for a newly managed target.
        if switching == true && preferredRealm == nil { errors.insert(.automatic) }
        invalid = errors
        automatic = errors.isEmpty ? (switching ?? (preferredRealm == nil ? nil : false)) : false
        readOnly = !errors.isEmpty || pause == true
        allowsNetwork = errors.isEmpty && network != false
        allowsExport = errors.isEmpty && export != false
        let invalidUpdater = errors.contains(.updateManagement) || errors.contains(.updateChannel)
        updateManagement = invalidUpdater ? .intune : (management ?? .user)
        updateChannel = invalidUpdater ? .stable : channel
        allowedApplications = errors.contains(.applications) ? [:] : applications
        requiresRedactedExport = errors.contains(.redactedExport) || redaction == true
        let validNotifications = errors.isDisjoint(with: [.notifications, .expiryWarning, .quietHours, .platformThreshold])
        notificationsEnabled = validNotifications ? notifications : false
    }

    public func isQuiet(_ kind: NotificationKind, at date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        quietHours[kind]?.contains(date, calendar: calendar) ?? false
    }

    public func permitsSelection(in realm: String) -> Bool {
        guard !readOnly else { return false }
        guard let preferredRealm else { return true }
        return EnvironmentChecks.validRealm(realm) && preferredRealm.caseInsensitiveCompare(realm) == .orderedSame
    }

    public func permitsRenewal(in realm: String) -> Bool {
        allowsTicketRenewal && permitsSelection(in: realm)
    }

    private static func validBundleID(_ id: String) -> Bool {
        // Swift strings compare canonically equivalent Unicode characters as equal. Require
        // ASCII for both the profile key and the signed identifier before dictionary lookup.
        id.utf8.count <= 255 && id.utf8.allSatisfy { $0 < 128 } &&
            id.wholeMatch(of: #/[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/#) != nil
    }

    /// A client must also pass its independent code-signing and publisher checks.
    public func permitsApplication(bundleID: String, realm: String) -> Bool {
        guard permitsSelection(in: realm) else { return false }
        guard let allowedApplications else { return true }
        guard Self.validBundleID(bundleID), let required = allowedApplications[bundleID],
              EnvironmentChecks.validRealm(realm) else { return false }
        return required.caseInsensitiveCompare(realm) == .orderedSame
    }

    public func pollInterval(paused: Bool, active: Bool) -> TimeInterval {
        if paused { return 15 }
        return TimeInterval(interval ?? (active ? 30 : 120))
    }
}
