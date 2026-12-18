import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct SoftwareSnapshotTests {
    private typealias Object = [String: Any]
    private let normal = ManagedPolicy { _ in nil }

    private func validation() throws -> SupportBundle {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var timeline = DiagnosticTimeline()
        timeline.record(.diagnostics, tickets: [], previous: nil, session: TicketSession(readOnly: true),
                        at: date, running: 6)
        let status = PlatformSSOStatus.parse("Synthetic unavailable status", now: date)
        return try SupportBundle.validation(timeline: timeline, status: status, review: nil,
                                            startedAt: date, build: "0.7.1fc3", policy: normal)
    }

    private func document(_ bundle: SupportBundle) throws -> Object {
        let value = try JSONSerialization.jsonObject(with: Data(bundle.preview.utf8))
        return try #require(value as? Object)
    }

    @Test func runningProfilesAndSAPNameHintsUseFixedLabelsOnlyOnce() throws {
        var activity = ClientActivity()
        for profile in ClientProfile.allCases {
            activity.observe(bundleID: profile.identity.bundleID.uppercased(), names: ["Private display name"])
        }
        activity.observe(bundleID: nil, names: ["SAP GUI for Java 8.10", "Secure Login Client 3.0"])
        activity.observe(bundleID: "com.sap.SecureLoginClient", names: [])
        let snapshot = SoftwareSnapshot(activity: activity, installedBundleIDs: ["COM.SAP.SECURELOGINCLIENT"])
        let clients = snapshot.products.filter { $0.name != ClientActivity.loginClientName }
        #expect(clients.map(\.name).sorted() == ClientProfile.allCases.map(\.rawValue).sorted())
        #expect(clients.allSatisfy { $0.running && $0.installed == nil && !$0.category.isEmpty })
        let helpers = snapshot.products.filter { $0.name == ClientActivity.loginClientName }
        #expect(helpers.count == 1)
        let helper = try #require(helpers.first)
        #expect(helper.running && helper.installed == true)

        var namesOnly = ClientActivity()
        namesOnly.observe(bundleID: nil, names: ["SAPGUI", "Secure Login Client 3.0"])
        let hinted = SoftwareSnapshot(activity: namesOnly, installedBundleIDs: [])
        #expect(hinted.products.map(\.name).sorted() == ["SAP GUI", "SAP Secure Login Client"])
        #expect(hinted.products.allSatisfy { $0.running })
    }

    @Test func mergesKnownAliasesAndDistinguishesRunningFromInstalled() throws {
        var activity = ClientActivity()
        activity.observe(bundleID: "com.okta.mobile", names: [])
        activity.observe(bundleID: "COM.VMWARE.HUB.MAC", names: [])
        activity.observe(bundleID: "io.tailscale.ipn.macsys", names: [])
        let installed: Set<String> = ["COM.MICROSOFT.COMPANYPORTALMAC", "com.ws1.hub.mac",
                                      "com.wireguard.macos", "io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"]
        let snapshot = SoftwareSnapshot(activity: activity, installedBundleIDs: installed)
        let expected: [(String, Bool, Bool)] = [
            ("Microsoft Company Portal", false, true), ("Okta Verify", true, false),
            ("Workspace ONE Intelligent Hub", true, true), ("WireGuard", false, true),
            ("Tailscale", true, true)
        ]
        #expect(snapshot.products.count == expected.count)
        for (name, running, found) in expected {
            let row = try #require(snapshot.products.first { $0.name == name })
            #expect(row.running == running && row.installed == found)
        }
    }

    @Test func unrelatedApplicationsAndLookalikeIdentifiersCannotAddProducts() {
        var activity = ClientActivity()
        let unrelated: Set<String> = ["com.apple.Safari.helper", "company.com.okta.mobile",
                                      "com.microsoft.CompanyPortalMac.ssoextension", "io.tailscale.ipn.macos.extra",
                                      "com.sap.secureloginclient.backup", "org.example.private"]
        for id in unrelated {
            activity.observe(bundleID: id, names: ["Safari", "Okta Verify", "WireGuard", "SAPGUI Manual"])
        }
        let snapshot = SoftwareSnapshot(activity: activity, installedBundleIDs: unrelated)
        #expect(snapshot.products.isEmpty)
    }

    @Test func installationChecksAreLimitedToSSOAndVPNProducts() {
        let ids = Set(SoftwareSnapshot.installationIDs)
        let snapshot = SoftwareSnapshot(activity: ClientActivity(), installedBundleIDs: ids)
        #expect(snapshot.products.allSatisfy { !$0.running && $0.installed == true })
        #expect(Set(snapshot.products.map(\.category)) == ["SSO", "VPN"])
        #expect(Set(snapshot.products.map(\.name)).count == snapshot.products.count)
        let queries = Set(ids.map { $0.lowercased() })
        for profile in ClientProfile.allCases {
            #expect(!queries.contains(profile.identity.bundleID.lowercased()))
        }
    }

    @Test func optInAddsOnlyTheApprovedProductsToAFrozenValidationReport() throws {
        let original = try validation()
        let initialPreview = original.preview
        let before = try document(original)
        let originalDetail = try #require(before["validation"] as? Object)
        #expect(originalDetail["software"] == nil)
        var activity = ClientActivity()
        activity.observe(bundleID: "com.apple.Safari", names: ["/Users/private/Browser.app", "Private Browser"])
        activity.observe(bundleID: "org.example.private", names: ["Internal client", "Microsoft Edge"])
        let snapshot = SoftwareSnapshot(activity: activity, installedBundleIDs: ["com.wireguard.macos"])
        let optedIn = try original.including(software: snapshot, policy: normal)
        #expect(original.preview == initialPreview)
        let after = try document(optedIn)
        #expect(after["schemaVersion"] as? Int == 2)
        #expect(after["observations"] as? [String] == before["observations"] as? [String])
        var detail = try #require(after["validation"] as? Object)
        let software = try #require(detail["software"] as? Object)
        detail["software"] = nil
        #expect(NSDictionary(dictionary: detail).isEqual(to: originalDetail))
        let rows = try #require(software["products"] as? [Object])
        #expect(rows.compactMap { $0["name"] as? String }.sorted() == ["Safari", "WireGuard"])
        let safari = try #require(rows.first { $0["name"] as? String == "Safari" })
        #expect(Set(safari.keys) == ["name", "category", "running"])
        let vpn = try #require(rows.first { $0["name"] as? String == "WireGuard" })
        #expect(Set(vpn.keys) == ["name", "category", "running", "installed"])
        for secret in ["Users", "private", "Private Browser", "Internal client", "Microsoft Edge",
                       "com.apple", "com.wireguard", "org.example"] {
            #expect(!optedIn.preview.contains(secret))
        }
    }

    @Test func settingsAreIndependentOfSoftwareAndContainOnlySafeFields() throws {
        let original = try validation()
        let settings = SharedKerberosSettings.collect { command in
            if case .configuredRealms = command { return #"["PRIVATE.EXAMPLE"]"# }
            return #"{"usePlatformSSOTGT":true,"performKerberosOnly":false,"preferredKDCs":["kkdcp://private.example/path"],"upn":"private-user"}"#
        }
        let snapshot = SoftwareSnapshot(activity: ClientActivity(), installedBundleIDs: ["com.okta.mobile"])
        for software in [nil, snapshot] {
            let before = try original.including(software: software, policy: normal)
            let detail = try #require(try document(before)["validation"] as? Object)
            #expect(detail["sharedKerberosSettings"] == nil)
            let optedIn = try before.including(software: software, sharedSettings: settings, policy: normal)
            let after = try #require(try document(optedIn)["validation"] as? Object)
            #expect((after["software"] != nil) == (software != nil))
            let shared = try #require(after["sharedKerberosSettings"] as? Object)
            let realms = try #require(shared["realms"] as? [Object])
            let realm = try #require(realms.first)
            #expect(realm["label"] as? String == "Other realm 1")
            let flags = try #require(realm["reported"] as? Object)
            #expect(Set(flags.keys) == ["usePlatformSSOTGT", "performKerberosOnly", "preferredKDCCount"])
            #expect(flags["usePlatformSSOTGT"] as? Bool == true)
            #expect(flags["performKerberosOnly"] as? Bool == false)
            #expect(flags["preferredKDCCount"] as? Int == 1)
            for value in ["private", "kkdcp", "upn", "preferredKDCs"] {
                #expect(!optedIn.preview.lowercased().contains(value.lowercased()))
            }
            let restored = try optedIn.including(policy: normal)
            #expect(restored.preview == original.preview)
        }
    }

    @Test func standardBundlesAndRestrictedPoliciesCannotIncludeAdditionalChecks() throws {
        let snapshot = SoftwareSnapshot(activity: ClientActivity(), installedBundleIDs: ["com.okta.mobile"])
        let settings = SharedKerberosSettings.collect { _ in "[]" }
        for redacted in [false, true] {
            let bundle = try SupportBundle(timeline: DiagnosticTimeline(), redacted: redacted)
            #expect(throws: (any Error).self) { try bundle.including(software: snapshot, policy: normal) }
            #expect(throws: (any Error).self) { try bundle.including(sharedSettings: settings, policy: normal) }
        }
        let original = try validation()
        let denied = ManagedPolicy { $0 == .export ? false : nil }
        let summaryOnly = ManagedPolicy { $0 == .redactedExport ? true : nil }
        for policy in [denied, summaryOnly] {
            #expect(throws: (any Error).self) { try original.including(software: snapshot, policy: policy) }
            #expect(throws: (any Error).self) { try original.including(sharedSettings: settings, policy: policy) }
        }
    }
}
