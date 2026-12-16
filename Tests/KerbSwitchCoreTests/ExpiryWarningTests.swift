import Foundation
import Testing
@testable import KerbSwitchCore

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
