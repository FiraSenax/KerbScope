import Foundation
import Testing
@testable import KerbScopeCore

/// Synthetic reports use identical accounts and caches across providers so only
/// the extension evidence can explain a change in attribution.
@Suite struct ProviderValidationTests {
    private typealias Object = [String: Any]
    private let marker = Date(timeIntervalSince1970: 1_767_225_600)
    private var earlier: Date { marker.addingTimeInterval(-60) }
    private var now: Date { marker.addingTimeInterval(600) }
    private let entra = #""extensionIdentifier":"com.microsoft.CompanyPortalMac.ssoextension","teamIdentifier":"UBF8T346G9""#
    private let okta = #""extensionIdentifier":"com.okta.mobile.auth-service-extension","teamIdentifier":"B7F62B65BN""#
    private let omnissa = #""extensionIdentifier":"com.ws1.hub.mac.SSOExtension","teamIdentifier":"S2ZMFGQM93""#

    private let cloud = Credential(rawPrincipal: "sample@KERBEROS.MICROSOFTONLINE.COM",
                                   cacheName: "API:00000000-0000-4000-8000-000000000081",
                                   isDefault: true, isExpired: false, expires: .distantFuture)
    private let ad = Credential(rawPrincipal: "sample@LAB.EXAMPLE",
                                cacheName: "API:00000000-0000-4000-8000-000000000082",
                                isDefault: false, isExpired: false, expires: .distantFuture)

    private func fixture(_ fields: String, after: Bool = false) -> String {
        let time = after ? "2026-01-01T00:02:00Z" : "2025-12-31T23:40:00Z"
        return """
        Device Configuration: {"registrationCompleted":true,"loginType":"POLoginTypePassword (1)"}
        Login Configuration: {\(fields)}
        User Configuration:
        {"state":"POUserStateNormal (0)","uniqueIdentifier":"synthetic-account","lastLoginDate":"\(time)",
         "kerberosStatus":[
          {"ticketKeyPath":"tgt_cloud","importSuccessful":true,"realm":"\(cloud.realm)","cacheName":"\(cloud.cacheName)"},
          {"ticketKeyPath":"tgt_ad","importSuccessful":true,"realm":"\(ad.realm)","cacheName":"\(ad.cacheName)"}]}
        SSO Tokens:
        Received: \(time)
        Expiration: 2026-01-02T18:00:00Z (Not Expired)
        """
    }

    private func report(from fields: String, to input: String) throws -> Object {
        let previous = PlatformSSOStatus.parse(fixture(fields), now: earlier, tickets: [cloud, ad])
        let review = try #require(PasswordReview(at: marker, previous: previous, checkedAt: earlier, now: now))
        let current = PlatformSSOStatus.parse(input, now: now, tickets: [cloud, ad])
        let bundle = try SupportBundle.validation(timeline: DiagnosticTimeline(), status: current,
                                                  review: review, startedAt: now, policy: ManagedPolicy { _ in nil })
        for value in ["CompanyPortalMac", "com.okta", "com.ws1", "UBF8T346G9", "B7F62B65BN", "S2ZMFGQM93",
                      "Microsoft Entra", "Okta Verify", "Omnissa Workspace ONE", "synthetic-", "sample@",
                      "LAB.EXAMPLE", "MICROSOFTONLINE", "00000000-0000", "2025-", "2026-"] {
            #expect(!bundle.preview.contains(value))
        }
        let document = try #require(JSONSerialization.jsonObject(with: Data(bundle.preview.utf8)) as? Object)
        return try #require(document["validation"] as? Object)
    }

    @Test func onlyEntraCanAttributeMatchingImportRowsAcrossAReset() throws {
        for provider in [entra, okta, omnissa] {
            let detail = try report(from: provider, to: fixture(provider, after: true))
            let reset = try #require(detail["passwordReset"] as? Object)
            #expect(detail["health"] as? String == "Current")
            #expect(reset["comparison"] as? String == "Compared")
            #expect(reset["lastLogin"] as? String == "After marker")
            #expect(reset["tokenReceived"] as? String == "After marker")
            let before = try #require(reset["before"] as? Object)
            let current = try #require(detail["current"] as? Object)
            for reading in [before, current] {
                let tickets = try #require(reading["tickets"] as? Object)
                let trusted = provider == entra
                #expect(tickets["defaultSource"] as? String == (trusted ? "Entra cloud" : "Unmapped"))
                #expect(tickets["unclassifiedImports"] as? Int == (trusted ? 0 : 2))
                #expect(tickets["unmappedCount"] as? Int == (trusted ? 0 : 2))
                for source in ["cloud", "onPrem"] {
                    let row = try #require(tickets[source] as? Object)
                    #expect(row["ssoImport"] as? String == (trusted ? "Imported" : "Unconfirmed"))
                    #expect(row["localCache"] as? String == (trusted ? "Valid" : "No match"))
                }
            }
        }
    }

    @Test func changedMissingOrConflictingProviderDropsEarlierEvidence() throws {
        let mixed = fixture(entra, after: true).replacingOccurrences(
            of: #""registrationCompleted":true"#, with: #""registrationCompleted":true,\#(okta)"#)
        let alternatives = [okta, omnissa, "", #""teamIdentifier":"UBF8T346G9""#,
                            #""extensionIdentifier":"synthetic-unknown""#,
                            entra.replacingOccurrences(of: "UBF8T346G9", with: "synthetic-team")]
        for input in alternatives.map({ fixture($0, after: true) }) + [mixed] {
            let detail = try report(from: entra, to: input)
            let reset = try #require(detail["passwordReset"] as? Object)
            #expect(reset["before"] == nil)
            #expect(reset["comparison"] as? String == "Account or extension changed or unavailable")
            #expect(reset["lastLogin"] as? String == "Unavailable")
            #expect(reset["tokenReceived"] as? String == "Unavailable")
            let current = try #require(detail["current"] as? Object)
            let tickets = try #require(current["tickets"] as? Object)
            #expect(tickets["defaultSource"] as? String == "Unmapped")
        }
    }

    @Test func sameAccountAloneCannotEstablishAResetComparison() throws {
        for fields in ["", #""teamIdentifier":"UBF8T346G9""#, #""extensionIdentifier":"""#,
                       #""extensionIdentifier":"   ""#] {
            let detail = try report(from: fields, to: fixture(fields, after: true))
            let reset = try #require(detail["passwordReset"] as? Object)
            #expect(reset["comparison"] as? String == "Account or extension changed or unavailable")
            #expect(reset["before"] == nil)
            #expect(reset["lastLogin"] as? String == "Unavailable")
            #expect(reset["tokenReceived"] as? String == "Unavailable")
        }
    }

    @Test func sparseSessionAndMissingImportsPreserveOnlyAvailableEvidence() throws {
        let legacy = fixture(okta, after: true)
            .replacingOccurrences(of: "Received: 2026-01-01T00:02:00Z", with: "")
            .replacingOccurrences(of: "kerberosStatus", with: "kerberosTicketMappings")
        let detail = try report(from: okta, to: legacy)
        let current = try #require(detail["current"] as? Object)
        let reset = try #require(detail["passwordReset"] as? Object)
        #expect(detail["health"] as? String == "Unknown")
        #expect(current["tickets"] == nil)
        #expect(current["session"] as? String == "Within lifetime")
        #expect(reset["lastLogin"] as? String == "After marker")
        #expect(reset["tokenReceived"] as? String == "Unavailable")
    }

    @Test func missingConfigurationAndUnrecognizedFormatRemainDistinct() throws {
        let absent = "Device Configuration: (null)\nLogin Configuration: (null)\nUser Configuration: (null)"
        for (input, health) in [(absent, "No configuration reported"), ("synthetic-unrecognized", "Unknown")] {
            let detail = try report(from: omnissa, to: input)
            let current = try #require(detail["current"] as? Object)
            let reset = try #require(detail["passwordReset"] as? Object)
            #expect(detail["health"] as? String == health)
            #expect(current["registration"] as? String == "Unconfirmed")
            #expect(current["tickets"] == nil)
            #expect(reset["before"] == nil)
        }
    }
}
