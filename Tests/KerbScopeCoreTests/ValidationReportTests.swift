import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct ValidationReportTests {
    private typealias Object = [String: Any]
    private let marker = Date(timeIntervalSince1970: 1_767_225_600)
    private let id = "00000000-0000-4000-8000-000000000022"
    private let normal = ManagedPolicy { _ in nil }
    private var now: Date { marker.addingTimeInterval(600) }
    private var input: String {
        """
        Device Configuration:
        {"registrationCompleted":true,"extensionIdentifier":"com.microsoft.CompanyPortalMac.ssoextension",
         "teamIdentifier":"UBF8T346G9","loginType":"POLoginTypeUserSecureEnclaveKey (2)"}
        Login Configuration: {}
        User Configuration:
        {"state":"POUserStateNormal (0)","uniqueIdentifier":"private-account","_sepKeyData":"private-key",
         "lastLoginDate":"2025-12-31T23:10:00Z","kerberosStatus":[
          {"ticketKeyPath":"tgt_cloud","realm":"KERBEROS.MICROSOFTONLINE.COM","importSuccessful":true},
          {"ticketKeyPath":"tgt_ad","realm":"HIDDEN.EXAMPLE","cacheName":"\(id)",
           "upn":"alex@HIDDEN.EXAMPLE","importSuccessful":true},
          {"ticketKeyPath":"private-mapping"}]}
        SSO Tokens:
        Received: 2026-01-01T00:00:30Z
        Expiration: 2026-01-02T18:00:00Z (Not Expired)
        """
    }

    private var ticket: Credential {
        Credential(rawPrincipal: "alex@HIDDEN.EXAMPLE", cacheName: "API:" + id, isDefault: true,
                   isExpired: false, expires: marker.addingTimeInterval(60))
    }

    private func document(_ bundle: SupportBundle) throws -> Object {
        let value = try JSONSerialization.jsonObject(with: Data(bundle.preview.utf8))
        return try #require(value as? Object)
    }

    private func validation(_ status: PlatformSSOStatus, review: PasswordReview? = nil,
                            startedAt: Date? = nil) throws -> Object {
        let bundle = try SupportBundle.validation(timeline: DiagnosticTimeline(), status: status, review: review,
                                                  startedAt: startedAt ?? now, policy: normal)
        let json = try document(bundle)
        return try #require(json["validation"] as? Object)
    }

    @Test func addsOnlyCategoricalEvidenceToTheSession() throws {
        let earlier = marker.addingTimeInterval(-60)
        let oldInput = input.replacingOccurrences(of: "2026-01-01T00:00:30", with: "2025-12-31T23:12:00")
        let old = PlatformSSOStatus.parse(oldInput, now: earlier, tickets: [ticket])
        let review = try #require(PasswordReview(at: marker, previous: old, checkedAt: earlier, now: now))
        let status = PlatformSSOStatus.parse(input, now: now, tickets: [ticket])
        var timeline = DiagnosticTimeline()
        let session = TicketSession(preferred: "HIDDEN.EXAMPLE", readOnly: true)
        timeline.record(.diagnostics, tickets: [ticket], previous: nil, session: session, at: earlier)
        timeline.note(.problem, session: session, at: marker, running: 1)
        let bundle = try SupportBundle.validation(timeline: timeline, status: status, review: review,
                                                  startedAt: now, build: "0.7.1fc2", policy: normal)
        let json = try document(bundle)
        let plain = try document(SupportBundle(timeline: timeline, redacted: false))
        #expect(plain["schemaVersion"] as? Int == 1 && plain["validation"] == nil)
        #expect(json["schemaVersion"] as? Int == 2)
        #expect(json["observations"] as? [String] == plain["observations"] as? [String])
        #expect((json["incidents"] as? [Object])?.count == 1)
        let detail = try #require(json["validation"] as? Object)
        #expect(detail["appVersion"] as? String == "0.7.1-rc.2")
        #expect(detail["health"] as? String == "Current")
        let current = try #require(detail["current"] as? Object)
        #expect(current["registration"] as? String == "Confirmed")
        #expect(current["session"] as? String == "Within lifetime")
        let mapping = try #require(current["tickets"] as? Object)
        #expect(mapping["defaultSource"] as? String == "On-premises AD")
        #expect(mapping["unmappedCount"] as? Int == 0)
        #expect(mapping["unclassifiedImports"] as? Int == 1)
        #expect(mapping["cloud"] as? [String: String] == [
            "ssoImport": "Imported", "localCache": "No match", "reason": PlatformTicketMapping.Reason.invalidCacheID.rawValue
        ])
        #expect(mapping["defaultReason"] == nil)
        #expect(mapping["onPrem"] as? [String: String] == ["ssoImport": "Imported", "localCache": "Expired"])
        let reset = try #require(detail["passwordReset"] as? Object)
        #expect(reset["marker"] as? String == "User marked")
        #expect(reset["lastLogin"] as? String == "Before marker")
        #expect(reset["tokenReceived"] as? String == "After marker")
        #expect(reset["comparison"] as? String == "Compared")
        let before = try #require(reset["before"] as? Object)
        let previous = try #require(before["tickets"] as? Object)
        #expect((previous["onPrem"] as? Object)?["localCache"] as? String == "Valid")
        for secret in ["private-", "alex", "HIDDEN", "MICROSOFTONLINE", id, "API:", "UBF8T346G9", "CompanyPortal",
                       "Secure Enclave", "tgt_ad", "2025-", "2026-", "1767225600", "@", status.summary] {
            #expect(!bundle.preview.contains(secret))
        }
    }

    @Test func identicalCategoriesProduceIdenticalBytesAcrossIdentities() throws {
        func preview(_ raw: String) throws -> String {
            let status = PlatformSSOStatus.parse(raw, now: now)
            return try SupportBundle.validation(timeline: DiagnosticTimeline(), status: status, review: nil,
                                                startedAt: now, build: "private-build", policy: normal).preview
        }
        let other = input.replacingOccurrences(of: "private-account", with: "different-account")
            .replacingOccurrences(of: "alex", with: "taylor").replacingOccurrences(of: "HIDDEN", with: "OTHER")
            .replacingOccurrences(of: id, with: "00000000-0000-4000-8000-000000000099")
            .replacingOccurrences(of: "00:00:30", with: "00:04:00")
        let report = try preview(input)
        #expect(try preview(other) == report)
        #expect(!report.contains("private-build") && !report.contains("passwordReset"))
    }

    @Test func loginConfigurationAndUserImportEvidenceRemainSeparate() throws {
        let configured = input.replacingOccurrences(of: "Login Configuration: {}", with: """
        Login Configuration: {"kerberosTicketMappings":[{"ticketKeyPath":"tgt_cloud","sessionKeyKeyName":"private-key-name"}]}
        """).replacingOccurrences(of: #""ticketKeyPath":"tgt_ad""#, with:
            #""ticketKeyPath":"tgt_ad","exchangeRequired":true,"failedToConnect":false"#)
        let status = PlatformSSOStatus.parse(configured, now: now, tickets: [ticket])
        let report = try SupportBundle.validation(timeline: DiagnosticTimeline(), status: status,
                                                   review: nil, startedAt: now, policy: normal)
        let detail = try #require(try document(report)["validation"] as? Object)
        let settings = try #require(detail["kerberosConfiguration"] as? Object)
        let onPrem = try #require(settings["onPrem"] as? Object)
        #expect(settings["summary"] as? String == "Cloud only")
        #expect(onPrem["mapping"] as? String == "Not listed")
        #expect(onPrem["exchangeRequired"] as? String == "Yes")
        #expect(onPrem["connectionFailed"] as? String == "No")
        #expect(onPrem["importSuccessful"] as? String == "Yes")
        #expect(status.ticketMapping?.onPrem.cache == .expired)
        #expect(!report.preview.contains("private-") && !report.preview.contains("sessionKeyKeyName"))
        let malformed = input.replacingOccurrences(of: "Login Configuration: {}", with:
            #"Login Configuration: {"kerberosTicketMappings":"private-field"}"#)
        let partial = PlatformSSOStatus.parse(malformed, now: now, tickets: [ticket])
        #expect(partial.kerberosConfiguration?.summary == "Invalid list")
        #expect(partial.ticketMapping?.defaultSource == .onPrem)
        #expect(partial.registrationConfirmed)
    }

    @Test func missingOrIncompatibleBaselineNeverDisclosesEarlierState() throws {
        let status = PlatformSSOStatus.parse(input, now: now, tickets: [ticket])
        let late = try #require(PasswordReview(at: marker, minutePrecision: true, signal: .sync,
                                               previous: status, checkedAt: now, now: now))
        let detail = try validation(status, review: late)
        let reset = try #require(detail["passwordReset"] as? Object)
        #expect(reset["marker"] as? String == "Unverified signal")
        #expect(reset["tokenReceived"] as? String == "Order unclear")
        #expect(reset["comparison"] as? String == "No earlier reading")
        #expect(reset["before"] == nil)

        let earlier = marker.addingTimeInterval(-60)
        let reference = try #require(PasswordReview(at: marker, previous: status, checkedAt: earlier, now: now))
        let stale = try validation(status, review: reference, startedAt: earlier)
        let pending = try #require(stale["passwordReset"] as? Object)
        #expect(pending["comparison"] as? String == "Reading predates marker")
        #expect(pending["before"] == nil)

        let anonymous = PlatformSSOStatus.parse(input.replacingOccurrences(of: "private-account", with: ""), now: now)
        let markerOnly = try #require(PasswordReview(at: marker, previous: anonymous, checkedAt: earlier, now: now))
        let unidentified = try validation(anonymous, review: markerOnly)
        let limited = try #require(unidentified["passwordReset"] as? Object)
        #expect(limited["comparison"] as? String == "No account identifier")
        #expect(limited["before"] == nil)

        let other = input.replacingOccurrences(of: "private-account", with: "different-account")
        let changed = try validation(PlatformSSOStatus.parse(other, now: now), review: reference)
        let blocked = try #require(changed["passwordReset"] as? Object)
        #expect(blocked["comparison"] as? String == "Account or extension changed or unavailable")
        #expect(blocked["lastLogin"] as? String == "Unavailable")
        #expect(blocked["tokenReceived"] as? String == "Unavailable")
        #expect(blocked["before"] == nil)
    }

    @Test func separatesFailedReadsEmptyCachesAndUnmappedDefaults() throws {
        let unmatched = input.replacingOccurrences(of: "tgt_ad", with: "unrecognized")
        let cases: [([Credential]?, String, Int?)] = [
            (nil, "Unavailable", nil), ([], "No default", 0), ([ticket], "Unmapped", 1)
        ]
        for (caches, source, count) in cases {
            let status = PlatformSSOStatus.parse(unmatched, now: now, tickets: caches)
            let detail = try validation(status)
            let current = try #require(detail["current"] as? Object)
            let tickets = try #require(current["tickets"] as? Object)
            #expect(tickets["defaultSource"] as? String == source)
            let reason: PlatformTicketMapping.Reason = caches == nil ? .cacheListUnavailable :
                (caches?.isEmpty == true ? .emptyList : .unmatchedDefault)
            #expect(tickets["defaultReason"] as? String == reason.rawValue)
            #expect(tickets["unmappedCount"] as? Int == count)
        }
    }

    @Test func detailRequiresPermissionAtPreparationAndPublication() throws {
        let status = PlatformSSOStatus.parse(input, now: now)
        func prepare(_ policy: ManagedPolicy) throws -> SupportBundle {
            try SupportBundle.validation(timeline: DiagnosticTimeline(), status: status, review: nil,
                                         startedAt: now, policy: policy)
        }
        let bundle = try prepare(normal)
        #expect(!bundle.redacted)
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let url = folder.appendingPathComponent("validation.json")
        let summaryOnly = ManagedPolicy { $0 == .redactedExport ? true : nil }
        let denied = ManagedPolicy { $0 == .export ? false : nil }
        for rule in [summaryOnly, denied] {
            #expect(throws: CocoaError.self) { try prepare(rule) }
            var first = true
            let error = #expect(throws: CocoaError.self) {
                try bundle.save(to: url) {
                    defer { first = false }
                    return first ? normal : rule
                }
            }
            #expect(error?.code == .fileWriteNoPermission)
            #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
        try bundle.save(to: url) { normal }
        #expect(try Data(contentsOf: url) == Data(bundle.preview.utf8))
    }
}
