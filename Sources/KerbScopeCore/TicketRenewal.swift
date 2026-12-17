import Foundation

/// A renewal must stay bound to the exact ticket the user approved.
/// The service-ticket list is read only for the local TGT flags and never retained.
public enum TicketRenewal {
    public enum Outcome: Equatable, Sendable {
        case renewed(Date), notRenewable, unavailable, blocked, failed, unconfirmed
    }

    static func supports(_ name: String) -> Bool {
        guard name.utf8.count == 40, name.hasPrefix("API:"),
              let id = UUID(uuidString: String(name.dropFirst(4))) else { return false }
        return "API:" + id.uuidString == name.uppercased()
    }

    public static func eligible(_ ticket: Credential, at date: Date) -> Bool {
        ticket.isDefault && supportsRenewal(ticket, at: date)
    }

    static func supportsRenewal(_ ticket: Credential, at date: Date) -> Bool {
        ticket.isValid(at: date) && ticket.hasIdentity &&
            supports(ticket.cacheName) && EnvironmentChecks.validRealm(ticket.realm)
    }

    public static func renew(_ ticket: Credential, launch: TicketSession.LaunchRenewal? = nil,
                             policy: ManagedPolicy, mayChange: () -> Bool) -> Outcome {
        run(ticket, launch: launch, list: Kerberos.list,
            details: { try KerberosCommand.flags($0).run() },
            renew: { _ = try KerberosCommand.renew($0).run() },
            allowed: {
                mayChange() && policy == ManagedPolicy.current && policy.allowsNetwork &&
                    policy.permitsSelection(in: ticket.realm)
            }, now: Date.init)
    }

    static func run(_ selected: Credential, launch: TicketSession.LaunchRenewal? = nil,
                    list: () throws -> [Credential],
                    details: (String) throws -> String, renew: (String) throws -> Void,
                    allowed: () -> Bool, now: () -> Date) -> Outcome {
        guard allowed() else { return .blocked }
        guard supportsRenewal(selected, at: now()), let oldExpiry = selected.expires,
              launch.map({ $0.ticket == selected }) ?? selected.isDefault else { return .unavailable }
        func target(in tickets: [Credential]) -> Credential? {
            if let launch { return launch.match(in: tickets, at: now()) }
            guard Credential.isConsistentSnapshot(tickets) else { return nil }
            return tickets.first(where: \.isDefault)
        }
        do {
            guard try target(in: list()) == selected else { return .unavailable }
            let report = try details(selected.cacheName)
            guard let renewable = renewableTGT(report, for: selected, now: now()) else { return .unavailable }
            guard renewable else { return .notRenewable }
            // Metadata inspection can take time. Recheck the selection before changing the cache.
            guard try target(in: list()) == selected, selected.isValid(at: now()) else { return .unavailable }
        } catch { return .unavailable }

        guard allowed() else { return .blocked }
        do { try renew(selected.cacheName) }
        catch KerberosError.timedOut { return .unconfirmed }
        catch { return .failed }

        guard let updated = try? target(in: list()), updated.cacheName == selected.cacheName,
              updated.rawPrincipal == selected.rawPrincipal, updated.isValid(at: now()),
              let expiry = updated.expires, expiry > oldExpiry else { return .unconfirmed }
        return .renewed(expiry)
    }

    private struct Report: Decodable {
        struct Entry: Decodable {
            let principal: String
            let flags: String
            let issued: String
            let expires: String
            enum CodingKeys: String, CodingKey {
                case principal = "Principal", flags = "Flags", issued = "Issued", expires = "Expires"
            }
        }
        let version: Int
        let cache: String
        let principal: String
        let tickets: [Entry]
    }

    private static func renewableTGT(_ text: String, for ticket: Credential, now: Date) -> Bool? {
        let data = Data(KlistParser.sanitize(text).utf8)
        guard let report = try? JSONDecoder().decode(Report.self, from: data),
              report.version == 1, report.cache == ticket.cacheName,
              report.principal == ticket.rawPrincipal else { return nil }
        let target = "krbtgt/\(ticket.realm)@\(ticket.realm)"
        let matches = report.tickets.filter { $0.principal == target }
        guard matches.count == 1, let tgt = matches.first,
              let issued = KlistParser.date(tgt.issued), issued <= now,
              let expiry = KlistParser.date(tgt.expires), expiry == ticket.expires, expiry > now,
              tgt.flags.allSatisfy({ "FfPpDdRIiAH".contains($0) }),
              !tgt.flags.contains("i") else { return nil }
        return tgt.flags.contains("R")
    }
}
