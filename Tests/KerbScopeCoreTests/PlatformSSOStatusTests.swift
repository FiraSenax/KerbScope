import CryptoKit
import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct PlatformSSOStatusTests {
    private let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 UTC
    private let empty = """
    Time: 2026-01-01 00:00:00 +0000
    Device Configuration:
      (null)
    Login Configuration:
      (null)
    User Configuration:
      (null)
    """
    private let fixture = """
    Device Configuration:
    {
      "registrationCompleted": true,
      "loginType": "POLoginTypeUserSecureEnclaveKey (2)",
      "sharedDeviceKeys": true,
      "encryptionAlgorithm": "ECDHE-A256GCM",
      "lastEncryptionKeyChange": "2025-11-29T12:00:00Z",
      "_deviceEncryptionKeyData": "private-fixture"
    }
    Login Configuration: {"loginRequestEncryptionAlgorithm":"ECDHE-A256GCM"}
    User Configuration:
    {
      "state": "POUserStateNormal (0)",
      "loginType": "POLoginTypeUserSecureEnclaveKey (2)",
      "signingAlgorithm": "ES256",
      "_sepKeyData": "private-fixture",
      "kerberosStatus": [{"importSuccessful":true, "failedToConnect":false, "upn":"private-fixture"}],
      "userLoginConfiguration":{"loginUserName":"private-fixture"}
    }
    SSO Tokens:
    Received:
      2025-12-29T01:51:40Z
    Expiration:
      2026-01-02T01:51:39Z (Not Expired)
    """

    private func status(_ text: String) -> PlatformSSOStatus { .parse(text, now: now) }

    @Test func absenceIsDistinctFromUnknownOrPartial() {
        #expect(status(empty).health == .unconfigured)
        #expect(status(empty.replacingOccurrences(of: "User Configuration:\n  (null)",
                                                  with: "User Configuration: {}")).health == .attention)
        for text in ["", "Unexpected output", empty + "\nPrivate data", empty + "\n" + empty,
                     "Device Configuration:\n(null)", fixture + "\nSSO Tokens:", fixture + "\nsecret",
                     fixture.replacingOccurrences(of: "true", with: "1"),
                     fixture.replacingOccurrences(of: "POUserStateNormal (0)", with: "unknown")] {
            #expect(status(text).health == .unknown)
        }
    }

    @Test func onlyCurrentRegistrationWithConsistentLifetimeIsGreen() {
        let report = status(fixture)
        #expect(report.health == .current)
        #expect(report.configuration.contains { $0.value == "Secure Enclave key" })
        #expect(report.keys.contains { $0.value == "ES256" })
        #expect(report.keys.contains { $0.value == "ECDHE-A256GCM" })
        #expect(report.keys.contains { $0.label == "User Secure Enclave key field" })
        #expect(report.session.contains { $0.value == "1 of 1 successful" })
        #expect(status(fixture.replacingOccurrences(of: ":\n  202", with: ": 202")).health == .current)
        for (original, change) in [("2025-12-29", "2026-01-03"), ("(Not Expired)", "(Expired)"),
                                   ("Expiration:", "Unrecognized:"), ("2026-01-02", "invalid")] {
            #expect(status(fixture.replacingOccurrences(of: original, with: change)).health == .unknown)
        }
    }

    @Test func warningsForExpiryRegistrationAndConnectionProblems() {
        for (original, change) in [("2026-01-02T01:51:39Z", "2026-01-01T00:00:00Z"),
                                  ("\"registrationCompleted\": true", "\"registrationCompleted\": false"),
                                  ("\"failedToConnect\":false", "\"failedToConnect\":true")] {
            #expect(status(fixture.replacingOccurrences(of: original, with: change)).health == .attention)
        }
    }

    private func configured(_ members: String) -> String {
        fixture.replacingOccurrences(of: #""sharedDeviceKeys": true"#, with: members)
    }

    @Test func recognizesOnlyExactConfiguredExtensionsAndMatchingTeams() {
        for (identifier, team, expected) in [
            ("com.microsoft.CompanyPortalMac.ssoextension", "UBF8T346G9", "Microsoft Entra"),
            ("com.okta.mobile.auth-service-extension", "B7F62B65BN", "Okta Verify"),
            ("com.ws1.hub.mac.SSOExtension", "S2ZMFGQM93", "Omnissa Workspace ONE")
        ] {
            let member = #""extensionIdentifier": "\#(identifier)""#
            for fields in [member, member + #", "teamIdentifier": "\#(team)""#] {
                let result = status(configured(fields))
                #expect(result.providerName == expected)
                #expect(result.configuration.contains { $0.label == "SSO extension" && $0.value == expected })
            }
            let mismatch = status(configured(member + #", "teamIdentifier": "unknown-team""#))
            #expect(mismatch.providerName == nil)
            #expect(mismatch.health == .unknown)
            #expect(!String(reflecting: mismatch).contains("unknown-team"))
            #expect(status(configured(#""extensionIdentifier": "\#(identifier).extra""#)).providerName == nil)
            #expect(status(configured(#""accountDisplayName": "\#(identifier)""#)).providerName == nil)
        }
        let conflict = configured(#""extensionIdentifier":"com.ws1.hub.mac.SSOExtension""#)
            .replacingOccurrences(of: #""state":"#, with: #""extensionIdentifier":"com.okta.mobile.auth-service-extension","state":"#)
        #expect(status(conflict).providerName == nil)
        #expect(status(conflict).health == .unknown)
        let unknown = status(configured(#""extensionIdentifier":"private-extension""#))
        #expect(unknown.providerName == nil)
        #expect(unknown.health == .current)
        #expect(!String(reflecting: unknown).contains("private-extension"))
        #expect(status(fixture).providerName == nil)
    }

    @Test func promptsOnlyOnConsistentExplicitExpiry() {
        let expired = fixture.replacingOccurrences(of: "2026-01-02", with: "2025-12-31")
            .replacingOccurrences(of: "(Not Expired)", with: "(Expired)")
        #expect(status(expired).requiresUserSignIn)
        #expect(!status(fixture).requiresUserSignIn)
        #expect(!status(empty).requiresUserSignIn)
        for (original, change) in [
            ("(Expired)", ""), ("(Expired)", "(Not Expired)"), ("2025-12-31", "2026-01-02"),
            ("2025-12-29", "2025-12-31"), ("2025-12-29T01:51:40Z", "invalid"),
            ("2025-12-29", "2025-11-31"), ("2025-12-29T01:51:40Z", "2025-12-29T01:51:40+90:00"),
            (#""loginType":"#, #""unknown":"#),
            (#""registrationCompleted": true"#, #""registrationCompleted": false"#),
            (#""registrationCompleted": true"#, #""registrationCompleted": null"#),
            ("POUserStateNormal (0)", "missing"), ("POLoginTypeUserSecureEnclaveKey (2)", "unknown"),
            (#""failedToConnect":false"#, #""failedToConnect":true"#),
            (#""sharedDeviceKeys": true"#, #""extensionIdentifier":"com.ws1.hub.mac.SSOExtension","teamIdentifier":"other""#)
        ] {
            #expect(!status(expired.replacingOccurrences(of: original, with: change)).requiresUserSignIn)
        }
    }

    @Test func historyRetainsOnlyBoundedDeviceAndTokenObservations() {
        let initial = status(fixture)
        let next = status(fixture.replacingOccurrences(of: "2025-12-29", with: "2025-12-30"))
        var history = PlatformSSOHistory()
        history.record(initial, after: nil, at: now)
        history.record(next, after: initial, at: now.addingTimeInterval(1))
        #expect(history.entries.map(\.receiptChanged) == [false, true])
        #expect(history.entries.last?.registration == "Registered")
        #expect(history.entries.last?.session == "Within lifetime")
        for index in 0..<PlatformSSOHistory.capacity {
            history.record(next, after: next, at: now.addingTimeInterval(Double(index + 2)))
        }
        #expect(history.entries.count == PlatformSSOHistory.capacity)
        #expect(history.entries.first?.id == 3)
        #expect(history.entries.allSatisfy { !$0.receiptChanged })
        let text = String(reflecting: history)
        for field in ["2025-12", "private-fixture", "ES256", "ECDHE-A256GCM", "Secure Enclave"] {
            #expect(!text.contains(field))
        }
        history.record(status(empty), after: next, at: now)
        #expect(history.entries.last?.registration == "Unknown")
        #expect(history.entries.last?.receiptChanged == false)
    }

    @Test func successfulSettingsTripRechecksExactlyOnce() {
        typealias Event = PlatformSSOReturnCheck.Event
        let trips: [[Event]] = [
            [.begin, .opened(true), .becameKey, .resignedKey, .becameKey],
            [.begin, .resignedKey, .opened(true), .becameKey],
            [.begin, .resignedKey, .becameKey, .opened(true)],
            [.begin, .resignedKey, .becameKey, .resignedKey, .opened(true), .becameKey]
        ]
        for trip in trips {
            var check = PlatformSSOReturnCheck()
            let results = trip.map { check.handle($0) }
            #expect(results.dropLast().allSatisfy { !$0 })
            #expect(results.last == true)
            #expect(!check.pending)
            let repeats: [Event] = [.becameKey, .resignedKey, .becameKey]
            #expect(repeats.map { check.handle($0) }.allSatisfy { !$0 })
        }
    }

    @Test func unrelatedFocusFailedOpenAndCancelledTripsNeverRecheck() {
        typealias Event = PlatformSSOReturnCheck.Event
        let trips: [[Event]] = [
            [.resignedKey, .becameKey],
            [.begin, .opened(false), .resignedKey, .becameKey],
            [.begin, .resignedKey, .becameKey, .opened(false)],
            [.begin, .cancel, .opened(true), .resignedKey, .becameKey],
            [.begin, .opened(true), .cancel, .resignedKey, .becameKey],
            [.begin, .opened(true), .resignedKey, .cancel, .becameKey]
        ]
        for trip in trips {
            var check = PlatformSSOReturnCheck()
            let results = trip.map { check.handle($0) }
            #expect(results.allSatisfy { !$0 })
            #expect(!check.pending)
        }
    }

    @Test func receiptComparisonDistinguishesLaterEarlierAndUnchanged() {
        let initial = status(fixture)
        let newer = status(fixture.replacingOccurrences(of: "2025-12-29", with: "2025-12-30"))
        var history = PlatformSSOHistory()
        history.record(initial, after: nil, at: now)
        history.record(newer, after: initial, at: now)
        history.record(newer, after: newer, at: now)
        history.record(initial, after: newer, at: now)
        #expect(history.entries.map(\.receipt) == [nil, .later, .same, .earlier])
        #expect(initial.registrationConfirmed)
        #expect(!String(reflecting: history).contains("2025-12"))
    }

    @Test func receiptComparisonSeparatesUnrecognizedExtensionsAndTeams() {
        let fields = #""extensionIdentifier":"private-extension","teamIdentifier":"private-team""#
        let initial = status(configured(fields))
        var history = PlatformSSOHistory()
        for identifiers in [fields, fields.replacingOccurrences(of: "private-extension", with: "other-extension"),
                            fields.replacingOccurrences(of: "private-team", with: "other-team")] {
            let newer = status(configured(identifiers).replacingOccurrences(of: "2025-12-29", with: "2025-12-30"))
            #expect(initial.providerName == nil && newer.providerName == nil)
            history.record(newer, after: initial, at: now)
        }
        #expect(history.entries.map(\.receipt) == [.later, .unavailable, .unavailable])
        for value in ["private-extension", "private-team"] {
            #expect(!String(reflecting: initial).contains(value))
            #expect(!String(reflecting: history).contains(value))
        }
    }

    @Test func missingOrConflictingEvidenceCannotSuggestRenewal() {
        let current = status(fixture)
        let incomplete = fixture.replacingOccurrences(of: #""registrationCompleted": true"#,
                                                      with: #""registrationCompleted": false"#)
        var history = PlatformSSOHistory()
        for input in [empty, "unrecognized", incomplete,
                      fixture.replacingOccurrences(of: "2025-12-29", with: "2026-01-03"),
                      fixture.replacingOccurrences(of: "(Not Expired)", with: "(Expired)"),
                      fixture.replacingOccurrences(of: "2025-12-29T01:51:40Z", with: "unknown"),
                      configured(#""extensionIdentifier":"com.okta.mobile.auth-service-extension""#)] {
            let other = status(input)
            history.record(other, after: current, at: now)
            history.record(current, after: other, at: now)
            #expect(history.entries.suffix(2).allSatisfy { $0.receipt == .unavailable && !$0.receiptChanged })
        }
        #expect(!status(empty).registrationConfirmed)
        #expect(!status(incomplete).registrationConfirmed)
        #expect(!status("unknown").registrationConfirmed)
    }

    @Test func smartCardAndSigningCertificateAreDisplayOnly() {
        // Synthetic self-signed X.509 certificate with an expiration of 2026-12-30 23:55:30 UTC.
        let der = """
        MIIBOjCB4aADAgECAgEBMAoGCCqGSM49BAMCMCcxJTAjBgNVBAMMHGludGVybmFsLWNlcnRpZmljYX
        RlLmludmFsaWQwHhcNMjYxMjE2MjM1NTMwWhcNMjYxMjMwMjM1NTMwWjAnMSUwIwYDVQQDDBxpbnRl
        cm5hbC1jZXJ0aWZpY2F0ZS5pbnZhbGlkMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENpj4SKDXLj
        FJihPBT4RmFSbjAJ4rsHaxsU2Mco3056jObvv1aj0vXyhs1vLRUoIs4i+A2bfeYOUpkJgP8okFczAK
        BggqhkjOPQQDAgNIADBFAiA+qJ3XkSEZRkkcchMR6XkwwknjD7eKejjQ4bji1TWAzAIhAMWcCR1UHg
        /K3y3kpastzK7ucV+PAkMqy7qvyP8GL+E6
        """.replacingOccurrences(of: "\n", with: "")
        let input = configured(#""deviceSigningCertificate":"\#(der)""#)
            .replacingOccurrences(of: "POLoginTypeUserSecureEnclaveKey (2)", with: "POLoginTypeSmartCard (3)")
        let report = status(input)
        #expect(report.configuration.contains { $0.label == "Smart card" && $0.value.contains("presence unverified") })
        let expiration = Date(timeIntervalSinceReferenceDate: 820367730)
        let text = expiration.formatted(date: .abbreviated, time: .standard)
        #expect(report.keys.contains { $0.label == "Device signing certificate" && $0.value == "Expires · " + text })
        let later = PlatformSSOStatus.parse(input, now: expiration.addingTimeInterval(1))
        #expect(later.keys.contains { $0.value == "Expired · " + text })
        #expect(!String(reflecting: report).contains(der))
        #expect(!String(reflecting: report).contains("internal-certificate.invalid"))
        #expect(report.keys.last?.value == "No supported public key reported")
        let unknown = status(configured(#""deviceSigningCertificate":"private-fixture""#))
        #expect(unknown.keys.contains { $0.value == "Expiry unavailable" })
        #expect(!String(reflecting: unknown).contains("private-fixture"))
        let unrelated = status(configured(#""_deviceSigningKeyData":"\#(der)""#))
        #expect(!unrelated.keys.contains { $0.label == "Device signing certificate" })
    }

    @Test func opaqueOrPrivateDataNeverBecomesKeyOrDiagnosticText() {
        let generated = P256.Signing.PrivateKey()
        let privateData = generated.derRepresentation.base64EncodedString()
        let publicData = generated.publicKey.derRepresentation.base64EncodedString()
        let input = fixture.replacingOccurrences(of: "\"ES256\"", with: """
        "private-fixture", "signingPublicKey":"\(privateData)", "accessToken":"private-fixture",
        "_deviceSigningKeyData":"\(publicData)", "encryptionPublicKey":"private-fixture"
        """)
        let report = status(input)
        #expect(report.health == .current)
        #expect(report.keys.last?.value == "No supported public key reported")
        for sensitive in [privateData, publicData, "private-fixture"] {
            #expect(!String(reflecting: report).contains(sensitive))
        }
    }

    @Test func fingerprintIsOverCanonicalPublicSPKIOnly() {
        for der in [P256.Signing.PrivateKey().publicKey.derRepresentation,
                    P384.Signing.PrivateKey().publicKey.derRepresentation,
                    P521.Signing.PrivateKey().publicKey.derRepresentation] {
            let input = fixture.replacingOccurrences(of: "\"ES256\"", with:
                "\"ES256\", \"signingPublicKey\":\"\(der.base64EncodedString())\"")
            let keys = status(input).keys
            let digest = SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
            #expect(keys.contains { $0.value == digest })
            #expect(keys.contains { $0.value == der.base64EncodedString() })
        }
    }

    @Test func statusCommandRejectsErrorExitEvenWithNoOutput() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/false")
        #expect(throws: KerberosError.readFailed) { try KerberosCommand.platformState.run(process) }
    }
}
