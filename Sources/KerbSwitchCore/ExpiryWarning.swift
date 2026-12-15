import CryptoKit
import Foundation

public struct ExpiryWarning: Equatable, Sendable {
    private static let leadTime: TimeInterval = 10 * 60
    public let identifier: String
    public let expires: Date

    public init?(_ credential: Credential?, now: Date) {
        guard let credential, credential.isDefault, !credential.isExpired,
              let expires = credential.expires, expires > now else { return nil }
        self.expires = expires
        // The notification center and preferences only need an opaque key for this renewal.
        let key = "\(credential.cacheName)\0\(expires.timeIntervalSinceReferenceDate)"
        identifier = "expiry." + Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }

    public func delay(at now: Date) -> TimeInterval {
        max(0, expires.timeIntervalSince(now) - Self.leadTime)
    }

    /// Keep a record of due alerts until expiry, even if dismissed or switched away.
    /// A future alert cancelled before its due date can be scheduled again.
    public static func plan(for target: Self?, registered: [String: Date], now: Date)
        -> (cancel: [String], retained: [String: Date], schedule: Self?) {
        let current = target.flatMap { $0.expires > now ? $0 : nil }
        let cancel = registered.keys.filter { $0 != current?.identifier }
        let retained = registered.filter { id, expiry in
            expiry > now && (id == current?.identifier || expiry.timeIntervalSince(now) <= leadTime)
        }
        let schedule = current.flatMap { retained[$0.identifier] == nil ? $0 : nil }
        return (cancel, retained, schedule)
    }
}
