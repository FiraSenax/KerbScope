import Foundation

/// A serial operation over a fresh snapshot. Only the caller persists the verified result.
public struct TicketSession: Sendable, Equatable {
    public var preferred: String?
    public var automatic: Bool
    public var temporary: TemporarySwitch?
    public var readOnly: Bool
    private let management: ManagedPolicy?

    public init(preferred: String? = nil, automatic: Bool = false,
                temporary: TemporarySwitch? = nil, readOnly: Bool = false, management: ManagedPolicy? = nil) {
        self.management = management
        self.preferred = management?.preferredRealm ?? preferred
        self.automatic = management?.automatic ?? automatic
        self.temporary = management?.preferredRealm == nil ? temporary : nil
        self.readOnly = readOnly
    }

    public enum Request: Sendable, Equatable {
        case observe, maintain, endTemporary, launch, select(Credential, minutes: Int?)
        case launchRenewed(LaunchRenewal, expiry: Date)
    }

    /// Valid for one confirmation only. Re-evaluate the normal launch policy at
    /// every step so a different account cannot inherit the user's approval.
    public struct LaunchRenewal: Equatable, Sendable {
        public let ticket: Credential
        fileprivate let session: TicketSession
        fileprivate let otherDefault: Credential?

        func match(in tickets: [Credential], at date: Date) -> Credential? {
            guard let fresh = try? session.renewalPlan(in: tickets, at: date),
                  fresh.otherDefault == otherDefault,
                  fresh.ticket.cacheName == ticket.cacheName,
                  fresh.ticket.rawPrincipal == ticket.rawPrincipal,
                  fresh.ticket.isDefault == ticket.isDefault else { return nil }
            return fresh.ticket
        }
    }

    public func renewalPlan(in tickets: [Credential], at date: Date) throws -> LaunchRenewal {
        guard !readOnly else { throw Issue.readOnly }
        guard temporary == nil else { throw Issue.temporaryConflict }
        guard management?.allowsTicketRenewal != false else { throw KerberosError.managed }
        guard Credential.isConsistentSnapshot(tickets) else { throw KerberosError.invalidSnapshot }
        let current = tickets.first(where: \.isDefault)
        guard let ticket = try launchTarget(in: tickets, at: date) ?? current,
              TicketRenewal.supportsRenewal(ticket, at: date) else { throw Issue.unavailable }
        guard management?.permitsRenewal(in: ticket.realm) != false else { throw KerberosError.managed }
        return LaunchRenewal(ticket: ticket, session: self, otherDefault: ticket.isDefault ? nil : current)
    }

    public enum Issue: LocalizedError, Equatable, Sendable {
        case kerberos(KerberosError), readOnly, temporaryConflict, unavailable, previousUnavailable

        public var errorDescription: String? {
            switch self {
            case .kerberos(let error): return error.errorDescription
            case .readOnly: return "Switching is paused during read-only diagnostics."
            case .temporaryConflict: return "End the temporary selection before opening this application."
            case .unavailable: return "The selected ticket changed or expired. Refresh and choose again."
            case .previousUnavailable: return "The previous ticket is unavailable. Choose a valid ticket."
            }
        }
    }

    public struct Result: Sendable {
        public fileprivate(set) var session: TicketSession
        public fileprivate(set) var before: [Credential]?
        public fileprivate(set) var current: [Credential]?
        public fileprivate(set) var attempted = false
        public fileprivate(set) var issue: Issue?
        public var confirmedSwitch: Bool { attempted && issue == nil }
    }

    /// Keep observations and corrections distinct, including on an unsuccessful verification.
    public func run(_ request: Request, launchBundleID: String? = nil,
                    list: () throws -> [Credential] = Kerberos.list,
                    setDefault: (Credential) throws -> Void = Kerberos.setDefault,
                    now: () -> Date = Date.init) -> Result {
        var result = Result(session: self)
        do {
            let tickets = try list()
            guard Credential.isConsistentSnapshot(tickets) else { throw KerberosError.invalidSnapshot }
            result.before = tickets
            result.current = tickets
            if request == .observe { return result }
            if management?.readOnly == true {
                if request != .maintain { result.issue = .kerberos(.managed) }
                return result
            }
            if readOnly {
                if request != .maintain { result.issue = .readOnly }
                return result
            }
            let date = now()
            var next = self
            let target: Credential?
            switch request {
            case .observe: return result
            case .launch:
                try checkApplication(launchBundleID)
                target = try launchTarget(in: tickets, at: date)
                try checkApplication(launchBundleID, realm: (target ?? tickets.first(where: \.isDefault))?.realm)
            case let .launchRenewed(plan, expiry):
                try checkApplication(launchBundleID)
                guard plan.session == self, let original = plan.ticket.expires, expiry > original,
                      let renewed = plan.match(in: tickets, at: date), renewed.expires == expiry
                else { throw Issue.unavailable }
                try checkApplication(launchBundleID, realm: renewed.realm)
                target = renewed.isDefault ? nil : renewed
            case let .select(selected, minutes):
                guard management?.permitsSelection(in: selected.realm) != false,
                      minutes == nil || management?.preferredRealm == nil else { throw KerberosError.managed }
                guard let fresh = tickets.first(where: {
                    $0.cacheName == selected.cacheName && $0.rawPrincipal == selected.rawPrincipal && $0.isValid(at: date)
                }) else { throw Issue.unavailable }
                if let minutes {
                    let previous = tickets.first { $0.isDefault && $0.isValid(at: date) }
                    guard [15, 30, 60].contains(minutes), temporary == nil, !fresh.isDefault,
                          automatic || previous != nil, let expiry = fresh.expires else { throw Issue.unavailable }
                    next.temporary = TemporarySwitch(selected: fresh,
                        expiresAt: min(date.addingTimeInterval(Double(minutes * 60)), expiry),
                        previous: previous)
                } else {
                    next.temporary = nil
                    next.preferred = management?.preferredRealm ?? fresh.realm
                }
                target = fresh.isDefault ? nil : fresh
            case .maintain, .endTemporary:
                var plan = next.plan(tickets, at: date)
                var restore: Credential?
                if let temporary, request == .endTemporary || temporary.expiresAt <= date || plan == .temporaryUnavailable {
                    next.temporary = nil
                    if !automatic {
                        restore = temporary.previousDefault(in: tickets, at: date)
                        if restore == nil && tickets.contains(where: { $0.isDefault && $0.cacheName == temporary.cacheName }) {
                            result.session = next
                            throw Issue.previousUnavailable
                        }
                        // A failed manual restore must remain due. A later check must never re-apply the override.
                        if restore != nil {
                            result.session.temporary = temporary.due(at: date)
                        }
                    } else {
                        result.session = next
                    }
                    plan = next.plan(tickets, at: date)
                }
                switch plan {
                case let .switchToPreferred(ticket), let .switchToTemporary(ticket): target = ticket
                default: target = restore
                }
            }

            if let target {
                guard management?.permitsSelection(in: target.realm) != false else { throw KerberosError.managed }
                result.attempted = true
                result.current = nil
                try setDefault(target)
                let updated = try list()
                guard Credential.isConsistentSnapshot(updated) else { throw KerberosError.invalidSnapshot }
                result.current = updated
                guard target.isConfirmedDefault(in: updated, at: now()) else { throw KerberosError.notConfirmed }
                if case .launchRenewed(_, let expiry) = request,
                   updated.first(where: \.isDefault)?.expires != expiry {
                    throw KerberosError.notConfirmed
                }
            }
            result.session = next
        } catch let error as KerberosError {
            result.issue = .kerberos(error)
        } catch let issue as Issue {
            result.issue = issue
        } catch {
            result.issue = .kerberos(result.attempted ? .notConfirmed : .readFailed)
        }
        return result
    }

    public func plan(_ tickets: [Credential], at date: Date) -> SwitchPlan {
        SwitchPlan.evaluate(tickets, preferredRealm: preferred, autoSwitch: automatic, temporary: temporary, now: date)
    }

    /// Signature verification may suspend for a long time. Always observe the default
    /// after that work, including when a renewal already verified the ticket once.
    @MainActor
    public func verifiedLaunchURL(bundleID: String, ticket: Credential, renewedUntil: Date?,
                                  verify: () async throws -> URL,
                                  observe: () async -> Result,
                                  now: () -> Date = Date.init) async throws -> URL {
        try checkApplication(bundleID, realm: ticket.realm)
        let url = try await verify()
        let final = await observe()
        if let issue = final.issue { throw issue }
        let date = now()
        guard !readOnly, final.session == self,
              management?.permitsSelection(in: ticket.realm) != false,
              preferred?.caseInsensitiveCompare(ticket.realm) == .orderedSame,
              temporary.map({ $0.expiresAt > date }) ?? true,
              let current = final.current, ticket.isConfirmedDefault(in: current, at: date),
              let active = current.first(where: \.isDefault)
        else { throw KerberosError.notConfirmed }
        try checkApplication(bundleID, realm: active.realm)
        if let renewedUntil {
            guard management?.permitsRenewal(in: ticket.realm) != false, temporary == nil,
                  active.expires == renewedUntil
            else { throw KerberosError.notConfirmed }
        }
        return url
    }

    private func checkApplication(_ bundleID: String?, realm: String? = nil) throws {
        guard let management, management.allowedApplications != nil else { return }
        guard let bundleID, let preferred,
              management.permitsApplication(bundleID: bundleID, realm: preferred),
              management.permitsApplication(bundleID: bundleID, realm: realm ?? preferred) else {
            throw KerberosError.managed
        }
    }

    private func launchTarget(in tickets: [Credential], at date: Date) throws -> Credential? {
        guard let preferred, !preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw KerberosError.invalidRealm }
        // A pending restore must run separately, never as a side effect of a launch.
        if let temporary, temporary.expiresAt <= date { throw Issue.temporaryConflict }
        switch SwitchPlan.evaluate(tickets, preferredRealm: preferred, autoSwitch: true, temporary: temporary, now: date) {
        case .idle: throw KerberosError.invalidRealm
        case .noTickets, .preferredMissing: throw KerberosError.preferredMissing
        case .preferredExpired: throw KerberosError.preferredExpired
        case .preferredAmbiguous: throw KerberosError.ambiguousRealm
        case .preferredActive: return nil
        case .temporaryUnavailable, .switchToTemporary: throw Issue.temporaryConflict
        case .temporaryActive:
            guard tickets.first(where: \.isDefault)?.realm.caseInsensitiveCompare(preferred) == .orderedSame
            else { throw Issue.temporaryConflict }
            return nil
        case .switchToPreferred(let target): return target
        }
    }
}
