import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct KerberosConfigurationTests {
    // Keep the two sections separate, including fixtures with misleading extra fields.
    private struct Login: Decodable { let kerberosTicketMappings: KerberosMappings? }
    private struct User: Decodable { let kerberosStatus: [PlatformTicketImport]? }

    private func read(_ login: String, _ user: String = "{}", trusted: Bool = true) throws -> KerberosConfiguration {
        let decoder = JSONDecoder()
        let mappings = try decoder.decode(Login.self, from: Data(login.utf8)).kerberosTicketMappings
        let imports = try decoder.decode(User.self, from: Data(user.utf8)).kerberosStatus
        return KerberosConfiguration(mappings: mappings, imports: imports, trusted: trusted)
    }

    @Test func reportsTheTwoSourcesAndEachFlagIndependently() throws {
        let login = #"""
        {"kerberosTicketMappings":[{"ticketKeyPath":"tgt_cloud","sessionKeyKeyName":"private-field"},
                                   {"ticketKeyPath":"tgt_ad"}]}
        """#
        let user = #"""
        {"kerberosStatus":[
          {"ticketKeyPath":"tgt_ad","exchangeRequired":true,"failedToConnect":true,"importSuccessful":true,
           "upn":"private-user@EXAMPLE.ORG","cacheName":"private-cache"},
          {"ticketKeyPath":"tgt_cloud","exchangeRequired":false,"failedToConnect":false,"importSuccessful":false}
        ]}
        """#
        let result = try read(login, user)
        #expect(result.summary == "Cloud and on-premises AD")
        #expect(result.unclassifiedMappings == 0)
        #expect(result.cloud.mapping == "Listed" && result.onPrem.mapping == "Listed")
        #expect(result.onPrem.exchangeRequired == "Yes")
        #expect(result.onPrem.connectionFailed == "Yes")
        #expect(result.onPrem.importSuccessful == "Yes")
        #expect(result.cloud.exchangeRequired == "No")
        #expect(result.cloud.connectionFailed == "No")
        #expect(result.cloud.importSuccessful == "No")
        let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        for secret in ["private", "EXAMPLE", "tgt_", "sessionKey", "cacheName", "upn", "@"] {
            #expect(!json.contains(secret))
        }
    }

    @Test func absentEmptyAndInvalidSettingsAreDifferent() throws {
        let missing = try read(#"{"custom_tgt_setting":0,"kerberosStatus":[{"ticketKeyPath":"tgt_ad"}]}"#)
        #expect(missing.summary == "Not reported")
        #expect(missing.cloud.mapping == "Not reported" && missing.unclassifiedMappings == nil)
        #expect(missing.onPrem.importSuccessful == "Not reported")
        let empty = try read(#"{"kerberosTicketMappings":[]}"#, #"{"kerberosStatus":[]}"#)
        #expect(empty.summary == "Empty mapping list" && empty.unclassifiedMappings == 0)
        #expect(empty.onPrem.mapping == "Not listed" && empty.cloud.importSuccessful == "No entry")
        for login in [#"{"kerberosTicketMappings":true}"#, #"{"kerberosTicketMappings":{"ticketKeyPath":"tgt_ad"}}"#] {
            let invalid = try read(login)
            #expect(invalid.summary == "Invalid list" && invalid.onPrem.mapping == "Invalid list")
            #expect(invalid.unclassifiedMappings == nil)
        }
    }

    @Test func singleMappingDoesNotImplyAnImportOrExcludeAnObservedImport() throws {
        let result = try read(#"{"kerberosTicketMappings":[{"ticketKeyPath":"tgt_cloud"}]}"#,
                              #"{"kerberosStatus":[{"ticketKeyPath":"tgt_ad","importSuccessful":true}]}"#)
        #expect(result.summary == "Cloud only")
        #expect(result.cloud.mapping == "Listed" && result.cloud.importSuccessful == "No entry")
        #expect(result.onPrem.mapping == "Not listed" && result.onPrem.importSuccessful == "Yes")
        #expect(result.onPrem.connectionFailed == "Not reported")
        let ad = try read(#"{"kerberosTicketMappings":[{"ticketKeyPath":"tgt_ad"}]}"#)
        #expect(ad.summary == "On-premises AD only" && ad.cloud.mapping == "Not listed")
    }

    @Test func malformedAndUnknownRowsCannotEstablishAbsence() throws {
        let invalid = try read(#"""
        {"kerberosTicketMappings":[null,42,{},{"ticketKeyPath":3},{"ticketKeyPath":" "},{"ticketKeyPath":"tgt_ad"}]}
        """#)
        #expect(invalid.summary == "Invalid mapping entries" && invalid.unclassifiedMappings == 5)
        #expect(invalid.cloud.mapping == "Unclassified" && invalid.onPrem.mapping == "Listed")
        let unknown = try read(#"{"kerberosTicketMappings":[{"ticketKeyPath":"tgt_cloud.private"},{"ticketKeyPath":"TGT_AD"}]}"#,
                               #"{"kerberosStatus":[{"ticketKeyPath":"private","importSuccessful":true}]}"#)
        #expect(unknown.summary == "Unclassified mappings" && unknown.unclassifiedMappings == 2)
        #expect(unknown.onPrem.mapping == "Unclassified" && unknown.cloud.importSuccessful == "Unclassified")
        #expect(!String(reflecting: unknown).contains("private"))
    }

    @Test func duplicateDefinitionsAndAmbiguousStatusRowsRemainIndependent() throws {
        let result = try read(#"{"kerberosTicketMappings":[{"ticketKeyPath":"tgt_cloud"},{"ticketKeyPath":"tgt_cloud"}]}"#,
                              #"""
                              {"kerberosStatus":[{"ticketKeyPath":"tgt_cloud","importSuccessful":true},
                                                 {"ticketKeyPath":"tgt_ad","importSuccessful":true},
                                                 {"ticketKeyPath":"tgt_ad","importSuccessful":false}]}
                              """#)
        #expect(result.summary == "Duplicate mappings")
        #expect(result.cloud.mapping == "Duplicate" && result.cloud.importSuccessful == "Yes")
        #expect(result.onPrem.mapping == "Not listed" && result.onPrem.importSuccessful == "Duplicate")
        #expect(result.onPrem.exchangeRequired == "Duplicate" && result.onPrem.connectionFailed == "Duplicate")
    }

    @Test func unconfirmedProviderCannotClaimEntraPaths() throws {
        let result = try read(#"{"kerberosTicketMappings":[{"ticketKeyPath":"tgt_ad"}]}"#,
                              #"{"kerberosStatus":[{"ticketKeyPath":"tgt_ad","importSuccessful":true}]}"#, trusted: false)
        #expect(result.summary == "Entra extension unconfirmed" && result.unclassifiedMappings == 1)
        #expect(result.onPrem.mapping == "Unverified" && result.cloud.mapping == "Unverified")
        #expect(result.onPrem.importSuccessful == "Unverified")
    }

    @Test func unrelatedProviderWithoutKerberosEvidenceDoesNotShowAnEntraTable() {
        let input = """
        Device Configuration: {"registrationCompleted":true,"extensionIdentifier":"org.example.other"}
        Login Configuration: {}
        User Configuration: {"kerberosStatus":[]}
        """
        let status = PlatformSSOStatus.parse(input, now: Date())
        #expect(status.kerberosConfiguration == nil)
        let withMappings = input.replacingOccurrences(of: "Login Configuration: {}", with:
            #"Login Configuration: {"kerberosTicketMappings":[{"ticketKeyPath":"tgt_cloud"}]}"#)
        let unverified = PlatformSSOStatus.parse(withMappings, now: Date())
        #expect(unverified.kerberosConfiguration?.cloud.mapping == "Unverified")
    }
}
