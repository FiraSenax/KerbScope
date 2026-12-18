import Foundation

/// Apple Kerberos SSO Extension User Guide, p. 11. Distributed notifications are
/// unauthenticated hints. Never consume a payload or initiate a check from one.
public enum PasswordSignal: String, CaseIterable, Sendable {
    case change = "com.apple.KerberosPlugin.ADPasswordChanged"
    case changeAndSync = "com.apple.KerberosExtension.passwordChangedWithPasswordSync"
    case sync = "com.apple.KerberosPlugin.LocalPasswordSynced"

    public var description: String {
        switch self {
        case .change: return "AD password change"
        case .changeAndSync: return "AD password change and local sync"
        case .sync: return "Local password sync"
        }
    }
}

/// Compare observations around a point in time without claiming that the event
/// caused them. The baseline intentionally omits keys, account data and token dates.
public struct PasswordReview: Sendable {
    public enum Timing: String, Sendable {
        case before = "Before marker", after = "After marker", overlap = "Order unclear", unknown = "Unavailable"
    }

    public struct Comparison: Sendable {
        public let login, receipt: Timing
        public let changes: [String]
        public let guidance: String
        let evidence: Evidence
    }

    // Only a successful comparison can carry the earlier reading out of the inspector.
    enum Evidence: Sendable {
        case compared(ValidationReading)
        case noBaseline, noAccount, differentScope, stale
    }

    public let date: Date
    public let signal: PasswordSignal?
    private let end: Date
    private let scope: Int?
    private let baseline: ValidationReading?

    /// A time entered with a minute picker has less precision than a live marker.
    public init?(at date: Date, minutePrecision: Bool = false, signal: PasswordSignal? = nil,
                 previous: PlatformSSOStatus, checkedAt: Date, now: Date) {
        guard date <= now, checkedAt <= now, date.timeIntervalSince1970.isFinite else { return nil }
        let precision: TimeInterval = minutePrecision ? 60 : 1
        let intervalStart = (date.timeIntervalSince1970 / precision).rounded(.down) * precision
        self.date = Date(timeIntervalSince1970: intervalStart)
        self.signal = signal
        end = self.date.addingTimeInterval(precision)
        scope = previous.resetScope
        baseline = scope != nil && previous.accountReported && checkedAt < self.date ? ValidationReading(previous) : nil
    }

    public func compare(_ status: PlatformSSOStatus, startedAt start: Date) -> Comparison {
        func unavailable(_ reason: String, _ evidence: Evidence) -> Comparison {
            Comparison(login: .unknown, receipt: .unknown, changes: [], guidance: reason, evidence: evidence)
        }
        guard start >= date else {
            return unavailable("Refresh Status to get a reading after the marker.", .stale)
        }
        guard let scope, scope == status.resetScope else {
            return unavailable("Account or extension changed, or status is unavailable. Check registration before comparing.",
                               .differentScope)
        }
        func timing(_ value: Date?) -> Timing {
            guard let value else { return .unknown }
            if value < date { return .before }
            return value < end ? .overlap : .after
        }
        let login = timing(status.lastLogin), receipt = timing(status.received)
        let changes: [String]
        let evidence: Evidence
        if !status.accountReported {
            evidence = .noAccount
            changes = ["No account identifier reported. Only the current session times are shown."]
        } else if let baseline {
            evidence = .compared(baseline)
            changes = ValidationReading(status).changes(from: baseline)
        } else {
            evidence = .noBaseline
            changes = ["No reading from before the marker. Only the reported times can be compared."]
        }
        let guidance: String
        if !status.registrationConfirmed {
            guidance = "Review device and user registration in Users & Groups."
        } else if status.health == .attention {
            guidance = status.summary
        } else if login == .after && receipt == .after {
            guidance = "Both times advanced past the marker. Check the default ticket and retry the affected app."
        } else if receipt == .after {
            guidance = "A later receipt can be a routine refresh. A new sign-in is unconfirmed."
        } else if receipt == .before {
            guidance = "The token predates the marker. Check the account in Users & Groups and refresh the status after sign-in."
        } else {
            guidance = "The order is unclear. Check the session dates and refresh after sign-in."
        }
        return Comparison(login: login, receipt: receipt, changes: changes, guidance: guidance, evidence: evidence)
    }
}

private extension ValidationReading {
    func changes(from old: Self) -> [String] {
        var result: [String] = []
        func compare(_ name: String, _ previous: String?, _ current: String?) {
            if previous != current {
                result.append("\(name) · \(previous ?? "Unavailable") → \(current ?? "Unavailable")")
            }
        }
        compare("Registration", old.registration, registration)
        compare("Session", old.session, session)
        compare("Cloud import", old.tickets?.cloud.ssoImport, tickets?.cloud.ssoImport)
        compare("Cloud cache", old.tickets?.cloud.localCache, tickets?.cloud.localCache)
        compare("AD import", old.tickets?.onPrem.ssoImport, tickets?.onPrem.ssoImport)
        compare("AD cache", old.tickets?.onPrem.localCache, tickets?.onPrem.localCache)
        compare("Default source", old.tickets?.defaultSource, tickets?.defaultSource)
        return result.isEmpty ? ["No change in the reported registration, lifetime category or ticket sources."] : result
    }
}
