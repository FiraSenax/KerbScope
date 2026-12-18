import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct PasswordReviewTests {
    private let marker = Date(timeIntervalSince1970: 1_767_225_600)
    private let id = "00000000-0000-4000-8000-000000000011"
    private let fixture = """
    Device Configuration:
    {"registrationCompleted":true,"extensionIdentifier":"com.microsoft.CompanyPortalMac.ssoextension",
     "teamIdentifier":"UBF8T346G9","loginType":"POLoginTypeUserSecureEnclaveKey (2)"}
    Login Configuration: {}
    User Configuration:
    {"state":"POUserStateNormal (0)","uniqueIdentifier":"private-account",
     "lastLoginDate":"2025-12-31T23:10:00Z","_sepKeyData":"private-key",
     "kerberosStatus":[{"ticketKeyPath":"tgt_ad","realm":"CORP.EXAMPLE",
        "cacheName":"00000000-0000-4000-8000-000000000011","upn":"alex@CORP.EXAMPLE",
        "importSuccessful":true,"exchangeRequired":true,"failedToConnect":false}]}
    SSO Tokens:
    Received: 2025-12-31T23:12:00Z
    Expiration: 2026-01-02T18:00:00Z (Not Expired)
    """

    private var later: String {
        fixture.replacingOccurrences(of: "2025-12-31T23:", with: "2026-01-01T00:")
    }

    private func reading(_ text: String, seconds: TimeInterval = 1800) -> PlatformSSOStatus {
        let date = marker.addingTimeInterval(seconds)
        let ticket = Credential(rawPrincipal: "alex@CORP.EXAMPLE", cacheName: "API:" + id,
                                isDefault: true, isExpired: false, expires: marker.addingTimeInterval(60))
        return PlatformSSOStatus.parse(text, now: date, tickets: [ticket])
    }

    private func review(precision: Bool = false) throws -> PasswordReview {
        try #require(PasswordReview(at: marker, minutePrecision: precision, previous: reading(fixture, seconds: -60),
                                    checkedAt: marker.addingTimeInterval(-60), now: marker))
    }

    @Test func detectsLaterLoginReceiptAndLossOfTicketValidity() throws {
        let reference = try review()
        let status = reading(later)
        let change = reference.compare(status, startedAt: marker.addingTimeInterval(1799))
        #expect(change.login == .after)
        #expect(change.receipt == .after)
        #expect(change.changes == ["AD cache · Valid → Expired"])
        #expect(status.ticketMapping?.defaultSource == .onPrem)
        let summary = String(reflecting: (reference, change, status))
        for secret in ["private-account", "private-key", "alex", "CORP.EXAMPLE", id, "tgt_ad"] {
            #expect(!summary.contains(secret))
        }
    }

    @Test func ordinaryTokenRefreshDoesNotImplyAnotherLogin() throws {
        let reference = try review()
        let refresh = fixture.replacingOccurrences(of: "2025-12-31T23:12", with: "2026-01-01T00:12")
        let change = reference.compare(reading(refresh), startedAt: marker)
        #expect(change.login == .before)
        #expect(change.receipt == .after)
        #expect(change.guidance.contains("routine refresh"))
        let old = reference.compare(reading(fixture), startedAt: marker)
        #expect(old.receipt == .before && old.login == .before)
        #expect(old.guidance.contains("predates"))
    }

    @Test func refusesInFlightStaleAndFutureTimesAndAccountsForPickerPrecision() throws {
        let current = reading(later)
        #expect(PasswordReview(at: marker.addingTimeInterval(10), previous: current,
                               checkedAt: marker, now: marker) == nil)
        #expect(PasswordReview(at: marker, previous: current, checkedAt: marker.addingTimeInterval(2),
                               now: marker) == nil)
        let reference = try review(precision: true)
        let pending = reference.compare(current, startedAt: marker.addingTimeInterval(-1))
        #expect(pending.login == .unknown && pending.receipt == .unknown && pending.changes.isEmpty)
        let near = later.replacingOccurrences(of: "00:10:00", with: "00:00:59")
            .replacingOccurrences(of: "00:12:00", with: "00:01:00")
        let comparison = reference.compare(reading(near), startedAt: marker)
        #expect(comparison.login == .overlap && comparison.receipt == .after)
        let future = later.replacingOccurrences(of: "00:10:00", with: "01:10:00")
            .replacingOccurrences(of: "00:12:00", with: "01:12:00")
        let result = reference.compare(reading(future), startedAt: marker)
        #expect(result.login == .unknown && result.receipt == .unknown)
    }

    @Test func earlierResetRetainsNoInventedBeforeReading() throws {
        let now = marker.addingTimeInterval(1800)
        let reference = try #require(PasswordReview(at: marker, previous: reading(later), checkedAt: now, now: now))
        let result = reference.compare(reading(later), startedAt: now)
        #expect(result.changes.first?.contains("No reading") == true)
        #expect(result.receipt == .after && result.login == .after)
    }

    @Test func fractionalMarkerDoesNotMoveTheReportedSecond() throws {
        let time = marker.addingTimeInterval(0.8)
        let reference = try #require(PasswordReview(at: time, previous: reading(fixture, seconds: -60),
                                                   checkedAt: marker.addingTimeInterval(-60), now: time))
        let sameSecond = later.replacingOccurrences(of: "00:10:00", with: "00:00:00")
            .replacingOccurrences(of: "00:12:00", with: "00:00:01")
        let result = reference.compare(reading(sameSecond), startedAt: time)
        #expect(result.login == .overlap && result.receipt == .after)
    }

    @Test func missingOrMalformedAccountDoesNotSupportAStateComparison() throws {
        for replacement in ["null", "true", #""""#, #"" ""#] {
            let input = fixture.replacingOccurrences(of: #""private-account""#, with: replacement)
            let before = marker.addingTimeInterval(-60)
            let reference = try #require(PasswordReview(at: marker, previous: reading(input, seconds: -60),
                                                       checkedAt: before, now: marker))
            let status = reading(input)
            #expect(status.health == .current)
            let result = reference.compare(status, startedAt: marker)
            #expect(result.changes.count == 1)
            #expect(result.changes.first?.contains("No account identifier") == true)
            #expect(result.receipt == .before)
        }
    }

    @Test func rejectsChangedAccountsExtensionsAndUnreadableReports() throws {
        let reference = try review()
        for input in ["", later.replacingOccurrences(of: "private-account", with: "second-account"),
                      later.replacingOccurrences(of: "UBF8T346G9", with: "other-team"),
                      later.replacingOccurrences(of: "com.microsoft.CompanyPortalMac.ssoextension", with: "unknown")] {
            let other = reading(input)
            let result = reference.compare(other, startedAt: marker)
            #expect(result.changes.isEmpty && result.login == .unknown && result.receipt == .unknown)
            var history = PlatformSSOHistory()
            history.record(other, after: reading(fixture), at: marker)
            #expect(history.entries.last?.receipt == .unavailable)
        }
    }

    @Test func registrationLossAndImportFailureRemainVisible() throws {
        let reference = try review()
        let broken = later.replacingOccurrences(of: "true", with: "false")
        let result = reference.compare(reading(broken), startedAt: marker)
        #expect(result.login == .unknown && result.receipt == .unknown)
        #expect(result.changes.contains("Registration · Confirmed → Incomplete"))
        #expect(result.changes.contains("AD import · Imported → Import failed"))
        #expect(result.changes.contains("Default source · On-premises AD → Unmapped"))
    }

    @Test func acceptsOnlyDocumentedEventNamesAndDistinguishesSync() throws {
        #expect(PasswordSignal(rawValue: "com.apple.KerberosPlugin.ADPasswordChanged") == .change)
        #expect(PasswordSignal(rawValue: "com.apple.KerberosExtension.passwordChangedWithPasswordSync") == .changeAndSync)
        #expect(PasswordSignal(rawValue: "com.apple.KerberosPlugin.LocalPasswordSynced") == .sync)
        #expect(PasswordSignal(rawValue: "com.apple.KerberosPlugin.ADPasswordChanged.extra") == nil)
        #expect(PasswordSignal(rawValue: "com.apple.KerberosExtension.gotNewCredential") == nil)
        let sync = try #require(PasswordReview(at: marker, signal: .sync, previous: reading(fixture),
                                              checkedAt: marker, now: marker))
        #expect(sync.signal?.description == "Local password sync")
    }

    @Test func otherProvidersAndConfiguredMappingsCannotClaimAnADCache() {
        let foreign = fixture.replacingOccurrences(of: "com.microsoft.CompanyPortalMac.ssoextension", with: "unknown")
        let configOnly = fixture.replacingOccurrences(of: "kerberosStatus", with: "kerberosTicketMappings")
        let conflict = fixture.replacingOccurrences(of: "UBF8T346G9", with: "another-team")
        for input in [foreign, configOnly, conflict] {
            #expect(reading(input).ticketMapping?.defaultSource == .unmapped)
        }
        #expect(PlatformSSOStatus.parse(fixture, now: marker).ticketMapping?.onPrem.cache == .unavailable)
    }
}
