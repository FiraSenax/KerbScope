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
}

public enum KerberosError: Error, LocalizedError {
    case commandFailed(String, Int32, String)
    case badOutput(String)
    case ambiguousRealm(String)

    public var errorDescription: String? {
        switch self {
        case let .commandFailed(cmd, code, err): return "\(cmd) failed (\(code)): \(err)"
        case let .badOutput(msg): return "Unexpected klist output: \(msg)"
        case let .ambiguousRealm(realm): return "Several valid tickets match \(realm). Choose one in KerbSwitch."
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
        f.timeZone = .current
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    public static func parse(_ text: String) throws -> [Credential] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        guard let data = sanitize(trimmed).data(using: .utf8),
              let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { throw KerberosError.badOutput(String(trimmed.prefix(200))) }

        return arr.compactMap { d in
            guard let name = d["Name"] as? String, let cache = d["Cache name"] as? String else { return nil }
            let exp = (d["Expires"] as? String).flatMap { dateFormatter.date(from: $0) }
            return Credential(
                rawPrincipal: name,
                cacheName: cache,
                isDefault: (d["Default Cache"] as? String) == "yes",
                isExpired: (d["Expired"] as? String) == "yes",
                expires: exp
            )
        }
    }
}

public enum Kerberos {
    @discardableResult
    static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let so = String(decoding: o, as: UTF8.self)
        let se = String(decoding: e, as: UTF8.self)
        // klist exits 1 when there are no tickets; treat empty output as "none".
        if p.terminationStatus != 0 {
            if path.hasSuffix("klist"), p.terminationStatus == 1,
               so.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
            throw KerberosError.commandFailed((path as NSString).lastPathComponent, p.terminationStatus, se)
        }
        return so
    }

    /// All credential caches, default first.
    public static func list() throws -> [Credential] {
        let creds = try KlistParser.parse(run("/usr/bin/klist", ["--list-all", "--json"]))
        return creds.sorted { $0.isDefault && !$1.isDefault }
    }

    /// Make the given credential cache the default one.
    public static func setDefault(_ c: Credential) throws {
        try run("/usr/bin/kswitch", ["--cache=\(c.cacheName)"])
    }

    /// Switch only when a single valid credential for `realm` is available.
    /// Returns the credential that was switched to, or nil if nothing changed.
    @discardableResult
    public static func ensureDefault(realm: String) throws -> Credential? {
        let plan = SwitchPlan.evaluate(try list(), preferredRealm: realm, autoSwitch: true,
                                       temporary: nil, now: Date())
        if plan == .preferredAmbiguous { throw KerberosError.ambiguousRealm(realm) }
        guard case let .switchToPreferred(target) = plan else { return nil }
        try setDefault(target)
        return target
    }
}
