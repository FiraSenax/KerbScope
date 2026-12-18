import Foundation
@testable import KerbScopeCore
import Testing

@Suite struct RedactedExportTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let session = TicketSession(preferred: "HIDDEN.EXAMPLE", automatic: true, readOnly: true)
    private let ticket = Credential(rawPrincipal: "private@HIDDEN.EXAMPLE", cacheName: "API:private",
                                    isDefault: true, isExpired: false, expires: .distantFuture)

    private func policy(_ values: [ManagedPolicy.Key: Any]) -> ManagedPolicy {
        ManagedPolicy { values[$0] }
    }

    @Test func summaryIsIndependentOfTimingActivityCountsAndIncidents() throws {
        let strict = policy([.redactedExport: true])
        var detailed = DiagnosticTimeline()
        detailed.record(.diagnostics, tickets: [], previous: nil, session: session, at: start)
        detailed.noteEnvironment(.vpn, session: session, at: start.addingTimeInterval(2))
        let other = Credential(rawPrincipal: "private@KERBEROS.MICROSOFTONLINE.COM",
                               cacheName: "API:cloud", isDefault: false, isExpired: false, expires: .distantFuture)
        detailed.record(.vpn, tickets: [ticket, other], previous: [], session: session,
                        at: start.addingTimeInterval(3), running: 19)
        detailed.note(.problem, session: session, at: start.addingTimeInterval(4), running: 19)
        detailed.note(.dns(.found(udp: 99, tcp: 88)), session: session, at: start.addingTimeInterval(5), running: 19)
        var minimal = DiagnosticTimeline()
        minimal.record(.cli, tickets: [ticket], previous: nil, session: session, at: start)

        #expect(!detailed.incidents.isEmpty)
        #expect(detailed.supportReport(redacted: false) != minimal.supportReport(redacted: false))
        let report = detailed.supportReport(redacted: strict.requiresRedactedExport)
        let expected = ["KerbScope | Diagnostic summary", DiagnosticSnapshot.Finding.ready.rawValue,
                        DiagnosticSnapshot.Finding.ready.guidance].joined(separator: "\n")
        #expect(report == expected)
        let cli = CommandLineMode.diagnose(preferred: session.preferred, redacted: true) { [ticket, other] }
        #expect(cli.success && cli.report == expected)

        let bundle = try SupportBundle(timeline: detailed, redacted: strict.requiresRedactedExport)
        let reference = try SupportBundle(timeline: minimal, redacted: true)
        #expect(bundle.preview == reference.preview)
        let raw = try JSONSerialization.jsonObject(with: Data(bundle.preview.utf8))
        let json = try #require(raw as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "summary", "nextStep", "observations", "incidents", "limits"])
        #expect(json["summary"] as? String == DiagnosticSnapshot.Finding.ready.rawValue)
        #expect(json["nextStep"] as? String == DiagnosticSnapshot.Finding.ready.guidance)
        #expect((json["observations"] as? [Any])?.isEmpty == true)
        #expect((json["incidents"] as? [Any])?.isEmpty == true)
        for secret in ["private", "HIDDEN", "API:", "Entra", "VPN", "offsetSeconds", "19", "99", "Problem marked"] {
            #expect(!bundle.preview.contains(secret))
        }
    }

    @Test func summariesNeverReusePriorSessionsOrMaskFailedReads() throws {
        var timeline = DiagnosticTimeline()
        timeline.record(.diagnostics, tickets: [ticket], previous: nil, session: session, at: start)
        timeline.record(.resume, tickets: [ticket], previous: nil, session: TicketSession(), at: start)
        timeline.note(.problem, session: session, at: start, running: 0)
        let noSample = try SupportBundle(timeline: timeline, redacted: true)
        #expect(noSample.summary == "No read-only ticket samples.")
        #expect(timeline.supportReport(redacted: true).contains(noSample.summary))
        timeline.record(.check, tickets: [ticket], previous: nil, session: session, at: start)
        timeline.record(.check, tickets: nil, previous: nil, session: session, at: start)
        let latest = try SupportBundle(timeline: timeline, redacted: true)
        #expect(latest.summary == DiagnosticSnapshot.Finding.unreadable.rawValue)
        let failure = CommandLineMode.diagnose(preferred: nil, redacted: true) {
            throw NSError(domain: "private.error", code: 9)
        }
        #expect(!failure.success && !failure.report.contains("private.error"))
        #expect(failure.report == timeline.supportReport(redacted: true))
    }

    @Test func tighterRulesPreventPublishingAnOldPreview() throws {
        let normal = policy([:])
        let strict = policy([.redactedExport: true])
        let denied = policy([.redactedExport: true, .export: false])
        #expect(!strict.permitsDiagnosticExport(redacted: false))
        #expect(strict.permitsDiagnosticExport(redacted: true))
        #expect(!denied.permitsDiagnosticExport(redacted: true))
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let target = folder.appendingPathComponent("support.json")
        let old = try SupportBundle(timeline: DiagnosticTimeline(), redacted: false)
        var firstCheck = true
        let rejection = #expect(throws: CocoaError.self) {
            try old.save(to: target) {
                defer { firstCheck = false }
                return firstCheck ? normal : strict
            }
        }
        #expect(rejection?.code == .fileWriteNoPermission)
        #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
        let summary = try SupportBundle(timeline: DiagnosticTimeline(), redacted: true)
        try summary.save(to: target) { strict }
        #expect(try Data(contentsOf: target) == Data(summary.preview.utf8))
    }
}
