import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct PlatformTicketMappingTests {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)
    private let cloudID = "00000000-0000-4000-8000-0000000000AA"
    private let adID = "00000000-0000-4000-8000-0000000000BB"
    private let cloudRealm = "KERBEROS.MICROSOFTONLINE.COM"
    private let adRealm = "INTERNAL.EXAMPLE"
    private var cloudUser: String { #"private\@example.org@"# + cloudRealm }
    private var adUser: String { "fixture@" + adRealm }
    private var cloud: [String: Any] {
        ["ticketKeyPath": "tgt_cloud", "cacheName": cloudID, "realm": cloudRealm, "upn": cloudUser,
         "exchangeRequired": false, "importSuccessful": true, "failedToConnect": false]
    }
    private var ad: [String: Any] {
        ["ticketKeyPath": "tgt_ad", "cacheName": adID, "realm": adRealm, "upn": adUser,
         "exchangeRequired": true, "importSuccessful": true, "failedToConnect": false]
    }

    private func cache(_ id: String, _ account: String, selected: Bool = false,
                       expired: Bool = false, lifetime: TimeInterval = 1800) -> Credential {
        Credential(rawPrincipal: account, cacheName: "API:" + id, isDefault: selected,
                   isExpired: expired, expires: now.addingTimeInterval(lifetime))
    }

    private func map(_ imports: [[String: Any]], _ tickets: [Credential]?,
                     trusted: Bool = true) throws -> PlatformTicketMapping {
        let json = try JSONSerialization.data(withJSONObject: imports)
        let rows = try JSONDecoder().decode([PlatformTicketImport].self, from: json)
        return PlatformTicketMapping(imports: rows, tickets: tickets, at: now, trusted: trusted)
    }

    @Test func matchesBothSourcesAndKeepsOnlyCategoriesAndCounts() throws {
        let unknown = cache("00000000-0000-4000-8000-0000000000CC", "other@" + adRealm)
        let result = try map([ad, cloud], [cache(cloudID.lowercased(), cloudUser), unknown,
                                           cache(adID, adUser, selected: true)])
        #expect(result.cloud == .init(result: .imported, cache: .valid))
        #expect(result.onPrem == .init(result: .imported, cache: .valid))
        #expect(result.defaultSource == .onPrem)
        #expect(result.defaultReason == nil)
        #expect(result.unmappedCount == 1)
        #expect(result.unclassifiedImports == 0)
        let summary = String(reflecting: result)
        for marker in [adRealm, cloudRealm, "private", "fixture", cloudID, adID, "tgt_ad", "2026-01"] {
            #expect(!summary.contains(marker))
        }
    }

    @Test func expirationAndDefaultAreIndependentOfImportSuccess() throws {
        var row = cloud
        row["upn"] = "private@example.org@" + cloudRealm
        row["cacheName"] = "API:" + cloudID
        let result = try map([row, ad], [cache(adID, adUser, expired: true),
                                         cache(cloudID, cloudUser, selected: true, lifetime: 0)])
        #expect(result.defaultSource == .cloud)
        #expect(result.cloud == .init(result: .imported, cache: .expired))
        #expect(result.onPrem.cache == .expired)
        #expect(result.unmappedCount == 0)
        let empty = try map([cloud], [])
        #expect(empty.cloud == .init(result: .imported, cache: .unmatched, reason: .cacheMissing))
        #expect(empty.onPrem.result == .notReported)
        #expect(empty.onPrem.reason == .noImport)
        #expect(empty.defaultSource == .none)
        #expect(empty.defaultReason == .emptyList)
        let unselected = try map([cloud], [cache(cloudID, cloudUser)])
        #expect(unselected.defaultSource == .none)
        #expect(unselected.defaultReason == .noDefault)
        #expect(unselected.cloud.reason == nil)
    }

    @Test func namesAndRealmsAloneCannotEstablishSource() throws {
        let tickets = [cache(adID, adUser, selected: true), cache(cloudID, cloudUser)]
        let empty = try map([], tickets)
        #expect(empty.defaultSource == .unmapped)
        #expect(empty.defaultReason == .unmatchedDefault)
        #expect(empty.unmappedCount == 2)
        var noKey = ad
        noKey["ticketKeyPath"] = "tgt_ad.extra"
        let unknown = try map([noKey, cloud], tickets)
        #expect(unknown.defaultSource == .unmapped)
        #expect(unknown.onPrem.result == .notReported)
        #expect(unknown.unclassifiedImports == 1)
        let untrusted = try map([cloud, ad], tickets, trusted: false)
        #expect(untrusted.defaultSource == .unmapped)
        #expect(untrusted.unclassifiedImports == 2)
        #expect(untrusted.cloud.result == .unreliable)
        #expect(untrusted.cloud.reason == .unverifiedExtension)
        #expect(untrusted.defaultReason == .unverifiedExtension)
        #expect(untrusted.onPrem.result == .unreliable)
        #expect(untrusted.unmappedCount == 2)
    }

    @Test func missingUPNIsAllowedButConflictingOrMalformedValuesCannotMatch() throws {
        let tickets = [cache(adID, adUser, selected: true)]
        var noUPN = ad
        noUPN.removeValue(forKey: "upn")
        #expect(try map([noUPN], tickets).onPrem.cache == .valid)
        let changes: [(String, Any)] = [
            ("realm", "DIFFERENT.EXAMPLE"), ("realm", "INTERNAL.EXAMPLE."), ("realm", 1),
            ("upn", "another@" + adRealm), ("upn", 1), ("upn", NSNull()), ("upn", ""),
            ("cacheName", cloudID), ("cacheName", "FILE:" + adID), ("cacheName", adID + " "),
            ("cacheName", "short"), ("cacheName", ["key": "value"]), ("ticketKeyPath", 13)
        ]
        for (field, value) in changes {
            var row = ad
            row[field] = value
            let result = try map([row], tickets)
            #expect(result.defaultSource == .unmapped)
            #expect(result.unmappedCount == 1)
            #expect(result.onPrem.cache != .valid)
        }
        var wrongSource = cloud
        wrongSource["ticketKeyPath"] = "tgt_ad"
        let result = try map([wrongSource], [cache(cloudID, cloudUser, selected: true)])
        #expect(result.onPrem.result == .unreliable)
        #expect(result.defaultSource == .unmapped)
        #expect(try map([wrongSource], nil).onPrem == .init(result: .unreliable, cache: .unavailable,
                                                           reason: .sourceConflict))
        var adAsCloud = ad
        adAsCloud["ticketKeyPath"] = "tgt_cloud"
        #expect(try map([adAsCloud], tickets).cloud.result == .unreliable)
    }

    @Test func explainsIncompleteOrConflictingEvidenceWithoutExposingValues() throws {
        let selected = cache(adID, adUser, selected: true)
        let cases: [(String, Any?, PlatformTicketMapping.Reason)] = [
            ("realm", nil, .missingRealm), ("realm", "INTERNAL.EXAMPLE.", .invalidRealm),
            ("realm", cloudRealm, .sourceConflict), ("realm", "DIFFERENT.EXAMPLE", .realmMismatch),
            ("cacheName", nil, .invalidCacheID), ("cacheName", "FILE:private", .invalidCacheID),
            ("cacheName", cloudID, .cacheMissing), ("upn", "another@" + adRealm, .principalMismatch),
            ("upn", NSNull(), .principalMismatch)
        ]
        for (field, value, reason) in cases {
            var row = ad
            row[field] = value
            let result = try map([row], [selected])
            #expect(result.onPrem.reason == reason)
            #expect(result.defaultSource == .unmapped)
            #expect(result.unmappedCount == 1)
            let summary = String(reflecting: result) + reason.rawValue
            for secret in [adRealm, cloudRealm, adID, cloudID, "DIFFERENT", "private", "fixture", "another", "@"] {
                #expect(!summary.contains(secret))
            }
        }
    }

    @Test func failedOrUnconfirmedImportCannotClaimAnExistingCache() throws {
        let tickets = [cache(cloudID, cloudUser, selected: true)]
        var row = cloud
        row["importSuccessful"] = false
        let failed = try map([row], tickets)
        #expect(failed.cloud.result == .failed)
        #expect(failed.cloud.reason == .importFailed)
        #expect(failed.defaultSource == .unmapped)
        row.removeValue(forKey: "importSuccessful")
        #expect(try map([row], tickets).cloud.result == .unreliable)
        #expect(try map([row], tickets).cloud.reason == .missingResult)
        row["failedToConnect"] = true
        #expect(try map([row], tickets).cloud.result == .failed)
        #expect(try map([row], tickets).cloud.reason == .connectionFailed)
        row["importSuccessful"] = true
        #expect(try map([row], tickets).cloud.result == .unreliable)
        #expect(try map([row], tickets).cloud.reason == .conflictingResult)
        for flag in ["importSuccessful", "failedToConnect", "exchangeRequired"] {
            var malformed = ad
            malformed[flag] = 1
            #expect(throws: DecodingError.self) { try map([malformed], tickets) }
        }
    }

    @Test func duplicateSourcesAndCacheAliasesAreAmbiguous() throws {
        let tickets = [cache(cloudID, cloudUser, selected: true)]
        var other = ad
        other["cacheName"] = "API:" + cloudID.lowercased()
        var unknown = other
        unknown["ticketKeyPath"] = "unknown"
        let claims: [([[String: Any]], PlatformTicketMapping.Reason)] = [
            ([cloud, cloud], .duplicateSource), ([cloud, other], .duplicateClaim), ([unknown, cloud], .duplicateClaim)
        ]
        for (rows, reason) in claims {
            let result = try map(rows, tickets)
            #expect(result.cloud.cache == .ambiguous)
            #expect(result.cloud.reason == reason)
            #expect(result.defaultSource == .unmapped)
            #expect(result.unmappedCount == 1)
        }
        let aliases = try map([cloud], tickets + [cache(cloudID.lowercased(), cloudUser)])
        #expect(aliases.cloud.cache == .ambiguous)
        #expect(aliases.cloud.reason == .duplicateCache)
        #expect(aliases.defaultSource == .unmapped)
    }

    @Test func unreadableOrInconsistentListIsDifferentFromEmpty() throws {
        let selected = cache(cloudID, cloudUser, selected: true)
        let lists: [[Credential]?] = [nil, [selected, selected], [selected, cache(adID, adUser, selected: true)]]
        for tickets in lists {
            let result = try map([cloud], tickets)
            let reason: PlatformTicketMapping.Reason = tickets == nil ? .cacheListUnavailable : .inconsistentCacheList
            #expect(result.cloud == .init(result: .imported, cache: .unavailable, reason: reason))
            #expect(result.defaultSource == .unavailable)
            #expect(result.defaultReason == reason)
            #expect(result.unmappedCount == nil)
        }
    }
}
