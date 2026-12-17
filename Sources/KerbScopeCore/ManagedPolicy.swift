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
    }

    public let keys: Set<Key>
    public let invalid: Set<Key>
    public let preferredRealm: String?
    public let automatic: Bool?
    public let interval: Int?
    public let readOnly: Bool
    public let allowsNetwork: Bool
    public let allowsExport: Bool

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
        func boolean(_ key: Key) -> Bool? {
            guard let raw = settings[key] else { return nil }
            guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                errors.insert(key)
                return nil
            }
            return n.boolValue
        }
        let pause = boolean(.readOnly)
        let network = boolean(.network)
        let export = boolean(.export)
        let switching = boolean(.automatic)
        if let name = settings[.realm] as? String, EnvironmentChecks.validRealm(name) {
            preferredRealm = name
        } else {
            preferredRealm = nil
            if settings[.realm] != nil { errors.insert(.realm) }
        }
        if let n = settings[.interval] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           !["f", "d"].contains(String(cString: n.objCType)), (15...300).contains(n.intValue) {
            interval = n.intValue
        } else {
            interval = nil
            if settings[.interval] != nil { errors.insert(.interval) }
        }
        // Never start switching to a locally chosen target because a profile enabled automation,
        // or silently reuse a user's previous automation setting for a newly managed target.
        if switching == true && preferredRealm == nil { errors.insert(.automatic) }
        invalid = errors
        automatic = errors.isEmpty ? (switching ?? (preferredRealm == nil ? nil : false)) : false
        readOnly = !errors.isEmpty || pause == true
        allowsNetwork = errors.isEmpty && network != false
        allowsExport = errors.isEmpty && export != false
    }

    public func permitsSelection(in realm: String) -> Bool {
        guard !readOnly else { return false }
        guard let preferredRealm else { return true }
        return EnvironmentChecks.validRealm(realm) && preferredRealm.caseInsensitiveCompare(realm) == .orderedSame
    }

    public func pollInterval(paused: Bool, active: Bool) -> TimeInterval {
        if paused { return 15 }
        return TimeInterval(interval ?? (active ? 30 : 120))
    }
}
