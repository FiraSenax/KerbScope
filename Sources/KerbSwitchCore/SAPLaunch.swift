import Foundation

/// A one-time check requested by the user, independent of automatic switching.
public enum SAPLaunch {
    public enum Issue: Error, Equatable {
        case noRealm, temporaryConflict, missing, expired, ambiguous, notConfirmed
    }

    /// Returns true only if a new default was set and independently confirmed.
    public static func prepare(
        preferredRealm: String?,
        temporary: TemporarySwitch?,
        list: () throws -> [Credential],
        setDefault: (Credential) throws -> Void,
        now: () -> Date = Date.init
    ) throws -> Bool {
        guard let realm = preferredRealm?.trimmingCharacters(in: .whitespacesAndNewlines),
              !realm.isEmpty else { throw Issue.noRealm }

        let tickets = try list()
        let target: Credential
        switch SwitchPlan.evaluate(tickets, preferredRealm: realm, autoSwitch: true,
                                   temporary: temporary, now: now()) {
        case .idle: throw Issue.noRealm
        case .noTickets, .preferredMissing: throw Issue.missing
        case .preferredExpired: throw Issue.expired
        case .preferredAmbiguous: throw Issue.ambiguous
        case .preferredActive: return false
        case .temporaryUnavailable, .switchToTemporary: throw Issue.temporaryConflict
        case .temporaryActive:
            guard tickets.first(where: \.isDefault)?.realm.caseInsensitiveCompare(realm) == .orderedSame
            else { throw Issue.temporaryConflict }
            return false
        case .switchToPreferred(let ticket): target = ticket
        }

        try setDefault(target)
        // Ticket renewal or another process may have changed the default meanwhile.
        let confirmed = try list().first(where: \.isDefault)
        guard let confirmed, confirmed.cacheName == target.cacheName,
              confirmed.rawPrincipal == target.rawPrincipal, confirmed.isValid(at: now())
        else { throw Issue.notConfirmed }
        return true
    }
}
