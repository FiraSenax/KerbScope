import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct ManagedLaunchTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let client = "org.example.TestApp"
    let cache = "API:12345678-ABCD-4321-9ABC-123456789012"

    private func session(renewal: Bool = true) -> TicketSession {
        let fields: [ManagedPolicy.Key: Any] = [
            .applications: [client: "WORK.EXAMPLE"], .network: false, .renewal: renewal
        ]
        return TicketSession(preferred: "work.example", management: ManagedPolicy { fields[$0] })
    }

    private func ticket(_ account: String = "alice", active: Bool = true, lifetime: Double = 3600,
                        realm: String = "WORK.EXAMPLE") -> Credential {
        Credential(rawPrincipal: account + "@" + realm, cacheName: cache, isDefault: active,
                   isExpired: false, expires: now.addingTimeInterval(lifetime))
    }

    @Test func managedLaunchChecksIdentityBeforeAnyWrite() throws {
        let state = session()
        let original = ticket(active: false)
        let plan = try state.renewalPlan(in: [original], at: now)
        let replacement = ticket(active: false, lifetime: 7200)
        let expiry = try #require(replacement.expires)
        let requests: [TicketSession.Request] = [.launch, .launchRenewed(plan, expiry: expiry)]
        for request in requests {
            for id in [nil, "org.example.Unlisted", "ORG.EXAMPLE.TESTAPP"] {
                let result = state.run(request, launchBundleID: id, list: { [replacement] },
                                       setDefault: { _ in Issue.record("Blocked app switched the cache") }, now: { now })
                #expect(result.issue == .kerberos(.managed))
                #expect(!result.attempted)
            }
        }
        let valid = state.run(.launch, launchBundleID: client, list: { [ticket()] },
                              setDefault: { _ in Issue.record("Unexpected write") }, now: { now })
        #expect(valid.issue == nil)
        #expect(throws: KerberosError.managed) {
            try session(renewal: false).renewalPlan(in: [ticket()], at: now)
        }
    }

    @Test @MainActor func changedDefaultDuringSignatureCheckBlocksBothLaunchPaths() async throws {
        let state = session()
        let initial = ticket()
        let path = URL(fileURLWithPath: "/Applications/Example.app")
        for renewedUntil in [nil, initial.expires] {
            for change in [false, true] {
                var active = initial
                var order: [String] = []
                do {
                    let result = try await state.verifiedLaunchURL(
                        bundleID: client, ticket: initial, renewedUntil: renewedUntil,
                        verify: {
                            order.append("verify")
                            await Task.yield()
                            if change { active = ticket("bob") }
                            return path
                        },
                        observe: {
                            order.append("observe")
                            return state.run(.observe, list: { [active] },
                                             setDefault: { _ in Issue.record("Unexpected write") })
                        }, now: { now })
                    #expect(!change && result == path)
                } catch KerberosError.notConfirmed {
                    #expect(change)
                }
                #expect(order == ["verify", "observe"])
            }
        }
    }

    @Test @MainActor func renewedExpiryAndPolicyMustStillMatch() async throws {
        let state = session()
        let active = ticket()
        let expiry = try #require(active.expires)
        for (latest, sample) in [(state, ticket(lifetime: 4000)), (session(renewal: false), active)] {
            do {
                _ = try await state.verifiedLaunchURL(
                    bundleID: client, ticket: active, renewedUntil: expiry,
                    verify: { URL(fileURLWithPath: "/Applications/Example.app") },
                    observe: { latest.run(.observe, list: { [sample] }, setDefault: { _ in Issue.record("Unexpected write") }) },
                    now: { now })
                Issue.record("Changed launch context must fail closed")
            } catch KerberosError.notConfirmed {}
        }
    }

    @Test func policyCommandAcceptsNoAdditionalArguments() {
        #expect(CommandLineMode(arguments: ["--policy"]) == .policy)
        #expect(CommandLineMode(arguments: ["--policy", "example.org"]) == .invalid)
        #expect(CommandLineMode(arguments: ["--policy", "--diagnose"]) == .invalid)
    }
}
