import Foundation
@testable import KerbScopeCore
import Testing

@Suite struct ManagedFleetPolicyTests {
    private func policy(_ values: [ManagedPolicy.Key: Any]) -> ManagedPolicy {
        ManagedPolicy { values[$0] }
    }

    private let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs")

    @Test func managementGuideListsEverySupportedKeyOnce() throws {
        let guide = try String(contentsOf: docs.appendingPathComponent("management.md"), encoding: .utf8)
        let rows = guide.split(separator: "\n").filter { $0.hasPrefix("| `Managed") }
        let names = rows.compactMap { $0.split(separator: "`").dropFirst().first.map(String.init) }
        #expect(names.sorted() == ManagedPolicy.Key.allCases.map(\.rawValue).sorted())
    }

    private func templates(_ suffix: String) throws -> [Data] {
        let directory = docs.appendingPathComponent("management")
        let fragment = try String(contentsOf: directory.appendingPathComponent("Intune-\(suffix).xml"), encoding: .utf8)
        let intune = Data(("<plist version=\"1.0\"><dict>" + fragment + "</dict></plist>").utf8)
        let jamf = try Data(contentsOf: directory.appendingPathComponent("Jamf-\(suffix).plist"))
        return [intune, jamf]
    }

    @Test func updateTemplatesSetOnlyTheProviderAndLeaveChannelChoiceIntact() throws {
        for (suffix, provider) in [("Updates-Sparkle", "sparkle"), ("Updates-IT", "intune")] {
            for data in try templates(suffix) {
                let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
                let settings = try #require(raw as? [String: String])
                #expect(settings == ["ManagedUpdateManagement": provider])
                let managed = ManagedPolicy { settings[$0.rawValue] }
                #expect(managed.invalid.isEmpty && managed.keys == [.updateManagement])
                let update = UpdatePolicy(managed)
                #expect(update.channel == nil && update.allowsSparkle == (provider == "sparkle"))
                #expect(!update.includesCandidates(userPreference: false))
                #expect(update.includesCandidates(userPreference: true) == (provider == "sparkle"))
            }
        }
    }

    @Test func managedTemplatesAgreeOnAllFifteenSettings() throws {
        let realm = "CORP.EXAMPLE.COM"
        let apps = [ClientProfile.safari.identity.bundleID: realm, ClientProfile.edge.identity.bundleID: realm]
        let expected = policy([
            .readOnly: true, .realm: realm, .automatic: false, .interval: 60, .network: false, .export: true,
            .renewal: false, .updateManagement: "intune", .updateChannel: "stable", .applications: apps,
            .redactedExport: true, .notifications: true, .expiryWarning: 30,
            .quietHours: ["expiry": "22:00-07:00", "platformSignIn": "20:00-08:00"], .platformThreshold: 2
        ])
        for data in try templates("Managed") {
            let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
            let settings = try #require(raw as? [String: Any])
            #expect(settings.count == 15 && Set(settings.keys) == Set(ManagedPolicy.Key.allCases.map(\.rawValue)))
            let restored = ManagedPolicy { settings[$0.rawValue] }
            #expect(restored.invalid.isEmpty && restored == expected)
            #expect(!restored.permitsApplication(bundleID: ClientProfile.safari.identity.bundleID, realm: realm))
        }
    }

    @Test func xmlAndBinaryPreferenceProfilesApplyTheSameRules() throws {
        let profile: [String: Any] = [
            "ManagedReadOnly": false, "ManagedPreferredRealm": "LAB.EXAMPLE",
            "ManagedAutomaticSwitching": false, "ManagedCheckInterval": 60,
            "ManagedAllowNetworkChecks": false, "ManagedAllowExport": true,
            "ManagedAllowTicketRenewal": true, "ManagedUpdateManagement": "sparkle",
            "ManagedUpdateChannel": "stable", "ManagedAllowedApplications": ["com.apple.Safari": "LAB.EXAMPLE"],
            "ManagedRequireRedactedExport": true, "ManagedNotificationsEnabled": true,
            "ManagedExpiryWarningMinutes": 20,
            "ManagedNotificationQuietHours": ["automaticFailure": "09:00-11:00"],
            "ManagedPlatformSSOFailureThreshold": 4
        ]
        let expected = ManagedPolicy { profile[$0.rawValue] }
        #expect(expected.invalid.isEmpty && expected.keys == Set(ManagedPolicy.Key.allCases))
        for format: PropertyListSerialization.PropertyListFormat in [.xml, .binary] {
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: format, options: 0)
            let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
            let settings = try #require(raw as? [String: Any])
            let restored = ManagedPolicy { settings[$0.rawValue] }
            #expect(restored == expected)
            #expect(restored.permitsRenewal(in: "LAB.EXAMPLE") && !restored.allowsNetwork)
            #expect(restored.requiresRedactedExport && restored.allowsExport)
            #expect(restored.permitsApplication(bundleID: "com.apple.Safari", realm: "lab.example"))
        }
    }

    @Test func renewalInheritsNetworkUnlessExplicitlyManaged() {
        #expect(policy([:]).allowsTicketRenewal)
        #expect(!policy([.network: false]).allowsTicketRenewal)
        let allow = policy([.network: false, .renewal: true, .realm: "LAB.EXAMPLE"])
        #expect(!allow.allowsNetwork && allow.permitsRenewal(in: "lab.example"))
        #expect(!allow.permitsRenewal(in: "OTHER.EXAMPLE"))
        let deny = policy([.network: true, .renewal: false])
        #expect(deny.allowsNetwork && !deny.allowsTicketRenewal)
        #expect(!policy([.readOnly: true, .renewal: true]).permitsRenewal(in: "LAB.EXAMPLE"))
        #expect(!policy([.network: "false", .renewal: true]).allowsTicketRenewal)
    }

    @Test func updaterControlsAreExplicitAndIndependentOfDiagnosticLimits() {
        let local = policy([:])
        #expect(local.updateManagement == .user && local.updateChannel == nil)
        let managed = policy([.updateManagement: "intune", .updateChannel: "stable"])
        #expect(managed.updateManagement == .intune && managed.updateChannel == .stable)
        let candidates = policy([.updateManagement: "sparkle", .updateChannel: "rc", .network: false])
        #expect(candidates.updateManagement == .sparkle && candidates.updateChannel == .rc)
        #expect(policy([.updateManagement: "user"]).invalid.isEmpty)
        for values: [ManagedPolicy.Key: Any] in [[.updateManagement: "Intune"], [.updateChannel: "beta"]] {
            let invalid = policy(values)
            #expect(invalid.updateManagement == .intune && invalid.updateChannel == .stable)
            #expect(invalid.invalid == Set(values.keys))
        }
    }

    @Test func signedBundleAndRealmMustBothMatchTheAllowlist() {
        let apps = ["com.example.KerbClient": "WORK.EXAMPLE", "org.example.Other": "OTHER.EXAMPLE"]
        let p = policy([.applications: apps])
        #expect(p.allowedApplications == apps)
        #expect(p.permitsApplication(bundleID: "com.example.KerbClient", realm: "work.example"))
        #expect(!p.permitsApplication(bundleID: "com.example.kerbclient", realm: "WORK.EXAMPLE"))
        #expect(!p.permitsApplication(bundleID: "com.example.KerbClient", realm: "WORK.EXAMPLE"))
        #expect(!p.permitsApplication(bundleID: "com.example.KerbClient", realm: "WORK.EXAMPLE"))
        #expect(!p.permitsApplication(bundleID: "com.example.KerbClient", realm: "OTHER.EXAMPLE"))
        #expect(!p.permitsApplication(bundleID: "com.example.KerbClient", realm: "SUB.WORK.EXAMPLE"))
        let constrained = policy([.applications: apps, .realm: "WORK.EXAMPLE"])
        #expect(!constrained.permitsApplication(bundleID: "org.example.Other", realm: "OTHER.EXAMPLE"))
        let paused = policy([.applications: apps, .readOnly: true])
        #expect(!paused.permitsApplication(bundleID: "com.example.KerbClient", realm: "WORK.EXAMPLE"))
    }

    @Test func emptyApplicationListBlocksOnlyApplicationLaunches() {
        let none = policy([.applications: [String: String]()])
        #expect(none.invalid.isEmpty && none.permitsSelection(in: "LAB.EXAMPLE"))
        #expect(!none.permitsApplication(bundleID: "com.apple.Safari", realm: "LAB.EXAMPLE"))
        #expect(policy([:]).permitsApplication(bundleID: "com.apple.Safari", realm: "LAB.EXAMPLE"))
    }

    @Test func unsupportedApplicationEntriesNeverBecomeUnrestricted() {
        let invalid: [Any] = [
            "com.example.Client", ["com.example.Client"], ["com.example.Client": true],
            ["*": "LAB.EXAMPLE"], ["com.example.*": "LAB.EXAMPLE"], ["com..example": "LAB.EXAMPLE"],
            ["com.example.K": "LAB.EXAMPLE"], ["com.example.\n": "LAB.EXAMPLE"],
            ["com.example." + String(repeating: "a", count: 250): "LAB.EXAMPLE"],
            ["com.example.Client": "*.EXAMPLE"], ["com.example.Client": "LAB.EXAMPLE", "org.bad": "BAD"]
        ]
        for value in invalid {
            let p = policy([.applications: value])
            #expect(p.invalid == [.applications])
            #expect(p.allowedApplications?.isEmpty == true)
            #expect(!p.permitsApplication(bundleID: "com.example.Client", realm: "LAB.EXAMPLE"))
        }
    }

    @Test func managedRedactionAndNotificationOptionsHaveStrictTypes() {
        let local = policy([:])
        #expect(!local.requiresRedactedExport && local.notificationsEnabled == nil && local.expiryWarningMinutes == nil)
        let redacted = policy([.redactedExport: true, .export: false, .notifications: false])
        #expect(redacted.requiresRedactedExport && !redacted.allowsExport && redacted.notificationsEnabled == false)
        for minutes in [1, 45, 1440] {
            let configured = policy([.notifications: true, .expiryWarning: minutes])
            #expect(configured.notificationsEnabled == true && configured.expiryWarningMinutes == minutes)
        }
        for values: [ManagedPolicy.Key: Any] in [
            [.renewal: 1], [.redactedExport: 0], [.notifications: "true"],
            [.expiryWarning: 0], [.expiryWarning: 1441], [.expiryWarning: true],
            [.expiryWarning: 10.0], [.expiryWarning: "30"], [.expiryWarning: NSNumber(value: UInt64.max)]
        ] {
            let p = policy(values)
            #expect(p.invalid == Set(values.keys))
            #expect(p.readOnly && !p.allowsExport && !p.allowsNetwork && !p.allowsTicketRenewal)
            if p.keys.contains(.notifications) || p.keys.contains(.expiryWarning) {
                #expect(p.notificationsEnabled == false)
            }
        }
    }

    @Test func quietHoursUseEachEventsLocalClockAndExcludeTheEnd() throws {
        let p = policy([.quietHours: ["expiry": "22:00-07:00", "platformSignIn": "09:10-09:35"]])
        #expect(p.invalid.isEmpty && p.quietHours.count == 2)
        #expect(p.quietHours[.expiry]?.label == "22:00-07:00")
        #expect(p.quietHours[.platformSignIn]?.label == "09:10-09:35")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var east = utc
        east.timeZone = try #require(TimeZone(secondsFromGMT: 2 * 3600))
        func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60 + second))
        }
        #expect(!p.isQuiet(.expiry, at: at(21, 59, 59), calendar: utc))
        #expect(p.isQuiet(.expiry, at: at(22, 0), calendar: utc))
        #expect(p.isQuiet(.expiry, at: at(0, 0), calendar: utc))
        #expect(p.isQuiet(.expiry, at: at(6, 59, 59), calendar: utc))
        #expect(!p.isQuiet(.expiry, at: at(7, 0), calendar: utc))
        #expect(!p.isQuiet(.expiry, at: at(20, 0), calendar: utc))
        #expect(p.isQuiet(.expiry, at: at(20, 0), calendar: east))
        #expect(!p.isQuiet(.platformSignIn, at: at(22, 0), calendar: utc))
        #expect(!p.isQuiet(.platformSignIn, at: at(9, 9, 59), calendar: utc))
        #expect(p.isQuiet(.platformSignIn, at: at(9, 10), calendar: utc))
        #expect(p.isQuiet(.platformSignIn, at: at(9, 34, 59), calendar: utc))
        #expect(!p.isQuiet(.platformSignIn, at: at(9, 35), calendar: utc))
        #expect(!p.isQuiet(.launchBlocked, at: at(9, 20), calendar: utc))
    }

    @Test func malformedSchedulesSuppressNotificationsWithoutKeepingPartialRules() {
        let empty = policy([.quietHours: [String: String]()])
        #expect(empty.invalid.isEmpty && empty.quietHours.isEmpty)
        let invalid: [Any] = [
            "22:00-07:00", ["expiry": 42], ["Expiry": "22:00-07:00"], ["*": "22:00-07:00"],
            ["expiry": "22:00-07:00", "unknown": "00:00-06:00"],
            ["expiry": "22:00-07:00", "platformSignIn": "never"],
            ["expiry": "22:00-22:00"], ["expiry": "24:00-06:00"], ["expiry": "22:00-07:60"],
            ["expiry": "2:00-07:00"], ["expiry": "22:00-7:00"], ["expiry": "22-00-07:00"],
            ["expiry": "22:00-07:00\n"], ["expiry": "22:00–07:00"], ["expiry": "２２:00-07:00"]
        ]
        for value in invalid {
            let p = policy([.notifications: true, .quietHours: value])
            #expect(p.invalid == [.quietHours] && p.quietHours.isEmpty)
            #expect(p.notificationsEnabled == false && p.readOnly && !p.allowsExport && !p.allowsNetwork)
        }
    }

    @Test func platformThresholdRequiresAnIntegerInRange() {
        let local = policy([:])
        #expect(local.platformFailureThreshold == 1 && local.quietHours.isEmpty)
        for value in [1, 2, 12] {
            let p = policy([.platformThreshold: value])
            #expect(p.platformFailureThreshold == value && p.invalid.isEmpty && p.notificationsEnabled == nil)
        }
        let invalid: [Any] = [0, -1, 13, true, "3", 3.0, NSNull(), NSNumber(value: UInt64.max)]
        for value in invalid {
            let p = policy([.notifications: true, .platformThreshold: value])
            #expect(p.invalid == [.platformThreshold] && p.notificationsEnabled == false)
            #expect(p.readOnly && !p.allowsTicketRenewal && !p.allowsExport && !p.allowsNetwork)
        }
    }

    @Test func summaryReportsOnlyTheActiveUpdaterAndChannel() throws {
        func effective(_ values: [ManagedPolicy.Key: Any]) throws -> [String: Any] {
            let json = try policy(values).summaryJSON()
            let report = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try #require(report["effective"] as? [String: Any])
        }

        let managed = try effective([.updateManagement: "intune", .updateChannel: "rc"])
        #expect(managed["updateManagement"] as? String == "intune")
        #expect(managed["updateChannel"] == nil)
        for values: [ManagedPolicy.Key: Any] in [
            [.updateManagement: "unknown", .updateChannel: "stable"],
            [.updateManagement: "sparkle", .updateChannel: "beta"]
        ] {
            let invalid = try effective(values)
            #expect(invalid["updateManagement"] as? String == "disabled")
            #expect(invalid["updateChannel"] == nil)
        }
        let active = try effective([.updateManagement: "sparkle", .updateChannel: "rc", .readOnly: true])
        #expect(active["updateManagement"] as? String == "sparkle")
        #expect(active["updateChannel"] as? String == "rc")
    }

    @Test func summaryReportsPolicyFactsWithoutPrivateValues() throws {
        let p = policy([.applications: ["com.private.Client": "PRIVATE.EXAMPLE"], .realm: "PRIVATE.EXAMPLE",
                        .network: false, .renewal: true, .updateChannel: "rc", .expiryWarning: 5,
                        .quietHours: ["platformSignIn": "22:15-05:19"], .platformThreshold: 3])
        let json = try p.summaryJSON()
        #expect(!json.lowercased().contains("private"))
        #expect(!json.contains("platformSignIn") && !json.contains("22:15") && !json.contains("05:19"))
        let report = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let settings = try #require(report["settings"] as? [String: String])
        #expect(report["schemaVersion"] as? Int == 1 && report["valid"] as? Bool == true)
        #expect(Set(settings.keys) == Set(ManagedPolicy.Key.allCases.map(\.rawValue)))
        #expect(settings["ManagedPreferredRealm"] == "forced" && settings["ManagedAllowExport"] == "unmanaged")
        let effective = try #require(report["effective"] as? [String: Any])
        #expect(effective["applicationsRestricted"] as? Bool == true)
        #expect(effective["ticketRenewalAllowed"] as? Bool == true && effective["networkChecksAllowed"] as? Bool == false)
        #expect(effective["updateChannel"] as? String == "rc" && effective["expiryWarningMinutes"] as? Int == 5)
        #expect(effective["quietHoursConfigured"] as? Bool == true && effective["platformFailureThreshold"] as? Int == 3)
        #expect(effective["notificationsEnabled"] == nil)

        let bad = try policy([.updateManagement: "private.example", .applications: ["secret-key": 123]]).summaryJSON()
        #expect(!bad.contains("private") && !bad.contains("secret-key"))
        let invalid = try #require(JSONSerialization.jsonObject(with: Data(bad.utf8)) as? [String: Any])
        #expect(invalid["valid"] as? Bool == false)
        let flags = try #require(invalid["settings"] as? [String: String])
        #expect(flags["ManagedUpdateManagement"] == "invalid" && flags["ManagedAllowedApplications"] == "invalid")
    }
}
