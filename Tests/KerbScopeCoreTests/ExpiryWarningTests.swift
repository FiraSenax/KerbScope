import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct ExpiryWarningTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ticket(_ cache: String = "API:AAA", seconds: Int? = 3600,
                        isDefault: Bool = true, expired: Bool = false) -> Credential {
        Credential(rawPrincipal: "jane@EXAMPLE.COM", cacheName: cache, isDefault: isDefault,
                   isExpired: expired, expires: seconds.map { now.addingTimeInterval(Double($0)) })
    }

    @Test func onlyValidDefaultWithKnownExpiry() {
        let invalid: [Credential?] = [nil, ticket(isDefault: false), ticket(expired: true),
                                     ticket(seconds: nil), ticket(seconds: 0), ticket(seconds: -1)]
        for item in invalid {
            #expect(ExpiryWarning(item, now: now) == nil)
        }
    }

    @Test func tenMinutesAheadOrImmediately() throws {
        let warning = try #require(ExpiryWarning(ticket(), now: now))
        #expect(warning.delay(at: now) == 3000)
        #expect(warning.delay(at: now.addingTimeInterval(3000)) == 0)
        #expect(warning.delay(at: now.addingTimeInterval(3599)) == 0)
        #expect(!warning.identifier.contains("API:AAA"))
        #expect(!warning.identifier.contains("jane"))
        #expect(ExpiryWarning.plan(for: warning, registered: [:], now: warning.expires).schedule == nil)
    }

    @Test func managedExpiryChangesOnlyRescheduleFutureAlerts() throws {
        let old = try #require(ExpiryWarning(ticket(), now: now))
        let early = try #require(ExpiryWarning(ticket(), now: now, minutes: 30))
        #expect(early.delay(at: now) == 1800)
        #expect(early.identifier != old.identifier)
        let changed = ExpiryWarning.plan(for: early, registered: [old.identifier: old.expires], now: now)
        #expect(changed.cancel == [old.identifier])
        #expect(changed.schedule == early)
        let due = now.addingTimeInterval(1800)
        let reverted = ExpiryWarning.plan(for: old, registered: [early.identifier: early.expires], now: due)
        #expect(reverted.schedule == nil)
        #expect(reverted.cancel.isEmpty)
        #expect(reverted.retained == [early.identifier: early.expires])
        let disabled = ExpiryWarning.plan(for: nil, registered: reverted.retained, now: due)
        #expect(disabled.cancel == [early.identifier])
        #expect(disabled.schedule == nil)
        let changedTicket = try #require(ExpiryWarning(ticket("API:BBB"), now: due))
        let switched = ExpiryWarning.plan(for: changedTicket, registered: reverted.retained, now: due)
        #expect(switched.cancel == [early.identifier])
        #expect(switched.schedule == changedTicket)
        #expect(ExpiryWarning(ticket(), now: now, minutes: 0) == nil)
        #expect(ExpiryWarning(ticket(), now: now, minutes: 1441) == nil)
        #expect(ExpiryWarning.intervalLabel(1) == "1 minute")
    }

    @Test func deliveryUsesQuietHoursAtFireTimeAndAcceptsOnlyTheCurrentPolicy() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let midnight = calendar.startOfDay(for: now)
        let start = midnight.addingTimeInterval(-10800)
        let expiry = midnight.addingTimeInterval(600)
        let current = Credential(rawPrincipal: "jane@EXAMPLE.COM", cacheName: "API:AAA",
                                 isDefault: true, isExpired: false, expires: expiry)
        let warning = try #require(ExpiryWarning(current, now: start))
        let quiet = ManagedPolicy { $0 == .quietHours ? ["expiry": "22:00-00:05"] : nil }
        #expect(!warning.permitted(by: quiet, now: start, calendar: calendar))
        #expect(!warning.permitted(by: quiet, now: midnight, calendar: calendar))
        #expect(warning.permitted(by: quiet, now: midnight.addingTimeInterval(300), calendar: calendar))
        #expect(!warning.permitted(by: quiet, now: expiry, calendar: calendar))
        let later = ManagedPolicy { $0 == .quietHours ? ["expiry": "23:00-00:00"] : nil }
        #expect(warning.permitted(by: later, now: midnight.addingTimeInterval(-3600), calendar: calendar))
        let disabled = ManagedPolicy { $0 == .notifications ? false : nil }
        let differentLead = ManagedPolicy { $0 == .expiryWarning ? 30 : nil }
        #expect(!warning.permitted(by: disabled, now: start, calendar: calendar))
        #expect(!warning.permitted(by: differentLead, now: start, calendar: calendar))
    }

    @Test func switchingOrRenewingReplacesThePendingWarning() throws {
        let first = try #require(ExpiryWarning(ticket(), now: now))
        let registered = [first.identifier: first.expires]
        for next in [ticket("API:BBB"), ticket(seconds: 7200)] {
            let second = try #require(ExpiryWarning(next, now: now))
            let plan = ExpiryWarning.plan(for: second, registered: registered, now: now)
            #expect(plan.cancel == [first.identifier])
            #expect(plan.retained.isEmpty)
            #expect(plan.schedule == second)
        }
        let off = ExpiryWarning.plan(for: nil, registered: registered, now: now)
        #expect(off.cancel == [first.identifier])
        #expect(off.retained.isEmpty)
        #expect(off.schedule == nil)
        #expect(ExpiryWarning.plan(for: first, registered: off.retained, now: now).schedule == first)
    }

    @Test func noDuplicatesAfterRestartOrSwitchingBackOnceDue() throws {
        let first = try #require(ExpiryWarning(ticket(), now: now))
        let registered = [first.identifier: first.expires]
        let due = now.addingTimeInterval(3000)
        let restarted = try #require(ExpiryWarning(ticket(), now: due))
        #expect(ExpiryWarning.plan(for: restarted, registered: registered, now: now).schedule == nil)
        let away = ExpiryWarning.plan(for: nil, registered: registered, now: due)
        #expect(away.retained == registered)
        let back = ExpiryWarning.plan(for: restarted, registered: away.retained, now: due)
        #expect(back.schedule == nil)
        #expect(back.cancel.isEmpty)
        #expect(ExpiryWarning.plan(for: nil, registered: registered, now: first.expires).retained.isEmpty)
    }
}
