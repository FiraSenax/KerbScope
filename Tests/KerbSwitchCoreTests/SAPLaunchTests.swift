import Foundation
import KerbSwitchCore
import Testing

@Suite struct SAPLaunchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ticket(_ cache: String, realm: String = "WORK.EXAMPLE", active: Bool = false,
                        expired: Bool = false, remaining: TimeInterval = 3600) -> Credential {
        Credential(rawPrincipal: "\(cache)@\(realm)", cacheName: cache, isDefault: active,
                   isExpired: expired, expires: now.addingTimeInterval(remaining))
    }

    private var cloud: Credential { ticket("cloud", realm: "KERBEROS.MICROSOFTONLINE.COM", active: true) }

    private func withoutSwitch(_ tickets: [Credential], realm: String? = "work.example",
                               temporary: TemporarySwitch? = nil) throws -> Bool {
        try SAPLaunch.prepare(preferredRealm: realm, temporary: temporary, list: { tickets },
                              setDefault: { _ in Issue.record("Unexpected ticket switch") }, now: { now })
    }

    @Test func rejectsUnconfiguredOrUnavailableRealm() {
        for realm: String? in [nil, "", "  \t"] {
            #expect(throws: SAPLaunch.Issue.noRealm) { try withoutSwitch([cloud], realm: realm) }
        }
        #expect(throws: SAPLaunch.Issue.missing) { try withoutSwitch([]) }
        #expect(throws: SAPLaunch.Issue.missing) { try withoutSwitch([cloud]) }
        #expect(throws: SAPLaunch.Issue.expired) {
            try withoutSwitch([cloud, ticket("old", expired: true), ticket("stale", remaining: 0)])
        }
    }

    @Test func refusesToGuessBetweenAccountsButAcceptsAnExistingValidDefault() throws {
        #expect(throws: SAPLaunch.Issue.ambiguous) {
            try withoutSwitch([cloud, ticket("alice"), ticket("bob")])
        }
        let changed = try withoutSwitch([ticket("alice"), ticket("bob", active: true)])
        #expect(!changed)
    }

    @Test func respectsActiveTemporarySelections() throws {
        for cache in ["cloud", "removed"] {
            let selection = TemporarySwitch(cacheName: cache, expiresAt: now.addingTimeInterval(60))
            #expect(throws: SAPLaunch.Issue.temporaryConflict) {
                try withoutSwitch([cloud, ticket("work")], temporary: selection)
            }
        }
        let matching = TemporarySwitch(cacheName: "work", expiresAt: now.addingTimeInterval(60))
        let changed = try withoutSwitch([ticket("work", active: true)], temporary: matching)
        #expect(!changed)
    }

    @Test func switchesOnceAndVerifiesAfterTemporarySelectionEnds() throws {
        let elapsed = TemporarySwitch(cacheName: "cloud", expiresAt: now)
        var calls: [String] = []
        let changed = try SAPLaunch.prepare(preferredRealm: "work.example", temporary: elapsed, list: {
            calls.append("list")
            return calls.count == 1 ? [cloud, ticket("old", expired: true), ticket("work")]
                                    : [ticket("work", active: true)]
        }, setDefault: { calls.append($0.cacheName) }, now: { now })
        #expect(changed)
        #expect(calls == ["list", "work", "list"])
    }

    @Test func requiresSameValidCacheAndRealmOnSecondRead() {
        let target = ticket("work", remaining: 1)
        let outcomes: [[Credential]] = [
            [], [cloud, target], [ticket("other", active: true)],
            [ticket("work", realm: "OTHER.EXAMPLE", active: true)],
            [ticket("work", active: true, remaining: 1)],
        ]
        for result in outcomes {
            var switched = false
            #expect(throws: SAPLaunch.Issue.notConfirmed) {
                try SAPLaunch.prepare(preferredRealm: "work.example", temporary: nil,
                                      list: { switched ? result : [cloud, target] },
                                      setDefault: { _ in switched = true },
                                      now: { switched ? now.addingTimeInterval(1) : now })
            }
            #expect(switched)
        }
    }

    @Test func propagatesReadAndSwitchErrors() {
        enum Failure: Error, Equatable { case read, write }
        #expect(throws: Failure.read) {
            try SAPLaunch.prepare(preferredRealm: "work.example", temporary: nil,
                                  list: { throw Failure.read },
                                  setDefault: { _ in Issue.record("Switch after failed read") }, now: { now })
        }
        #expect(throws: Failure.write) {
            try SAPLaunch.prepare(preferredRealm: "work.example", temporary: nil,
                                  list: { [cloud, ticket("work")] },
                                  setDefault: { _ in throw Failure.write }, now: { now })
        }
    }
}
