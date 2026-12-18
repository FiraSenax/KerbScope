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

    /// Only fixed explanations may leave the matching step, including in the validation report.
    public enum Reason: String, Sendable {
        case noImport = "No import was reported for this source."
        case unverifiedExtension = "The SSO report does not confirm the Entra extension."
        case duplicateSource = "Multiple imports claim this source."
        case connectionFailed = "The SSO extension reported a connection failure."
        case importFailed = "The SSO extension reported an unsuccessful import."
        case missingResult = "The import result is missing."
        case conflictingResult = "The report shows both import success and connection failure."
        case invalidRealm = "The reported realm is invalid."
        case sourceConflict = "The realm conflicts with the reported ticket source."
        case missingRealm = "The import lacks a usable realm."
        case invalidCacheID = "The import lacks a usable cache ID."
        case duplicateClaim = "Multiple imports claim the same cache."
        case cacheListUnavailable = "The local cache list is unavailable."
        case inconsistentCacheList = "The local cache list is inconsistent."
        case cacheMissing = "The imported cache is absent from the local list."
        case duplicateCache = "Multiple local caches match the imported ID."
        case realmMismatch = "The import and local cache report different realms."
        case principalMismatch = "The reported account does not match the local cache."
        case unmatchedDefault = "No verified import matches the default cache."
        case emptyList = "The local cache list is empty."
        case noDefault = "The local cache list has no selected default."
    }

    public struct Status: Equatable, Sendable {
        public let result: ImportResult
        public let cache: CacheState
        public let reason: Reason?

        init(result: ImportResult, cache: CacheState, reason: Reason? = nil) {
            self.result = result
            self.cache = cache
            self.reason = reason
        }
    }

    public let cloud, onPrem: Status
    public let defaultSource: Source
    public let defaultReason: Reason?
    public let unmappedCount: Int?
    public let unclassifiedImports: Int

    init(imports: [PlatformTicketImport], tickets: [Credential]?, at date: Date, trusted: Bool) {
        let caches = tickets.flatMap { Credential.isConsistentSnapshot($0) ? $0 : nil }
        let listFailure: Reason = tickets == nil ? .cacheListUnavailable : .inconsistentCacheList
        let missing: CacheState = caches == nil ? .unavailable : .unmatched
        let conflict: CacheState = caches == nil ? .unavailable : .ambiguous
        var current: Source = caches == nil ? .unavailable :
            (caches?.contains(where: \.isDefault) == true ? .unmapped : .none)
        var matched = 0

        func check(_ key: String, source: Source) -> Status {
            let rows = imports.filter { $0.ticketKeyPath == key }
            guard let row = rows.first else { return Status(result: .notReported, cache: missing, reason: .noImport) }
            guard trusted else { return Status(result: .unreliable, cache: missing, reason: .unverifiedExtension) }
            guard rows.count == 1 else { return Status(result: .unreliable, cache: conflict, reason: .duplicateSource) }
            if row.importSuccessful == false || (row.importSuccessful == nil && row.failedToConnect == true) {
                return Status(result: .failed, cache: missing,
                              reason: row.failedToConnect == true ? .connectionFailed : .importFailed)
            }
            guard row.importSuccessful == true, row.failedToConnect != true else {
                return Status(result: .unreliable, cache: missing,
                              reason: row.importSuccessful == nil ? .missingResult : .conflictingResult)
            }
            guard let realm = row.realm else { return Status(result: .imported, cache: missing, reason: .missingRealm) }
            guard EnvironmentChecks.validRealm(realm) else {
                return Status(result: .unreliable, cache: conflict, reason: .invalidRealm)
            }
            guard (realm.uppercased() == "KERBEROS.MICROSOFTONLINE.COM") == (source == .cloud) else {
                return Status(result: .unreliable, cache: conflict, reason: .sourceConflict)
            }
            guard let id = row.apiCache else { return Status(result: .imported, cache: missing, reason: .invalidCacheID) }
            // A second claim to this UUID, even from an unknown mapping, rules out attribution.
            guard imports.lazy.filter({ $0.apiCache == id }).count == 1 else {
                return Status(result: .unreliable, cache: conflict, reason: .duplicateClaim)
            }
            guard let caches else { return Status(result: .imported, cache: .unavailable, reason: listFailure) }
            let candidates = caches.filter { TicketRenewal.supports($0.cacheName) && $0.cacheName.uppercased() == id }
            guard let ticket = candidates.first else {
                return Status(result: .imported, cache: .unmatched, reason: .cacheMissing)
            }
            guard candidates.count == 1 else {
                return Status(result: .imported, cache: .ambiguous, reason: .duplicateCache)
            }
            guard realm.utf8.elementsEqual(ticket.realm.utf8) else {
                return Status(result: .imported, cache: .ambiguous, reason: .realmMismatch)
            }
            if let upn = row.upn, !upn.utf8.elementsEqual(ticket.rawPrincipal.utf8),
               !upn.utf8.elementsEqual(ticket.principal.utf8) {
                return Status(result: .imported, cache: .ambiguous, reason: .principalMismatch)
            }
            if ticket.isDefault { current = source }
            matched += 1
            return Status(result: .imported, cache: ticket.isValid(at: date) ? .valid : .expired)
        }

        cloud = check("tgt_cloud", source: .cloud)
        onPrem = check("tgt_ad", source: .onPrem)
        defaultSource = current
        switch current {
        case .cloud, .onPrem: defaultReason = nil
        case .unmapped: defaultReason = trusted ? .unmatchedDefault : .unverifiedExtension
        case .none: defaultReason = caches?.isEmpty == true ? .emptyList : .noDefault
        case .unavailable: defaultReason = listFailure
        }
        unmappedCount = caches.map { $0.count - matched }
        unclassifiedImports = trusted ? imports.filter {
            $0.ticketKeyPath != "tgt_cloud" && $0.ticketKeyPath != "tgt_ad"
        }.count : imports.count
    }
}
