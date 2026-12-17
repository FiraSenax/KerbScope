import Foundation
@testable import KerbScopeCore
import Testing

@Suite struct ManagedPolicyTests {
    private func policy(_ values: [ManagedPolicy.Key: Any]) -> ManagedPolicy {
        ManagedPolicy { values[$0] }
    }

    @Test func noManagementPreservesExistingChoices() {
        let p = policy([:])
        #expect(p.keys.isEmpty && p.invalid.isEmpty)
        #expect(p.automatic == nil && p.preferredRealm == nil)
        #expect(p.permitsSelection(in: "REALM") && p.allowsExport && p.allowsNetwork)
        #expect(p.pollInterval(paused: false, active: false) == 120)
        #expect(p.pollInterval(paused: false, active: true) == 30)
        #expect(p.pollInterval(paused: true, active: true) == 15)
    }

    @Test func realmIsExactAndAutomationRequiresBothSettings() {
        let p = policy([.realm: "corp.example", .automatic: true, .interval: 90])
        #expect(p.permitsSelection(in: "CORP.EXAMPLE"))
        #expect(!p.permitsSelection(in: "other.corp.example"))
        #expect(!policy([.realm: "k.example"]).permitsSelection(in: "K.example"))
        #expect(p.automatic == true)
        #expect(p.pollInterval(paused: false, active: true) == 90)
        #expect(p.pollInterval(paused: true, active: true) == 15)
        #expect(policy([.realm: "CORP.EXAMPLE"]).automatic == false)
        #expect(policy([.automatic: false]).automatic == false)
        #expect(policy([.automatic: true]).invalid == [.automatic])
    }

    @Test func independentRestrictionsApplyToEveryEntryPoint() {
        let p = policy([.network: false, .export: false, .readOnly: false])
        #expect(p.invalid.isEmpty && !p.readOnly && !p.allowsExport && !p.allowsNetwork)
        let locked = policy([.realm: "corp.example", .automatic: true, .readOnly: true])
        #expect(!locked.permitsSelection(in: "corp.example"))
        #expect(locked.allowsExport && locked.allowsNetwork)
    }

    @Test func managedReadOnlyIsIndependentOfTheUserDiagnosticSession() {
        let p = policy([.readOnly: true, .interval: 90])
        let settings = TicketSession(preferred: "WORK.EXAMPLE", automatic: true, management: p)
        #expect(!settings.readOnly)
        #expect(p.pollInterval(paused: false, active: true) == 90)
        let work = Credential(rawPrincipal: "a@WORK.EXAMPLE", cacheName: "one", isDefault: false,
                              isExpired: false, expires: .distantFuture)
        var writes = 0
        for action: TicketSession.Request in [.observe, .maintain, .launch, .endTemporary,
                                               .select(work, minutes: nil), .select(work, minutes: 15)] {
            let result = settings.run(action, list: { [work] }, setDefault: { _ in writes += 1 })
            #expect(result.current == [work] && !result.attempted)
            if action != .observe && action != .maintain { #expect(result.issue == .kerberos(.managed)) }
        }
        #expect(writes == 0)
    }

    @Test func managedTargetOverridesTheUserPreferenceAndSuspendsTimers() {
        let p = policy([.realm: "WORK.EXAMPLE", .automatic: true])
        let timer = TemporarySwitch(cacheName: "two", expiresAt: .distantFuture)
        let settings = TicketSession(preferred: "OTHER.EXAMPLE", temporary: timer, management: p)
        #expect(settings.preferred == "WORK.EXAMPLE" && settings.automatic && settings.temporary == nil)
        let work = Credential(rawPrincipal: "a@WORK.EXAMPLE", cacheName: "one", isDefault: false,
                              isExpired: false, expires: .distantFuture)
        let other = Credential(rawPrincipal: "a@OTHER.EXAMPLE", cacheName: "two", isDefault: true,
                               isExpired: false, expires: .distantFuture)
        for action: TicketSession.Request in [.select(other, minutes: nil), .select(work, minutes: 15)] {
            let result = settings.run(action, list: { [work, other] }, setDefault: { _ in Issue.record("Unexpected switch") })
            #expect(!result.attempted && result.issue == .kerberos(.managed))
        }
    }

    @Test func invalidTypesAndOutOfRangeValuesFailClosed() {
        for values: [ManagedPolicy.Key: Any] in [
            [.readOnly: "false"], [.export: 1], [.network: 0], [.automatic: "true"],
            [.realm: "REALM"], [.realm: "bad.example\n"], [.realm: "a..b"], [.realm: NSNull()],
            [.interval: "60"], [.interval: 60.0], [.interval: 14], [.interval: 301], [.interval: true]
        ] {
            let p = policy(values)
            #expect(p.invalid == Set(values.keys))
            #expect(!p.permitsSelection(in: "CORP.EXAMPLE"))
            #expect(!p.allowsExport && !p.allowsNetwork && p.automatic == false)
        }
        for seconds in [15, 300] { #expect(policy([.interval: seconds]).interval == seconds) }
    }
}

@Suite struct ManagedProfileTests {
    @Test func templatesContainTheSameSafePilot() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/management")
        let fragment = try String(contentsOf: root.appendingPathComponent("Intune.xml"), encoding: .utf8)
        let intune = Data(("<plist version=\"1.0\"><dict>" + fragment + "</dict></plist>").utf8)
        let jamf = try Data(contentsOf: root.appendingPathComponent("Jamf.plist"))
        for data in [jamf, intune] {
            let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
            let values = try #require(raw as? [String: Any])
            let policy = ManagedPolicy { values[$0.rawValue] }
            #expect(policy.keys.count == 5 && values.count == 5)
            #expect(policy.invalid.isEmpty && policy.readOnly && policy.automatic == false)
            #expect(!policy.allowsNetwork && policy.allowsExport && policy.interval == 60)
            #expect(policy.preferredRealm == nil)
        }
    }
}
