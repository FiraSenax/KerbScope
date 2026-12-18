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
    }

    public let date: Date
    public let signal: PasswordSignal?
    private let end: Date
    private let scope: Int?
    private let baseline: State?

    /// A time entered with a minute picker has less precision than a live marker.
    public init?(at date: Date, minutePrecision: Bool = false, signal: PasswordSignal? = nil,
                 previous: PlatformSSOStatus, checkedAt: Date, now: Date) {
        guard date <= now, checkedAt <= now, date.timeIntervalSince1970.isFinite else { return nil }
        let precision: TimeInterval = minutePrecision ? 60 : 1
        let intervalStart = (date.timeIntervalSince1970 / precision).rounded(.down) * precision
        self.date = Date(timeIntervalSince1970: intervalStart)
        self.signal = signal
        end = self.date.addingTimeInterval(precision)
        scope = previous.providerComparison
        baseline = previous.accountReported && checkedAt < self.date ? State(previous) : nil
    }

    public func compare(_ status: PlatformSSOStatus, startedAt start: Date) -> Comparison {
        func unavailable(_ reason: String) -> Comparison {
            Comparison(login: .unknown, receipt: .unknown, changes: [], guidance: reason)
        }
        guard start >= date else {
            return unavailable("Refresh Status to get a reading after the marker.")
        }
        guard let scope, scope == status.providerComparison else {
            return unavailable("Account or extension changed, or status is unavailable. Check registration before comparing.")
        }
        func timing(_ value: Date?) -> Timing {
            guard let value else { return .unknown }
            if value < date { return .before }
            return value < end ? .overlap : .after
        }
        let login = timing(status.lastLogin), receipt = timing(status.received)
        let changes: [String]
        if !status.accountReported {
            changes = ["No account identifier reported. Only the current session times are shown."]
        } else if let baseline {
            changes = State(status).changes(from: baseline)
        } else {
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
        return Comparison(login: login, receipt: receipt, changes: changes, guidance: guidance)
    }

    private struct State: Sendable {
        let registration, session: String
        let mapping: PlatformTicketMapping?

        init(_ status: PlatformSSOStatus) {
            registration = status.registrationConfirmed ? "Confirmed" :
                (status.registration == false ? "Incomplete" : "Unconfirmed")
            session = status.lifetime.rawValue
            mapping = status.ticketMapping
        }

        func changes(from old: State) -> [String] {
            var result: [String] = []
            func compare(_ name: String, _ previous: String?, _ current: String?) {
                if previous != current {
                    result.append("\(name) · \(previous ?? "Unavailable") → \(current ?? "Unavailable")")
                }
            }
            compare("Registration", old.registration, registration)
            compare("Session", old.session, session)
            compare("Cloud import", old.mapping?.cloud.result.rawValue, mapping?.cloud.result.rawValue)
            compare("Cloud cache", old.mapping?.cloud.cache.rawValue, mapping?.cloud.cache.rawValue)
            compare("AD import", old.mapping?.onPrem.result.rawValue, mapping?.onPrem.result.rawValue)
            compare("AD cache", old.mapping?.onPrem.cache.rawValue, mapping?.onPrem.cache.rawValue)
            compare("Default source", old.mapping?.defaultSource.rawValue, mapping?.defaultSource.rawValue)
            return result.isEmpty ? ["No change in the reported registration, lifetime category or ticket sources."] : result
        }
    }
}
