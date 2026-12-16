import Foundation
import CryptoKit

public extension Credential {
    /// Both expiration signals must allow use. A missing timestamp is unknown.
    func isValid(at date: Date) -> Bool {
        !isExpired && (expires.map { $0 > date } ?? false)
    }
}

public struct TemporarySwitch: Codable, Equatable, Sendable {
    public let cacheName: String
    public private(set) var expiresAt: Date
    public let returnCacheName: String?
    // Optional for selections saved by 0.3.0. New timers also bind the two accounts
    // without saving the principal in UserDefaults.
    private let selectedIdentity: Data?
    private let previousIdentity: Data?

    public init(selected: Credential, expiresAt: Date, previous: Credential?) {
        self.cacheName = selected.cacheName
        self.expiresAt = expiresAt
        self.returnCacheName = previous?.cacheName
        self.selectedIdentity = Self.identity(selected)
        self.previousIdentity = previous.map(Self.identity)
    }

    private static func identity(_ ticket: Credential) -> Data {
        Data(SHA256.hash(data: Data((ticket.cacheName + "\0" + ticket.rawPrincipal).utf8)))
    }

    func matches(_ ticket: Credential) -> Bool {
        ticket.cacheName == cacheName && (selectedIdentity == nil || selectedIdentity == Self.identity(ticket))
    }

    func due(at date: Date) -> Self {
        var due = self
        due.expiresAt = date
        return due
    }

    public init(cacheName: String, expiresAt: Date, returnCacheName: String? = nil) {
        self.cacheName = cacheName
        self.expiresAt = expiresAt
        self.returnCacheName = returnCacheName
        self.selectedIdentity = nil
        self.previousIdentity = nil
    }

    /// Leave a newer manual default alone when the temporary selection ends.
    public func previousDefault(in credentials: [Credential], at date: Date) -> Credential? {
        guard Credential.isConsistentSnapshot(credentials),
              let returnCacheName, returnCacheName != cacheName,
              let current = credentials.first(where: \.isDefault), matches(current) else { return nil }
        return credentials.first {
            $0.cacheName == returnCacheName && $0.isValid(at: date) &&
            (previousIdentity == nil || previousIdentity == Self.identity($0))
        }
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
        guard Credential.isConsistentSnapshot(credentials) else { return .preferredAmbiguous }
        // A temporary selection belongs to a specific cache, even within a shared realm.
        if let temporary, temporary.expiresAt > now {
            guard let target = credentials.first(where: temporary.matches),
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
