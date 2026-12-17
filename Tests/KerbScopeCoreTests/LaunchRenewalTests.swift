import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct LaunchRenewalTests {
    private let session = TicketSession(preferred: "work.example")
    private let now = KlistParser.date("20270120120000")!
    private let workID = "API:12345678-ABCD-4321-9ABC-123456789012"
    private let otherID = "API:87654321-ABCD-4321-9ABC-123456789012"
    private var later: Date { now.addingTimeInterval(7200) }
    private var cloud: Credential {
        ticket("user@CLOUD.EXAMPLE", cache: "API:AAAAAAAA-1111-2222-3333-BBBBBBBBBBBB", active: true)
    }

    private func ticket(_ account: String = "user@WORK.EXAMPLE", cache: String? = nil,
                        active: Bool = false, life: TimeInterval = 3600) -> Credential {
        Credential(rawPrincipal: account, cacheName: cache ?? workID, isDefault: active,
                   isExpired: life <= 0, expires: now.addingTimeInterval(life))
    }

    private var report: String {
        """
        {"version":1,"cache":"\(workID)","principal":"user@WORK.EXAMPLE","tickets":[
          {"Principal":"krbtgt/WORK.EXAMPLE@WORK.EXAMPLE","Flags":"FRIA",
           "Issued":"20270120110000","Expires":"20270120130000"}]}
        """
    }

    @Test func planningHonorsRestrictionsAndRequiresAnUnambiguousSupportedTicket() {
        let offline = ManagedPolicy { $0 == .network ? false : nil }
        let temporary = TemporarySwitch(cacheName: workID, expiresAt: later)
        for state in [TicketSession(), TicketSession(preferred: "work.example", readOnly: true),
                      TicketSession(preferred: "work.example", management: offline),
                      TicketSession(preferred: "work.example", temporary: temporary)] {
            #expect(throws: (any Error).self) { try state.renewalPlan(in: [ticket(active: true)], at: now) }
        }
        for tickets in [[cloud], [cloud, ticket(life: 0)], [cloud, ticket(cache: "FILE:/tmp/example")],
                        [cloud, ticket(), ticket("second@WORK.EXAMPLE", cache: otherID)], [cloud, ticket(active: true)]] {
            #expect(throws: (any Error).self) { try session.renewalPlan(in: tickets, at: now) }
        }
    }

    @Test func renewsOnlyTheApprovedWorkCacheBeforeSwitching() throws {
        var snapshot = [cloud, ticket()]
        let plan = try session.renewalPlan(in: snapshot, at: now)
        #expect(plan.ticket == ticket())
        var calls: [String] = []
        let outcome = TicketRenewal.run(plan.ticket, launch: plan, list: { snapshot }, details: { id in
            #expect(id == workID)
            return report
        }, renew: { id in
            #expect(id == workID)
            calls.append("renew")
            snapshot = [cloud, ticket(life: 7200)]
        }, allowed: { true }, now: { now })
        try #require(outcome == .renewed(later))
        let result = session.run(.launchRenewed(plan, expiry: later), list: { snapshot }, setDefault: { target in
            #expect(target == ticket(life: 7200))
            calls.append("switch")
            snapshot = [ticket(active: true, life: 7200)]
        }, now: { now })
        #expect(calls == ["renew", "switch"])
        #expect(result.confirmedSwitch)
        #expect(result.session == session)
    }

    @Test func changedSelectionDuringInspectionStopsBeforeRenewal() throws {
        let initial = [cloud, ticket()]
        let plan = try session.renewalPlan(in: initial, at: now)
        for changed in [[cloud, ticket(cache: otherID)], [cloud, ticket("other@WORK.EXAMPLE")],
                        [ticket("user@CLOUD.EXAMPLE", cache: otherID, active: true), ticket()],
                        [cloud, ticket(), ticket(cache: otherID)], [ticket(active: true)]] {
            var snapshot = initial
            let result = TicketRenewal.run(plan.ticket, launch: plan, list: { snapshot }, details: { _ in
                snapshot = changed
                return report
            }, renew: { _ in Issue.record("Unexpected renewal") }, allowed: { true }, now: { now })
            if case .renewed = result { Issue.record("Unverified renewal") }
        }
    }

    @Test func launchRejectsChangedSessionDefaultAccountCacheOrExpiry() throws {
        let plan = try session.renewalPlan(in: [cloud, ticket()], at: now)
        let fresh = ticket(life: 7200)
        func blocked(_ state: TicketSession, _ tickets: [Credential], expiry: Date) {
            let result = state.run(.launchRenewed(plan, expiry: expiry), list: { tickets },
                setDefault: { _ in Issue.record("Unexpected switch") }, now: { now })
            #expect(result.issue != nil)
            #expect(!result.attempted)
        }
        for changed in [[cloud, ticket()], [cloud, ticket(life: 7201)], [cloud, ticket(cache: otherID, life: 7200)],
                        [cloud, ticket("other@WORK.EXAMPLE", life: 7200)], [cloud, fresh, ticket(cache: otherID)],
                        [ticket("other@CLOUD.EXAMPLE", cache: otherID, active: true), fresh]] {
            blocked(session, changed, expiry: later)
        }
        blocked(session, [cloud, ticket()], expiry: now.addingTimeInterval(3600))
        blocked(TicketSession(preferred: "cloud.example"), [cloud, fresh], expiry: later)
    }

    @Test func alreadyDefaultRequiresNoSwitch() throws {
        let plan = try session.renewalPlan(in: [ticket(active: true)], at: now)
        let result = session.run(.launchRenewed(plan, expiry: later), list: { [ticket(active: true, life: 7200)] },
            setDefault: { _ in Issue.record("Unexpected switch") }, now: { now })
        #expect(result.issue == nil)
        #expect(!result.attempted)
    }

    @Test func expiryChangeDuringSwitchCannotConfirmLaunch() throws {
        let plan = try session.renewalPlan(in: [cloud, ticket()], at: now)
        var snapshot = [cloud, ticket(life: 7200)]
        let result = session.run(.launchRenewed(plan, expiry: later), list: { snapshot },
            setDefault: { _ in snapshot = [ticket(active: true, life: 3600)] }, now: { now })
        #expect(result.attempted)
        #expect(!result.confirmedSwitch)
        #expect(result.issue == .kerberos(.notConfirmed))
    }
}
