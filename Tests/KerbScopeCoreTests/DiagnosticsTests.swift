import Foundation
import KerbScopeCore
import Testing

@Suite struct DiagnosticsTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private let realm = "PRIVATE.INVALID"
    private let cloud = "KERBEROS.MICROSOFTONLINE.COM"
    private var policy: TicketSession { TicketSession(preferred: realm, automatic: true, readOnly: true) }

    private func ticket(_ cache: String, _ realm: String, active: Bool = false,
                        user: String = "hidden.user", lifetime: TimeInterval = 1800) -> Credential {
        Credential(rawPrincipal: "\(user)@\(realm)", cacheName: "API:" + cache, isDefault: active,
                   isExpired: lifetime <= 0, expires: time.addingTimeInterval(lifetime))
    }

    @Test func classifiesCloudAndPreferredWithoutInferringADFromOtherRealms() {
        let tickets = [ticket("a", cloud.lowercased(), active: true, lifetime: 600),
                       ticket("b", realm), ticket("c", "ELSEWHERE.INVALID", lifetime: -10)]
        let view = DiagnosticSnapshot(tickets: tickets, preferred: realm.lowercased(), at: time)
        #expect(view.identity == .cloud)
        #expect(view.lifetime == .soon)
        #expect(view.finding == .mismatch)
        #expect(view.cloud == 1 && view.cloudValid == 1)
        #expect(view.other == 2 && view.otherValid == 1)
        #expect(view.matches == 1 && view.matchesValid == 1)
        let preferCloud = DiagnosticSnapshot(tickets: tickets, preferred: cloud, at: time)
        #expect(preferCloud.finding == .ready)
        #expect(preferCloud.identity == .cloud)
    }

    @Test func distinguishesIncompleteMissingExpiredAndAmbiguousSnapshots() {
        let target = ticket("x", realm, active: true)
        let other = ticket("y", "ELSEWHERE.INVALID", active: true)
        let expired = ticket("z", realm, lifetime: 0)
        func view(_ tickets: [Credential]?) -> DiagnosticSnapshot {
            DiagnosticSnapshot(tickets: tickets, preferred: realm, at: time)
        }
        #expect(view(nil).finding == .unreadable)
        #expect(view([]).finding == .empty)
        #expect(view([target, other]).finding == .inconsistent)
        #expect(view([other]).finding == .missing)
        #expect(view([other, expired]).finding == .expired)
        #expect(view([ticket("a", realm)]).finding == .unset)
        #expect(view([target, ticket("y", realm)]).finding == .multiple)
        #expect(view([target]).finding == .ready)
        #expect(view([ticket("x", cloud, active: true, lifetime: 0), ticket("y", realm)]).finding == .expiredDefault)
        #expect(DiagnosticSnapshot(tickets: [target], preferred: nil, at: time).finding == .noPreference)
    }

    @Test func reportsTransitionsWithoutIdentifiersOrAbsoluteDates() {
        var timeline = DiagnosticTimeline()
        let work = [ticket("sensitive-id", realm, active: true)]
        let second = [ticket("sensitive-id", realm, active: true, user: "second.account")]
        let renewed = [ticket("sensitive-id", realm, active: true, user: "second.account", lifetime: 7200)]
        let entra = [ticket("cloud-private", cloud, active: true)]
        let events: [(ObservationSource, [Credential])] = [
            (.start, work), (.poll, work), (.unlock, second), (.network, renewed), (.vpn, entra),
            (.wake, []), (.check, work), (.failed, work)
        ]
        var last: [Credential]?
        for (index, event) in events.enumerated() {
            timeline.record(event.0, tickets: event.1, previous: last, session: policy,
                            at: time.addingTimeInterval(Double(index)), running: 2)
            last = event.1
        }
        #expect(timeline.entries.count == 7)
        #expect(timeline.entries.map(\.change) == [nil, .identity, .renewal, .identity, .lost, .identity, nil])
        let report = timeline.supportReport
        #expect(report.contains("+4s | VPN"))
        #expect(report.contains("running clients 2"))
        #expect(report.contains("Switch unconfirmed"))
        for marker in ["hidden.user", "second.account", "API:", "sensitive-id", "cloud-private",
                       realm, cloud, "1800000000", "2027-", "/Users/", "@", ".app"] {
            #expect(!report.contains(marker))
        }
    }

    @Test func launchEventsKeepTheLastResultWithoutInventingAReading() {
        var timeline = DiagnosticTimeline()
        timeline.record(.launch, tickets: nil, previous: nil, session: policy, at: time, inconsistent: true)
        timeline.noteClient(.blocked, session: policy, at: time.addingTimeInterval(2), running: 1)
        #expect(timeline.entries.last?.snapshot.finding == .inconsistent)
        #expect(timeline.entries.last?.change == nil)
        #expect(timeline.entries.last?.source == .blocked)
    }

    @Test func timelineKeepsImportantChecksAndDropsOldest() {
        var timeline = DiagnosticTimeline()
        for i in 0..<(DiagnosticTimeline.capacity + 4) {
            timeline.record(.check, tickets: [], previous: [], session: policy, at: time.addingTimeInterval(Double(i)))
        }
        #expect(timeline.entries.count == DiagnosticTimeline.capacity)
        #expect(timeline.entries.first?.id == 5)
        #expect(timeline.supportReport.contains("+0s | Manual check"))
    }

    @Test func problemAndEnvironmentEventsStayDistinctFromTicketSamples() {
        var timeline = DiagnosticTimeline()
        let tickets = [ticket("private-id", realm, active: true)]
        timeline.record(.start, tickets: tickets, previous: nil, session: policy, at: time)
        let events: [DiagnosticTimeline.Event] = [.inactive, .sleep, .problem, .sso(.unconfigured),
                                                 .dns(.found(udp: 21, tcp: 12)),
                                                 .clock(.offset(seconds: 563, uncertainty: 2))]
        for (i, event) in events.enumerated() {
            timeline.note(event, session: policy, at: time.addingTimeInterval(Double(i + 1)), running: 1)
        }
        timeline.record(.check, tickets: [], previous: tickets, session: policy, at: time.addingTimeInterval(7))
        #expect(timeline.entries.map(\.source) == [.start, .inactive, .sleep, .problem, .ssoCheck,
                                                  .dnsCheck, .clockCheck, .check])
        #expect(timeline.entries[3].date == time.addingTimeInterval(3))
        #expect(timeline.entries[1...6].allSatisfy { $0.change == nil && $0.eventDetail != nil })
        #expect(timeline.entries.last?.change == .lost)
        let report = timeline.supportReport
        #expect(report.contains("+3s | Problem marked"))
        #expect(report.components(separatedBy: "Event only").count == 7)
        for text in [realm, "private-id", "hidden.user", "563", "UDP", "No configuration reported", "API:"] {
            #expect(!report.contains(text))
        }
    }

    @Test func markerCanPrecedeFirstObservation() {
        var timeline = DiagnosticTimeline()
        timeline.note(.problem, session: policy, at: time, running: 0)
        #expect(timeline.entries.first?.snapshot.known == false)
        #expect(!timeline.supportReport.contains("Ticket state unavailable"))
        timeline.record(.check, tickets: [], previous: nil, session: policy, at: time)
        #expect(timeline.entries.map(\.source) == [.problem, .check])
        #expect(timeline.entries.last?.snapshot.finding == .empty)
    }

    @Test func unknownArgumentsNeverStartTheMenuOrRunEnsure() {
        #expect(CommandLineMode(arguments: []) == .menu)
        #expect(CommandLineMode(arguments: ["--read-only"]) == .readOnly)
        #expect(CommandLineMode(arguments: ["--diagnose"]) == .diagnose(nil))
        #expect(CommandLineMode(arguments: ["--diagnose", realm]) == .diagnose(realm))
        #expect(CommandLineMode(arguments: ["--ensure", realm]) == .ensure(realm))
        for args in [["--missing"], ["--ensure"], ["--ensure", ""], ["--ensure", " "],
                     ["--ensure", "--diagnose"], ["--diagnose", "--ensure", realm], ["--read-only", realm],
                     ["--diagnose", "--help"], ["--help", "--ensure"], ["--diagnose", "a\nb"]] {
            #expect(CommandLineMode(arguments: args) == .invalid)
        }
    }

    @Test func diagnosisReadsOnceAndRedactsSuccessAndFailure() {
        var count = 0
        let observation = CommandLineMode.diagnose(preferred: realm) {
            count += 1
            return [ticket("sensitive", realm, active: true)]
        }
        #expect(count == 1)
        #expect(observation.success)
        #expect(!observation.report.contains(realm))
        #expect(!observation.report.contains("hidden.user"))
        #expect(!observation.report.contains("sensitive"))
        let failure = CommandLineMode.diagnose(preferred: realm) {
            throw NSError(domain: "private.error", code: 123, userInfo: [NSLocalizedDescriptionKey: "SECRET_MESSAGE"])
        }
        #expect(!failure.success)
        #expect(!failure.report.contains("SECRET_MESSAGE"))
        #expect(failure.report.contains("unavailable"))
        let bad = CommandLineMode.diagnose(preferred: realm) {
            [ticket("x", realm, active: true), ticket("y", cloud, active: true)]
        }
        #expect(!bad.success)
        #expect(bad.report.contains("inconsistent"))
    }
}
