import CryptoKit
import Foundation
import Testing
@testable import KerbSwitchCore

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
