import Foundation

/// One Kerberos credential cache as reported by `klist --list-all --json`.
public struct Credential: Equatable, Sendable {
    /// Principal exactly as Heimdal prints it (may contain `\@` escapes).
    public let rawPrincipal: String
    /// Cache identifier, e.g. `API:6A27...`.
    public let cacheName: String
    public let isDefault: Bool
    public let isExpired: Bool
    public let expires: Date?

    public init(rawPrincipal: String, cacheName: String, isDefault: Bool, isExpired: Bool, expires: Date?) {
        self.rawPrincipal = rawPrincipal
        self.cacheName = cacheName
        self.isDefault = isDefault
        self.isExpired = isExpired
        self.expires = expires
    }

    /// Principal with escapes removed, for display.
    public var principal: String { rawPrincipal.replacingOccurrences(of: "\\@", with: "@") }

    /// Realm part (after the last unescaped `@`).
    public var realm: String {
        guard let r = rawPrincipal.range(of: "@", options: .backwards) else { return "" }
        return String(rawPrincipal[r.upperBound...])
    }

    /// User part (before the realm), unescaped.
    public var user: String {
        guard let r = rawPrincipal.range(of: "@", options: .backwards) else { return principal }
        return String(rawPrincipal[..<r.lowerBound]).replacingOccurrences(of: "\\@", with: "@")
    }

    /// Dropping even one incomplete entry could make an ambiguous choice look unique.
    /// No default is allowed so a user can explicitly select a cache.
    public static func isConsistentSnapshot(_ tickets: [Credential]) -> Bool {
        var seen = Set<String>()
        var hasDefault = false
        for ticket in tickets {
            guard ticket.expires != nil, ticket.hasIdentity,
                  seen.insert(ticket.cacheName).inserted else { return false }
            if ticket.isDefault {
                guard !hasDefault else { return false }
                hasDefault = true
            }
        }
        return true
    }

    var hasIdentity: Bool {
        guard !cacheName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              cacheName.rangeOfCharacter(from: .controlCharacters) == nil,
              rawPrincipal.rangeOfCharacter(from: .controlCharacters) == nil,
              !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !realm.isEmpty, realm.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let separator = rawPrincipal.lastIndex(of: "@") else { return false }
        // An escaped @ in a user name is not a realm separator.
        return rawPrincipal[..<separator].reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2)
    }
}

/// These messages are also used by the CLI and the menu bar. Keep all process
/// output, principals, realms and cache identifiers out of the error itself.
public enum KerberosError: Error, LocalizedError, Equatable, Sendable {
    case readFailed, switchFailed, renewalFailed, timedOut, outputTooLarge, invalidSnapshot, managed
    case invalidRealm, noTickets, preferredMissing, preferredExpired, ambiguousRealm, notConfirmed

    public var errorDescription: String? {
        switch self {
        case .readFailed: return "Could not read the Kerberos ticket list."
        case .managed: return "Managed settings prevent this change. Check Settings → Management."
        case .switchFailed: return "Could not switch the default ticket."
        case .renewalFailed: return "macOS could not renew the Kerberos ticket."
        case .timedOut: return "Kerberos did not respond in time. Check the current default."
        case .outputTooLarge: return "Kerberos returned too much data to verify the result."
        case .invalidSnapshot: return "The ticket list is incomplete or inconsistent. Check Ticket Viewer."
        case .invalidRealm: return "Choose a realm first."
        case .noTickets: return "No Kerberos tickets are available."
        case .preferredMissing: return "No ticket matches the requested realm."
        case .preferredExpired: return "Tickets for the requested realm have expired."
        case .ambiguousRealm: return "Several valid tickets match. Choose one in KerbScope."
        case .notConfirmed: return "Could not verify the selected ticket as the default."
        }
    }
}

public enum KlistParser {
    /// Heimdal's klist emits invalid JSON escapes such as `\@`. Double every
    /// backslash that does not start a valid JSON escape sequence.
    static func sanitize(_ s: String) -> String {
        let valid: Set<Character> = ["\"", "\\", "/", "b", "f", "n", "r", "t", "u"]
        var out = ""
        out.reserveCapacity(s.count)
        var it = Array(s)
        var i = 0
        while i < it.count {
            let c = it[i]
            if c == "\\" {
                if i + 1 < it.count, valid.contains(it[i + 1]) {
                    out.append(c); out.append(it[i + 1]); i += 2; continue
                }
                out.append("\\\\"); i += 1; continue
            }
            out.append(c); i += 1
        }
        it.removeAll()
        return out
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.isLenient = false
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    static func date(_ timestamp: String) -> Date? {
        guard timestamp.utf8.count == 14, let value = dateFormatter.date(from: timestamp),
              dateFormatter.string(from: value) == timestamp else { return nil }
        return value
    }

    public static func parse(_ text: String) throws -> [Credential] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        let data = Data(sanitize(trimmed).utf8)
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { throw KerberosError.invalidSnapshot }

        let tickets = try arr.map { d in
            guard let name = d["Name"] as? String, let cache = d["Cache name"] as? String,
                  let active = d["Default Cache"] as? String, active == "yes" || active == "no",
                  let expired = d["Expired"] as? String, expired == "yes" || expired == "no",
                  let timestamp = d["Expires"] as? String, let exp = date(timestamp)
            else { throw KerberosError.invalidSnapshot }
            return Credential(
                rawPrincipal: name,
                cacheName: cache,
                isDefault: active == "yes",
                isExpired: expired == "yes",
                expires: exp
            )
        }
        guard Credential.isConsistentSnapshot(tickets) else { throw KerberosError.invalidSnapshot }
        return tickets
    }
}

public enum Kerberos {
    /// All credential caches, default first.
    public static func list() throws -> [Credential] {
        let output = try KerberosCommand.list.run()
        let creds = try KlistParser.parse(output)
        return creds.sorted { $0.isDefault && !$1.isDefault }
    }

    /// Make the given credential cache the default one.
    public static func setDefault(_ c: Credential) throws {
        guard c.hasIdentity, c.isValid(at: Date()) else { throw KerberosError.invalidSnapshot }
        guard ManagedPolicy.current.permitsSelection(in: c.realm) else { throw KerberosError.managed }
        _ = try KerberosCommand.select(c.cacheName).run()
    }

    /// A nil result means the requested realm already has a valid default.
    @discardableResult
    public static func ensureDefault(realm: String) throws -> Credential? {
        try ensureDefault(realm: realm, list: list, setDefault: setDefault, now: Date.init)
    }

    static func ensureDefault(realm: String, list: () throws -> [Credential],
                              setDefault: (Credential) throws -> Void, now: () -> Date) throws -> Credential? {
        guard !realm.isEmpty, realm.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw KerberosError.invalidRealm
        }
        let tickets = try list()
        guard Credential.isConsistentSnapshot(tickets) else { throw KerberosError.invalidSnapshot }
        switch SwitchPlan.evaluate(tickets, preferredRealm: realm, autoSwitch: true, temporary: nil, now: now()) {
        case .noTickets: throw KerberosError.noTickets
        case .preferredMissing: throw KerberosError.preferredMissing
        case .preferredExpired: throw KerberosError.preferredExpired
        case .preferredAmbiguous: throw KerberosError.ambiguousRealm
        case .preferredActive: return nil
        case .switchToPreferred(let target):
            try setDefault(target)
            guard try target.isConfirmedDefault(in: list(), at: now()) else { throw KerberosError.notConfirmed }
            return target
        default: throw KerberosError.notConfirmed
        }
    }
}
