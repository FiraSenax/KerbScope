import Foundation

public extension Credential {
    /// Honor an explicit expiration even when the reported timestamp is missing.
    func isValid(at date: Date) -> Bool {
        !isExpired && (expires.map { $0 > date } ?? true)
    }
}

public struct TemporarySwitch: Codable, Equatable, Sendable {
    public let cacheName: String
    public let expiresAt: Date
    public let returnCacheName: String?

    public init(cacheName: String, expiresAt: Date, returnCacheName: String? = nil) {
        self.cacheName = cacheName
        self.expiresAt = expiresAt
        self.returnCacheName = returnCacheName
    }

    /// Leave a newer manual default alone when the temporary selection ends.
    public func previousDefault(in credentials: [Credential], at date: Date) -> Credential? {
        guard let returnCacheName, returnCacheName != cacheName,
              credentials.first(where: \.isDefault)?.cacheName == cacheName else { return nil }
        return credentials.first { $0.cacheName == returnCacheName && $0.isValid(at: date) }
    }
}

/// A decision for one snapshot of the ticket list. Only the two switch cases require a change.
public enum SwitchPlan: Equatable, Sendable {
    case idle, noTickets
    case preferredMissing, preferredExpired, preferredAmbiguous, preferredActive
    case switchToPreferred(Credential)
    case temporaryUnavailable, temporaryActive
    case switchToTemporary(Credential)

    public static func evaluate(
        _ credentials: [Credential],
        preferredRealm: String?,
        autoSwitch: Bool,
        temporary: TemporarySwitch?,
        now: Date
    ) -> SwitchPlan {
        // A temporary selection belongs to a specific cache, even within a shared realm.
        if let temporary, temporary.expiresAt > now {
            guard let target = credentials.first(where: { $0.cacheName == temporary.cacheName }),
                  target.isValid(at: now) else { return .temporaryUnavailable }
            return target.isDefault ? .temporaryActive : .switchToTemporary(target)
        }

        guard !credentials.isEmpty else { return .noTickets }
        guard autoSwitch, let preferredRealm, !preferredRealm.isEmpty else { return .idle }
        let matches = credentials.filter { $0.realm.caseInsensitiveCompare(preferredRealm) == .orderedSame }
        guard !matches.isEmpty else { return .preferredMissing }
        let valid = matches.filter { $0.isValid(at: now) }
        if valid.contains(where: \.isDefault) { return .preferredActive }
        guard let target = valid.first else { return .preferredExpired }
        // A realm alone cannot distinguish multiple accounts or caches.
        guard valid.count == 1 else { return .preferredAmbiguous }
        return .switchToPreferred(target)
    }
}
