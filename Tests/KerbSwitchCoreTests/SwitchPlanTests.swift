import Foundation
import Testing
import KerbSwitchCore

@Suite struct SwitchPlanTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ticket(_ cache: String, realm: String = "WORK.EXAMPLE", active: Bool = false,
                        expired: Bool = false, remaining: TimeInterval? = 7200) -> Credential {
        Credential(rawPrincipal: "test@\(realm)", cacheName: cache, isDefault: active,
                   isExpired: expired, expires: remaining.map { now.addingTimeInterval($0) })
    }

    private func plan(_ tickets: [Credential], preferred: String? = "work.example", auto: Bool = true,
                      temporary: TemporarySwitch? = nil, at date: Date? = nil) -> SwitchPlan {
        SwitchPlan.evaluate(tickets, preferredRealm: preferred, autoSwitch: auto,
                            temporary: temporary, now: date ?? now)
    }

    @Test func explainsInactiveAndUnavailablePreferences() {
        let current = ticket("other", realm: "OTHER.EXAMPLE", active: true)
        #expect(plan([]) == .noTickets)
        #expect(plan([current], auto: false) == .idle)
        #expect(plan([current], preferred: nil) == .idle)
        #expect(plan([current], preferred: "") == .idle)
        #expect(plan([current]) == .preferredMissing)
        #expect(plan([current, ticket("past", remaining: -1)]) == .preferredExpired)
    }

    @Test func usesBothExpirationSignals() {
        #expect(!ticket("unknown", remaining: nil).isValid(at: now))
        #expect(!ticket("expired", expired: true).isValid(at: now))
        #expect(!ticket("stale", expired: true, remaining: 60).isValid(at: now))
        #expect(!ticket("boundary", remaining: 0).isValid(at: now))
        #expect(ticket("valid", remaining: 1).isValid(at: now))
    }

    @Test func keepsValidDefaultRegardlessOfOrderAndRealmCase() {
        let other = ticket("sameRealm")
        #expect(plan([other, ticket("active", active: true)]) == .preferredActive)
        #expect(plan([ticket("old", active: true, expired: true), other]) == .switchToPreferred(other))
    }

    @Test func waitsForAnExplicitChoiceWhenSeveralCachesMatch() {
        let current = ticket("cloud", realm: "OTHER.EXAMPLE", active: true)
        let first = ticket("first")
        let second = ticket("second")
        #expect(plan([current, first, second]) == .preferredAmbiguous)
        #expect(plan([second, current, first]) == .preferredAmbiguous)
        #expect(plan([current, first, ticket("second", expired: true)]) == .switchToPreferred(first))
    }

    @Test func invalidSnapshotPreventsAutomaticOrTemporarySwitch() {
        let current = ticket("other", realm: "OTHER.EXAMPLE", active: true)
        let preferred = ticket("work")
        let temporary = TemporarySwitch(cacheName: "work", expiresAt: now.addingTimeInterval(60))
        for invalid in [ticket("work", realm: "SECOND.EXAMPLE"), ticket("extra", active: true),
                        ticket("invalid", remaining: nil)] {
            let snapshot = [current, preferred, invalid]
            #expect(plan(snapshot) == .preferredAmbiguous)
            #expect(plan(snapshot, temporary: temporary) == .preferredAmbiguous)
            #expect(!current.isConfirmedDefault(in: snapshot, at: now))
        }
    }

    @Test func temporarySwitchPinsOnlyTheSelectedCache() {
        let temporary = TemporarySwitch(cacheName: "selected", expiresAt: now.addingTimeInterval(60))
        let target = ticket("selected")
        let current = ticket("other", active: true)
        #expect(plan([current, target], temporary: temporary) == .switchToTemporary(target))
        #expect(plan([target], auto: false, temporary: temporary) == .switchToTemporary(target))
        #expect(plan([ticket("selected", active: true)], temporary: temporary) == .temporaryActive)
        #expect(plan([current], temporary: temporary) == .temporaryUnavailable)
        #expect(plan([current, ticket("selected", remaining: 0)], temporary: temporary) == .temporaryUnavailable)
        #expect(plan([], temporary: temporary) == .temporaryUnavailable)
    }

    @Test func restoresOnlyAValidPreviousDefaultWhenTheTemporaryCacheIsStillCurrent() {
        let selection = TemporarySwitch(cacheName: "other", expiresAt: now, returnCacheName: "work")
        let active = ticket("other", active: true)
        let previous = ticket("work")
        #expect(selection.previousDefault(in: [previous, active], at: now) == previous)
        #expect(selection.previousDefault(in: [previous, ticket("third", active: true)], at: now) == nil)
        #expect(selection.previousDefault(in: [previous], at: now) == nil)
        #expect(selection.previousDefault(in: [active], at: now) == nil)
        #expect(selection.previousDefault(in: [active, ticket("work", remaining: 0)], at: now) == nil)
        #expect(selection.previousDefault(in: [active, ticket("work", expired: true)], at: now) == nil)
    }

    @Test(arguments: [15, 30, 60])
    func resumesPreferredRealmAtDeadlineAfterRestoringSelection(minutes: Int) throws {
        let deadline = now.addingTimeInterval(TimeInterval(minutes * 60))
        let selection = TemporarySwitch(cacheName: "other", expiresAt: deadline, returnCacheName: "work")
        let data = try JSONEncoder().encode(selection)
        let restored = try JSONDecoder().decode(TemporarySwitch.self, from: data)
        let preferred = ticket("work")
        let tickets = [ticket("other", realm: "OTHER.EXAMPLE", active: true), preferred]
        #expect(restored == selection)
        #expect(restored.previousDefault(in: tickets, at: deadline) == preferred)
        #expect(plan(tickets, temporary: restored, at: deadline.addingTimeInterval(-1)) == .temporaryActive)
        #expect(plan(tickets, temporary: restored, at: deadline) == .switchToPreferred(preferred))
        #expect(plan(tickets, auto: false, temporary: restored, at: deadline.addingTimeInterval(1)) == .idle)
    }
}
