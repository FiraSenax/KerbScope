import Foundation
import KerbSwitchCore
import Testing

@Suite struct TicketSessionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let cloudRealm = "KERBEROS.MICROSOFTONLINE.COM"
    private let session = TicketSession(preferred: "work.example")

    private func ticket(_ cache: String, realm: String = "WORK.EXAMPLE", active: Bool = false,
                        expired: Bool = false, remaining: TimeInterval = 3600, user: String? = nil) -> Credential {
        Credential(rawPrincipal: "\(user ?? cache)@\(realm)", cacheName: cache, isDefault: active,
                   isExpired: expired, expires: now.addingTimeInterval(remaining))
    }

    private var cloud: Credential { ticket("cloud", realm: cloudRealm, active: true) }
    private var work: Credential { ticket("work") }
    private var activeWork: Credential { ticket("work", active: true) }

    /// Every session test injects both operations, including cases where no write is expected.
    private func withoutWrite(_ state: TicketSession, _ request: TicketSession.Request,
                              _ tickets: [Credential]) -> TicketSession.Result {
        var reads = 0
        let result = state.run(request, list: { reads += 1; return tickets },
                               setDefault: { _ in Issue.record("Unexpected ticket switch") }, now: { now })
        #expect(reads == 1)
        #expect(!result.attempted)
        #expect(!result.confirmedSwitch)
        return result
    }

    private func withWrite(_ state: TicketSession, _ request: TicketSession.Request,
                           before: [Credential], target: Credential, after: [Credential]) -> TicketSession.Result {
        var calls: [String] = []
        let result = state.run(request, list: {
            calls.append("list")
            return calls.count == 1 ? before : after
        }, setDefault: { selected in
            calls.append("switch")
            #expect(selected == target)
        }, now: { calls.count == 1 ? now : now.addingTimeInterval(1) })
        #expect(calls == ["list", "switch", "list"])
        #expect(result.attempted)
        #expect(result.before == before)
        return result
    }

    @Test func launchRejectsMissingConfigurationAndUnavailableTickets() {
        for realm: String? in [nil, "", "  \t"] {
            let state = TicketSession(preferred: realm)
            #expect(withoutWrite(state, .launch, [cloud, work]).issue == .kerberos(.invalidRealm))
        }
        #expect(withoutWrite(session, .launch, []).issue == .kerberos(.preferredMissing))
        #expect(withoutWrite(session, .launch, [cloud]).issue == .kerberos(.preferredMissing))
        let expired = [cloud, ticket("old", expired: true), ticket("stale", remaining: 0)]
        #expect(withoutWrite(session, .launch, expired).issue == .kerberos(.preferredExpired))
    }

    @Test func launchNeverGuessesBetweenAccountsAndKeepsTheActiveChoiceForReview() {
        let ambiguous = [cloud, ticket("alice"), ticket("bob")]
        #expect(withoutWrite(session, .launch, ambiguous).issue == .kerberos(.ambiguousRealm))
        let active = [ticket("alice"), ticket("bob", active: true)]
        let result = withoutWrite(session, .launch, active)
        #expect(result.issue == nil)
        #expect(result.before == active)
        #expect(result.current == active)
    }

    @Test func inconsistentSnapshotsBlockEverySwitchPath() {
        let state = TicketSession(preferred: "work.example", automatic: true)
        for request in [TicketSession.Request.launch, .maintain, .select(work, minutes: nil)] {
            let result = withoutWrite(state, request, [cloud, activeWork])
            #expect(result.issue == .kerberos(.invalidSnapshot))
            #expect(result.before == nil && result.current == nil)
            #expect(result.session == state)
        }
    }

    @Test func launchRespectsActiveAndPendingTemporarySelections() {
        var state = session
        for cache in ["cloud", "removed", "work"] {
            state.temporary = TemporarySwitch(cacheName: cache, expiresAt: now.addingTimeInterval(60))
            #expect(withoutWrite(state, .launch, [cloud, work]).issue == .temporaryConflict)
        }
        #expect(withoutWrite(state, .launch, [activeWork]).issue == nil)
        state.temporary = TemporarySwitch(cacheName: "cloud", expiresAt: now, returnCacheName: "work")
        let pending = withoutWrite(state, .launch, [cloud, work])
        #expect(pending.issue == .temporaryConflict)
        #expect(pending.session == state)
    }

    @Test func observationsNeverTriggerMaintenance() {
        var automatic = session
        automatic.automatic = true
        var due = session
        due.temporary = TemporarySwitch(cacheName: "cloud", expiresAt: now, returnCacheName: "work")
        for state in [automatic, due] {
            let result = withoutWrite(state, .observe, [cloud, work])
            #expect(result.issue == nil)
            #expect(result.before == [cloud, work])
            #expect(result.current == result.before)
            #expect(result.session == state)
        }
    }

    @Test func readOnlyPausesAutomationAndBlocksExplicitChangesEvenWhenReturnIsDue() {
        let due = TemporarySwitch(cacheName: "cloud", expiresAt: now, returnCacheName: "work")
        for state in [TicketSession(preferred: "work.example", automatic: true, readOnly: true),
                      TicketSession(preferred: "work.example", temporary: due, readOnly: true)] {
            for request in [TicketSession.Request.observe, .maintain, .endTemporary, .launch,
                            .select(work, minutes: nil), .select(work, minutes: 15)] {
                let result = withoutWrite(state, request, [cloud, work])
                let observation = request == .observe || request == .maintain
                #expect(result.issue == (observation ? nil : .readOnly))
                #expect(result.before == [cloud, work])
                #expect(result.current == result.before)
                #expect(result.session == state)
            }
        }
    }

    @Test func checkedLaunchCanSwitchOnceWithAutomationOff() {
        let list = [cloud, ticket("old", expired: true), work]
        let result = withWrite(session, .launch, before: list, target: work, after: [activeWork])
        #expect(result.confirmedSwitch)
        #expect(result.current == [activeWork])
        #expect(result.session == session)
    }

    @Test func launchRequiresSameValidCacheAndAccountOnSecondRead() {
        let target = ticket("work", remaining: 1)
        let outcomes: [[Credential]] = [
            [], [cloud, target], [ticket("other", active: true)],
            [ticket("work", realm: "OTHER.EXAMPLE", active: true)],
            [ticket("work", active: true, user: "other")],
            [ticket("work", active: true, remaining: 1)]
        ]
        for after in outcomes {
            let result = withWrite(session, .launch, before: [cloud, target], target: target, after: after)
            #expect(result.issue == .kerberos(.notConfirmed))
            #expect(!result.confirmedSwitch)
            #expect(result.current == after)
        }
        let invalid = withWrite(session, .launch, before: [cloud, work], target: work, after: [cloud, activeWork])
        #expect(invalid.issue == .kerberos(.invalidSnapshot))
        #expect(invalid.current == nil)
    }

    @Test func manualSelectionRequiresTheSameAccountAndCommitsOnlyAfterVerification() {
        let state = TicketSession(preferred: cloudRealm)
        let request = TicketSession.Request.select(work, minutes: nil)
        for changed in [ticket("work", user: "other"), ticket("work", expired: true), ticket("new")] {
            #expect(withoutWrite(state, request, [cloud, changed]).issue == .unavailable)
        }
        let before = [cloud, work]
        let ignored = withWrite(state, request, before: before, target: work, after: before)
        #expect(ignored.session == state)
        #expect(ignored.issue == .kerberos(.notConfirmed))
        let confirmed = withWrite(state, request, before: before, target: work, after: [activeWork])
        #expect(confirmed.confirmedSwitch)
        #expect(confirmed.session.preferred == work.realm)
        #expect(confirmed.session.temporary == nil)
        let alreadyActive = withoutWrite(state, .select(activeWork, minutes: nil), [activeWork])
        #expect(alreadyActive.session.preferred == work.realm)
        #expect(alreadyActive.issue == nil)
    }

    @Test func temporaryTimerRequiresVerificationAndCannotOutliveTheTicket() {
        let state = TicketSession(preferred: cloudRealm)
        let short = ticket("work", remaining: 120)
        let request = TicketSession.Request.select(short, minutes: 15)
        #expect(withoutWrite(state, request, [short]).issue == .unavailable)
        let before = [cloud, short]
        let ignored = withWrite(state, request, before: before, target: short, after: before)
        #expect(ignored.issue == .kerberos(.notConfirmed))
        #expect(ignored.session == state)
        let confirmed = withWrite(state, request, before: before, target: short,
                                  after: [ticket("work", active: true, remaining: 120)])
        #expect(confirmed.confirmedSwitch)
        #expect(confirmed.session.preferred == state.preferred)
        #expect(confirmed.session.temporary == TemporarySwitch(selected: short,
                expiresAt: now.addingTimeInterval(120), previous: cloud))
    }

    @Test func reusedCacheNamesCannotChangeTheAccountOfATemporarySwitchOrReturn() throws {
        let selection = TemporarySwitch(selected: cloud, expiresAt: now.addingTimeInterval(60), previous: work)
        let stored = try JSONEncoder().encode(selection)
        #expect(!String(decoding: stored, as: UTF8.self).contains(cloud.rawPrincipal))
        let restored = try JSONDecoder().decode(TemporarySwitch.self, from: stored)
        let state = TicketSession(preferred: work.realm, temporary: restored)
        let replacement = ticket("cloud", realm: cloudRealm, user: "different")
        #expect(withoutWrite(state, .maintain, [replacement, activeWork]).session.temporary == nil)
        let wrongReturn = ticket("work", user: "different")
        #expect(withoutWrite(state, .endTemporary, [cloud, wrongReturn]).issue == .previousUnavailable)
        let retry = withWrite(state, .endTemporary, before: [cloud, work], target: work, after: [cloud, work])
        #expect(withoutWrite(retry.session, .maintain, [cloud, wrongReturn]).issue == .previousUnavailable)
    }

    @Test func automaticExpiryResumesPreferredRealmAndPreservesBothSnapshots() {
        let override = TemporarySwitch(cacheName: "cloud", expiresAt: now, returnCacheName: "another")
        let state = TicketSession(preferred: "work.example", automatic: true, temporary: override)
        let result = withWrite(state, .maintain, before: [cloud, work], target: work, after: [activeWork])
        #expect(result.confirmedSwitch)
        #expect(result.current == [activeWork])
        #expect(result.session.temporary == nil)
        #expect(result.session.automatic)
        #expect(result.session.preferred == state.preferred)
    }

    @Test func failedEarlyReturnRemainsDueAndManualRestoreRetriesOnlyWhileAppropriate() {
        let selection = TemporarySwitch(cacheName: "cloud", expiresAt: now.addingTimeInterval(600),
                                        returnCacheName: "work")
        let state = TicketSession(preferred: "work.example", temporary: selection)
        let before = [cloud, work]
        let ignored = withWrite(state, .endTemporary, before: before, target: work, after: before)
        #expect(ignored.issue == .kerberos(.notConfirmed))
        #expect(ignored.session.temporary?.expiresAt == now)
        let retry = withWrite(ignored.session, .maintain, before: before, target: work, after: [activeWork])
        #expect(retry.confirmedSwitch)
        #expect(retry.session == session)
        let unavailable = withoutWrite(ignored.session, .maintain, [cloud])
        #expect(unavailable.issue == .previousUnavailable)
        #expect(unavailable.session.temporary == nil)
        let newer = withoutWrite(ignored.session, .maintain, [work, ticket("new", active: true)])
        #expect(newer.issue == nil)
        #expect(newer.session.temporary == nil)
    }

    @Test func processErrorsPreserveLastKnownInformationWithoutReportingSuccess() {
        let read = session.run(.launch, list: { throw KerberosError.readFailed },
                               setDefault: { _ in Issue.record("Switch after failed read") }, now: { now })
        #expect(read.issue == .kerberos(.readFailed))
        #expect(!read.attempted && read.before == nil && read.current == nil)
        let write = session.run(.launch, list: { [cloud, work] },
                                setDefault: { _ in throw KerberosError.switchFailed }, now: { now })
        #expect(write.issue == .kerberos(.switchFailed))
        #expect(write.attempted && !write.confirmedSwitch)
        #expect(write.before == [cloud, work] && write.current == nil)
        var switched = false
        let verify = session.run(.launch, list: {
            if switched { throw KerberosError.timedOut }
            return [cloud, work]
        }, setDefault: { _ in switched = true }, now: { now })
        #expect(verify.issue == .kerberos(.timedOut))
        #expect(verify.attempted && !verify.confirmedSwitch)
        #expect(verify.before == [cloud, work] && verify.current == nil)
    }
}
