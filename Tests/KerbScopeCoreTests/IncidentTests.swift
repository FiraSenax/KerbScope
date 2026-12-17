import Foundation
import KerbScopeCore
import Testing

@Suite struct IncidentTests {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private let session = TicketSession(preferred: "HIDDEN.EXAMPLE", automatic: true, readOnly: true)

    private func time(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

    private func tickets(cloud: Bool = false) -> [Credential] {
        [Credential(rawPrincipal: "private-name@HIDDEN.EXAMPLE", cacheName: "API:secret-company", isDefault: !cloud,
                    isExpired: false, expires: time(10800)),
         Credential(rawPrincipal: "private-name@KERBEROS.MICROSOFTONLINE.COM", cacheName: "API:secret-cloud",
                    isDefault: cloud, isExpired: false, expires: time(10800))]
    }

    @Test func coalescedPollStillSuppliesFreshBeforeReading() throws {
        var t = DiagnosticTimeline()
        t.record(.start, tickets: tickets(), previous: nil, session: session, at: origin)
        for i in [15, 30, 45, 60] {
            t.record(.poll, tickets: tickets(), previous: tickets(), session: session, at: time(Double(i)))
        }
        #expect(t.entries.count == 1)
        t.noteEnvironment(.vpn, session: session, at: time(65))
        t.record(.vpn, tickets: tickets(cloud: true), previous: tickets(), session: session, at: time(66))
        t.record(.followUp, tickets: tickets(cloud: true), previous: tickets(cloud: true), session: session, at: time(75))
        t.note(.problem, session: session, at: time(85), running: 2)
        t.record(.check, tickets: tickets(), previous: tickets(cloud: true), session: session, at: time(86))
        let event = try #require(t.incidents.first)
        #expect(t.incidents.count == 1)
        #expect(event.source == .vpn)
        #expect(event.readings.map(\.seconds) == [-5, 1, 10, 21])
        #expect(event.readings.map { $0.snapshot?.identity } == [.preferred, .cloud, .cloud, .preferred])
        #expect(event.summary.contains("Preferred to Entra"))
        #expect(event.summary.contains("valid in both"))
        #expect(event.nextStep == DiagnosticSnapshot.Finding.mismatch.guidance)
    }

    @Test func sleepAndOptionalNotesCannotRefreshAStaleSample() throws {
        var t = DiagnosticTimeline()
        t.record(.start, tickets: tickets(), previous: nil, session: session, at: origin)
        t.note(.sleep, session: session, at: time(50), running: 1)
        t.note(.dns(.found(udp: 12, tcp: 34)), session: session, at: time(3000), running: 1)
        t.noteEnvironment(.wake, session: session, at: time(3001))
        t.record(.wake, tickets: nil, previous: tickets(), session: session, at: time(3002), inconsistent: true)
        t.record(.followUp, tickets: tickets(), previous: nil, session: session, at: time(3050))
        let event = try #require(t.incidents.first)
        #expect(event.readings[0].snapshot == nil)
        #expect(event.readings[0].seconds == nil)
        #expect(event.readings[0].description == "Outside time window")
        #expect(event.readings[1].snapshot?.finding == .inconsistent)
        #expect(event.readings[2].snapshot == nil)
        #expect(event.readings[2].description == "Outside time window")
        #expect(event.summary.contains("No reliable reading"))
    }

    @Test func earlyMarkerPrecedesFollowUpAndShowsTransientChange() throws {
        var t = DiagnosticTimeline()
        t.record(.start, tickets: tickets(), previous: nil, session: session, at: origin)
        t.noteEnvironment(.network, session: session, at: time(2))
        t.record(.network, tickets: tickets(), previous: nil, session: session, at: time(3))
        t.note(.problem, session: session, at: time(4), running: 0)
        t.record(.check, tickets: tickets(cloud: true), previous: tickets(), session: session, at: time(5))
        t.record(.followUp, tickets: tickets(), previous: tickets(cloud: true), session: session, at: time(12))
        let event = try #require(t.incidents.first)
        #expect(event.readings.map(\.stage) == [.before, .change, .marker, .followUp])
        #expect(event.summary.contains("Marker"))
        #expect(event.summary.contains("Preferred to Entra"))
    }

    @Test func rollbackAndNonFiniteDatesNeverTrapOrSupplyReliableOffsets() throws {
        var t = DiagnosticTimeline()
        t.record(.diagnostics, tickets: tickets(), previous: nil, session: session, at: time(10))
        t.noteEnvironment(.network, session: session, at: time(0))
        t.record(.network, tickets: tickets(), previous: nil, session: session, at: time(-1), startedAt: time(0))
        let event = try #require(t.incidents.first)
        #expect(event.readings.allSatisfy { $0.snapshot == nil && $0.seconds == nil })
        t.note(.inactive, session: session, at: time(.infinity), running: 0)
        let export = try SupportBundle(timeline: t)
        #expect(export.preview.contains("Time unavailable"))
    }

    @Test func incompleteReadDoesNotFallBackToOlderSuccess() throws {
        var t = DiagnosticTimeline()
        t.record(.start, tickets: tickets(), previous: nil, session: session, at: origin)
        t.record(.poll, tickets: nil, previous: tickets(), session: session, at: time(1))
        t.noteEnvironment(.network, session: session, at: time(2))
        t.record(.network, tickets: tickets(cloud: true), previous: nil, session: session, at: time(3))
        let event = try #require(t.incidents.first)
        #expect(event.readings[0].snapshot?.finding == .unreadable)
        #expect(!event.summary.contains("changed"))
    }

    @Test func oldOrSupersededReadsNeverAttachToANewerTransition() throws {
        var t = DiagnosticTimeline()
        t.record(.diagnostics, tickets: tickets(), previous: nil, session: session, at: origin)
        t.noteEnvironment(.vpn, session: session, at: time(1))
        t.noteEnvironment(.network, session: session, at: time(10))
        t.record(.vpn, tickets: tickets(cloud: true), previous: nil, session: session, at: time(11), startedAt: time(9))
        t.record(.followUp, tickets: tickets(cloud: true), previous: nil, session: session, at: time(12))
        t.record(.network, tickets: tickets(), previous: nil, session: session, at: time(13))
        t.note(.inactive, session: session, at: time(14), running: 2)
        t.record(.followUp, tickets: tickets(cloud: true), previous: nil, session: session, at: time(20))
        let first = try #require(t.incidents.first)
        let second = try #require(t.incidents.last)
        #expect(first.readings[1].snapshot == nil)
        #expect(second.readings[0].snapshot?.identity == .preferred)
        #expect(second.readings[1].snapshot?.identity == .preferred)
        #expect(second.readings[2].snapshot == nil)
        #expect(!second.summary.contains("changed"))
    }

    @Test func markerNeedsAnActualReadStartedAfterTheMark() throws {
        var t = DiagnosticTimeline()
        t.note(.problem, session: session, at: time(1), running: 1)
        t.record(.check, tickets: tickets(), previous: nil, session: session, at: time(2), startedAt: origin)
        t.note(.sso(.current), session: session, at: time(3), running: 1)
        #expect(t.incidents.first?.readings.last?.snapshot == nil)
        t.record(.check, tickets: tickets(cloud: true), previous: nil, session: session, at: time(4))
        let marker = try #require(t.incidents.first)
        #expect(marker.readings[0].snapshot == nil)
        #expect(marker.readings[1].seconds == 3)
        #expect(marker.readings[1].snapshot?.identity == .cloud)
        t.note(.problem, session: session, at: time(5), running: 1)
        #expect(t.incidents.count == 2)
    }

    @Test func markersAfterTwoMinutesStandAloneAndResumeDropsPriorState() throws {
        var t = DiagnosticTimeline()
        t.noteEnvironment(.wake, session: session, at: origin)
        t.record(.wake, tickets: tickets(), previous: nil, session: session, at: time(1))
        t.note(.problem, session: session, at: time(121), running: 1)
        #expect(t.incidents.map(\.source) == [.wake, .problem])
        t.record(.resume, tickets: tickets(), previous: nil, session: TicketSession(), at: time(122))
        t.noteEnvironment(.vpn, session: TicketSession(), at: time(123))
        #expect(t.incidents.isEmpty)
        t.note(.problem, session: session, at: time(124), running: 1)
        let marker = try #require(t.incidents.first)
        #expect(marker.readings[0].snapshot == nil)
        let export = try SupportBundle(timeline: t)
        #expect(!export.preview.contains("Wake"))
        #expect(!export.preview.contains("Switching resumed"))
        #expect(export.preview.contains("Problem marked"))
    }

    @Test func historyIsBoundedByBothIncidentCountAndRetainedTimeline() {
        var t = DiagnosticTimeline()
        for i in 0..<18 {
            t.note(.problem, session: session, at: time(Double(i)), running: 0)
        }
        #expect(t.incidents.count == 12)
        #expect(t.incidents.first?.date == time(6))
        for i in 0..<DiagnosticTimeline.capacity {
            t.record(.check, tickets: tickets(), previous: nil, session: session, at: time(20 + Double(i)))
        }
        #expect(t.incidents.isEmpty)
    }

    @Test func bundleContainsOnlyFrozenRedactedFields() throws {
        var t = DiagnosticTimeline()
        let names = ["private-name", "API:", "secret-company", "secret-cloud", "HIDDEN.EXAMPLE", "MICROSOFTONLINE",
                     "1800000000", "2027-", "@", "/Users/", "secret-host", "UDP", "87654", "Session current"]
        t.record(.diagnostics, tickets: tickets(), previous: nil, session: session, at: origin)
        t.noteEnvironment(.network, session: session, at: time(2))
        t.record(.network, tickets: tickets(cloud: true), previous: nil, session: session, at: time(3))
        t.note(.clock(.offset(seconds: 87654, uncertainty: 3)), session: session, at: time(4), running: 2)
        t.note(.dns(.found(udp: 87654, tcp: 22)), session: session, at: time(5), running: 2)
        t.note(.sso(.current), session: session, at: time(6), running: 2)
        t.noteClient(.blocked, session: session, at: time(7), running: 2)
        let injected = Credential(rawPrincipal: "secret-host\n@HIDDEN.EXAMPLE", cacheName: "/Users/secret-host",
                                  isDefault: true, isExpired: false, expires: origin)
        t.record(.check, tickets: [injected], previous: nil, session: session, at: time(8))
        let bundle = try SupportBundle(timeline: t)
        t.note(.problem, session: session, at: time(9), running: 2)
        for name in names { #expect(!bundle.preview.contains(name)) }
        #expect(!bundle.preview.contains("Problem marked"))
        let data = try #require(JSONSerialization.jsonObject(with: Data(bundle.preview.utf8)) as? [String: Any])
        #expect(data["schemaVersion"] as? Int == 1)
        #expect(data["summary"] as? String == bundle.summary)
        let observations = try #require(data["observations"] as? [String])
        #expect(observations.filter { $0.contains("Event only") }.count == 4)
        #expect(observations.contains { $0.contains("inconsistent") })
        #expect((data["incidents"] as? [[String: Any]])?.count == 1)
    }

    @Test func savesOnlyReviewedBytesAndNeverReplacesFilesOrSymlinks() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Support file.json")
        let link = folder.appendingPathComponent("Link.json")
        let bundle = try SupportBundle(timeline: DiagnosticTimeline())
        try bundle.save(to: url)
        #expect(try Data(contentsOf: url) == Data(bundle.preview.utf8))
        let attributes = try manager.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let original = Data("existing".utf8)
        try original.write(to: url)
        try manager.createSymbolicLink(at: link, withDestinationURL: url)
        for path in [url, link] {
            let failure = #expect(throws: CocoaError.self) { try bundle.save(to: path) }
            #expect(failure?.code == .fileWriteFileExists)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try manager.contentsOfDirectory(atPath: folder.path).count == 2)
    }
}
