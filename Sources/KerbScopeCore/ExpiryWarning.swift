import CryptoKit
import Foundation

public struct ExpiryWarning: Equatable, Sendable {
    public static let defaultMinutes = 10
    public let minutes: Int
    public let identifier: String
    public let expires: Date

    public init?(_ credential: Credential?, now: Date, minutes: Int = Self.defaultMinutes) {
        guard (1...1440).contains(minutes), let credential, credential.isDefault, !credential.isExpired,
              let expires = credential.expires, expires > now else { return nil }
        self.minutes = minutes
        self.expires = expires
        // The notification center and preferences only need an opaque key for this renewal.
        let key = "\(credential.cacheName)\0\(expires.timeIntervalSinceReferenceDate)"
        // Preserve the original identifier for installations using the ten-minute default.
        let prefix = minutes == Self.defaultMinutes ? "expiry." : "expiry.\(minutes)."
        identifier = prefix + Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }

    public func delay(at now: Date) -> TimeInterval {
        max(0, expires.timeIntervalSince(now) - TimeInterval(minutes * 60))
    }

    /// Evaluate the intended delivery time. During quiet hours a later ticket
    /// observation can offer a warning only if this renewal is still valid.
    public func permitted(by policy: ManagedPolicy, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        policy.notificationsEnabled != false && expires > now
            && minutes == (policy.expiryWarningMinutes ?? Self.defaultMinutes)
            && !policy.isQuiet(.expiry, at: now.addingTimeInterval(delay(at: now)), calendar: calendar)
    }

    public static func intervalLabel(_ minutes: Int) -> String {
        minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    private static func leadTime(for identifier: String) -> TimeInterval {
        let parts = identifier.split(separator: ".")
        if parts.count == 3, let minutes = Int(parts[1]), (1...1440).contains(minutes) {
            return TimeInterval(minutes * 60)
        }
        return TimeInterval(defaultMinutes * 60)
    }

    /// Keep a record of due alerts until expiry, even if dismissed or switched away.
    /// A future alert cancelled before its due date can be scheduled again.
    public static func plan(for target: Self?, registered: [String: Date], now: Date)
        -> (cancel: [String], retained: [String: Date], schedule: Self?) {
        let current = target.flatMap { $0.expires > now ? $0 : nil }
        let retained = registered.filter { id, expiry in
            expiry > now && (id == current?.identifier || expiry.timeIntervalSince(now) <= leadTime(for: id))
        }
        // A changed lead time must neither repeat nor dismiss an already due alert for this renewal.
        let key = current?.identifier.split(separator: ".").last
        let currentIDs = retained.keys.filter { key != nil && $0.split(separator: ".").last == key }
        let cancel = registered.keys.filter { !currentIDs.contains($0) }
        return (cancel, retained, currentIDs.isEmpty ? current : nil)
    }
}
