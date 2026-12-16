import Foundation
import Security
import Testing
@testable import KerbSwitchCore

@Suite struct ClientProfileTests {
    @Test func eachProfileRequiresItsOwnSignedBundleAndPublisher() {
        for profile in ClientProfile.allCases {
            let identity = profile.identity
            #expect(identity.matches(profile))
            #expect(identity.matches(nil))
            for other in ClientProfile.allCases where other != profile {
                #expect(!identity.matches(other))
            }
            let wrong = ClientIdentity(identity.bundleID, team: "0000000000")
            #expect(!wrong.matches(profile))
            #expect(!wrong.matches(nil))
            #expect(!ClientIdentity(identity.bundleID.uppercased(), team: "0000000000").matches(nil))
        }
    }

    @Test func securityFrameworkCanParseAllRequirements() throws {
        for profile in ClientProfile.allCases {
            var requirement: SecRequirement?
            let rule = try #require(profile.identity.signingRequirement)
            #expect(SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess)
        }
        #expect(ClientIdentity("bad id", team: nil).signingRequirement == nil)
        #expect(ClientIdentity("app.example", team: "untrusted").signingRequirement == nil)
        #expect(ClientIdentity("app.example", team: "0123456789").signingRequirement != nil)
    }

    @Test func localApplicationsOnly() {
        for path in ["/Applications/Browser.app", "/Applications/SAP Clients/SAPGUI 8.10rev8.app",
                     "/System/Applications/Utilities/Terminal.app",
                     "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"] {
            #expect(ClientPin.allowsLocation(URL(fileURLWithPath: path)))
        }
        for path in ["/Applications/../tmp/Browser.app", "/Applications-Fake/Browser.app",
                     "/Applications/Browser.app/Contents/Helper.app", "/Volumes/Share/Browser.app",
                     "/Applications/archive.zip", "/Applications/Bad\nName.app"] {
            #expect(!ClientPin.allowsLocation(URL(fileURLWithPath: path)))
        }
        #expect(!ClientPin.allowsLocation(URL(string: "file://example.invalid/Applications/Browser.app")!))
        #expect(!ClientPin.allowsLocation(URL(string: "https://example.invalid/Applications/Browser.app")!))
    }

    @Test func customInstallationsPinBothPathAndIdentity() throws {
        let custom = ClientIdentity("org.example.client", team: "0123456789")
        let path = URL(fileURLWithPath: "/Applications/Example.app")
        let pin = ClientPin(url: path, identity: custom)
        #expect(custom.matches(nil))
        #expect(!custom.matches(.sapGUI))
        #expect(pin.name == "Example")
        #expect(pin != ClientPin(url: path, identity: ClientIdentity(custom.bundleID, team: "9999999999")))
        #expect(pin != ClientPin(url: URL(fileURLWithPath: "/Applications/Other.app"), identity: custom))
        let encoded = try JSONEncoder().encode(pin)
        #expect(try JSONDecoder().decode(ClientPin.self, from: encoded) == pin)
    }

    @Test func runningApplicationsOnlyWarnAboutRelevantSessions() {
        let sap = ClientPin(url: URL(fileURLWithPath: "/Applications/SAPGUI.app"), identity: ClientProfile.sapGUI.identity)
        let web = ClientPin(url: URL(fileURLWithPath: "/Applications/Firefox.app"), identity: ClientProfile.firefox.identity)
        var activity = ClientActivity()
        activity.observe(bundleID: nil, names: ["SAPGUI Manual", "Other Secure Login Client"])
        #expect(activity.warnings(for: sap).isEmpty)
        activity.observe(bundleID: nil, names: ["Secure Login Client 3.0"])
        #expect(activity.warnings(for: sap) == [ClientActivity.loginClientName])
        #expect(activity.warnings(for: web).isEmpty)
        activity.observe(bundleID: nil, names: ["SAPGUI 8.10rev8"])
        #expect(activity.warnings(for: sap) == ["SAP GUI", ClientActivity.loginClientName])
        activity.observe(bundleID: "org.mozilla.firefox", names: [])
        #expect(activity.warnings(for: web) == ["Firefox"])
        var ids = ClientActivity()
        ids.observe(bundleID: "com.sap.SecureLoginClient", names: [])
        #expect(ids.loginClient)
    }
}
