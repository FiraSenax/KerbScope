import Foundation

/// Transient input from User Configuration only. No import identifiers leave the comparison.
struct PlatformTicketImport: Decodable {
    let importSuccessful, exchangeRequired, failedToConnect: Bool?
    let ticketKeyPath, realm, cacheName, upn: String?

    private enum CodingKeys: CodingKey {
        case importSuccessful, exchangeRequired, failedToConnect, ticketKeyPath, realm, cacheName, upn
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        importSuccessful = try fields.decodeIfPresent(Bool.self, forKey: .importSuccessful)
        exchangeRequired = try fields.decodeIfPresent(Bool.self, forKey: .exchangeRequired)
        failedToConnect = try fields.decodeIfPresent(Bool.self, forKey: .failedToConnect)
        ticketKeyPath = try? fields.decode(String.self, forKey: .ticketKeyPath)
        realm = try? fields.decode(String.self, forKey: .realm)
        cacheName = try? fields.decode(String.self, forKey: .cacheName)
        // An omitted UPN is optional. A malformed one must never waive the principal check.
        upn = fields.contains(.upn) ? (try? fields.decode(String.self, forKey: .upn)) ?? "" : nil
    }

    fileprivate var apiCache: String? {
        guard let cacheName else { return nil }
        let name = cacheName.hasPrefix("API:") ? cacheName : "API:" + cacheName
        return TicketRenewal.supports(name) ? name.uppercased() : nil
    }
}

/// A successful Platform SSO import is a historical observation. A separate, fresh
/// cache list establishes current availability. Neither establishes client sign-in.
public struct PlatformTicketMapping: Equatable, Sendable {
    public enum ImportResult: String, Sendable {
        case imported = "Imported", failed = "Import failed", notReported = "Not reported"
        case unreliable = "Unconfirmed"
    }
    public enum CacheState: String, Sendable {
        case valid = "Valid", expired = "Expired", unmatched = "No match"
        case ambiguous = "Ambiguous", unavailable = "Unavailable"
    }
    public enum Source: String, Sendable {
        case cloud = "Entra cloud", onPrem = "On-premises AD", unmapped = "Unmapped"
        case none = "No default", unavailable = "Unavailable"
    }
    public struct Status: Equatable, Sendable {
        public let result: ImportResult
        public let cache: CacheState
    }

    public let cloud, onPrem: Status
    public let defaultSource: Source
    public let unmappedCount: Int?
    public let unclassifiedImports: Int

    init(imports: [PlatformTicketImport], tickets: [Credential]?, at date: Date, trusted: Bool) {
        let caches = tickets.flatMap { Credential.isConsistentSnapshot($0) ? $0 : nil }
        let missing: CacheState = caches == nil ? .unavailable : .unmatched
        let conflict: CacheState = caches == nil ? .unavailable : .ambiguous
        var current: Source = caches == nil ? .unavailable :
            (caches?.contains(where: \.isDefault) == true ? .unmapped : .none)
        var matched = 0

        func check(_ key: String, source: Source) -> Status {
            let rows = imports.filter { $0.ticketKeyPath == key }
            guard let row = rows.first else { return Status(result: .notReported, cache: missing) }
            guard trusted else { return Status(result: .unreliable, cache: missing) }
            guard rows.count == 1 else { return Status(result: .unreliable, cache: conflict) }
            if row.importSuccessful == false || (row.importSuccessful == nil && row.failedToConnect == true) {
                return Status(result: .failed, cache: missing)
            }
            guard row.importSuccessful == true, row.failedToConnect != true else {
                return Status(result: .unreliable, cache: missing)
            }
            if let realm = row.realm, (!EnvironmentChecks.validRealm(realm) ||
                (realm.uppercased() == "KERBEROS.MICROSOFTONLINE.COM") != (source == .cloud)) {
                return Status(result: .unreliable, cache: conflict)
            }
            guard let id = row.apiCache, let realm = row.realm else {
                return Status(result: .imported, cache: missing)
            }
            // A second claim to this UUID, even from an unknown mapping, rules out attribution.
            guard imports.lazy.filter({ $0.apiCache == id }).count == 1 else {
                return Status(result: .unreliable, cache: conflict)
            }
            guard let caches else { return Status(result: .imported, cache: .unavailable) }
            let candidates = caches.filter { TicketRenewal.supports($0.cacheName) && $0.cacheName.uppercased() == id }
            guard let ticket = candidates.first else { return Status(result: .imported, cache: .unmatched) }
            guard candidates.count == 1, realm.utf8.elementsEqual(ticket.realm.utf8),
                  row.upn.map({ $0.utf8.elementsEqual(ticket.rawPrincipal.utf8) ||
                                $0.utf8.elementsEqual(ticket.principal.utf8) }) ?? true else {
                return Status(result: .imported, cache: .ambiguous)
            }
            if ticket.isDefault { current = source }
            matched += 1
            return Status(result: .imported, cache: ticket.isValid(at: date) ? .valid : .expired)
        }

        cloud = check("tgt_cloud", source: .cloud)
        onPrem = check("tgt_ad", source: .onPrem)
        defaultSource = current
        unmappedCount = caches.map { $0.count - matched }
        unclassifiedImports = trusted ? imports.filter {
            $0.ticketKeyPath != "tgt_cloud" && $0.ticketKeyPath != "tgt_ad"
        }.count : imports.count
    }
}
