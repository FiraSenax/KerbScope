import Foundation
import KerbScopeCore
import Testing

@Suite struct IdentityHealthTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private let realm = "PRIVATE.INVALID"
    private let cloud = "KERBEROS.MICROSOFTONLINE.COM"

    private func ticket(_ key: String, _ domain: String, active: Bool = false,
                        lifetime: TimeInterval = 1800) -> Credential {
        Credential(rawPrincipal: "private-person-\(key)@\(domain)", cacheName: "API:secret-\(key)",
                   isDefault: active, isExpired: lifetime <= 0, expires: time.addingTimeInterval(lifetime))
    }

    private var preferred: Credential { ticket("a", realm, active: true) }

    private func health(_ tickets: [Credential]?, sso: PlatformSSOStatus.Health? = nil,
                        dns: DNSResult? = nil, clock: ClockResult? = nil, running: Int = 0,
                        preference: String? = "PRIVATE.INVALID") -> IdentityHealth {
        let snapshot = DiagnosticSnapshot(tickets: tickets, preferred: preference, at: time)
        return IdentityHealth(snapshot: snapshot, sso: sso, dns: dns, clock: clock, running: running)
    }

    @Test func aValidDefaultDoesNotImplySSOOrClientSuccess() {
        let view = health([preferred], running: 2)
        #expect(view.rows.map(\.kind) == [.kerberos, .sso, .dns, .clock, .clients])
        #expect(view.rows.map(\.severity) == [.good, .unknown, .unknown, .unknown, .unknown])
        #expect(view.severity == .good)
        #expect(view.summary.contains("unverified"))
        #expect(health([preferred], preference: nil).severity == .unknown)
        #expect(health([ticket("a", cloud, active: true)], preference: cloud).severity == .good)
        #expect(health([preferred], sso: .unconfigured).severity == .good)
        #expect(health([preferred], sso: .current).severity == .good)
        #expect(health([preferred], sso: .attention).severity == .warning)
        for result in [PlatformSSOStatus.Health.unavailable, .unknown] {
            #expect(health([preferred], sso: result).severity == .unknown)
        }
    }

    @Test func distinguishesUnknownFromAbsentAndExpiredTickets() {
        #expect(health(nil, sso: .current).severity == .unknown)
        #expect(health([preferred, preferred]).severity == .unknown)
        #expect(health([], sso: .current).severity == .issue)
        #expect(health([ticket("a", realm)]).severity == .issue)
        #expect(health([ticket("a", realm, active: true, lifetime: 0)]).severity == .issue)
        #expect(health([ticket("a", realm, active: true, lifetime: 600)]).severity == .warning)
        #expect(health([ticket("a", realm, active: true, lifetime: 601)]).severity == .good)
        let cloudDefault = ticket("b", cloud, active: true)
        #expect(health([cloudDefault]).severity == .issue)
        #expect(health([cloudDefault, ticket("a", realm)]).severity == .warning)
        #expect(health([preferred, ticket("b", realm)]).severity == .warning)
        #expect(health([ticket("a", realm), ticket("b", cloud, active: true, lifetime: -1)]).severity == .issue)
    }

    @Test func separatesDNSDiscoveryFromConnectivity() throws {
        let tcp = health([preferred], dns: .found(udp: 0, tcp: 2))
        let row = try #require(tcp.rows.first { $0.kind == .dns })
        #expect(row.severity == .good)
        #expect(row.detail.contains("TCP 2"))
        #expect(row.advice.contains("untested"))
        #expect(health([preferred], dns: .found(udp: 1, tcp: 0)).severity == .good)
        for result in [DNSResult.missing, .partial] {
            #expect(health([preferred], dns: result).severity == .warning)
        }
        for result in [DNSResult.invalid, .unavailable, .found(udp: 0, tcp: 0), .found(udp: -1, tcp: 1)] {
            #expect(health([preferred], dns: result).severity == .unknown)
        }
    }

    @Test func clockEstimatesAccountForMeasurementUncertaintyInBothDirections() {
        func estimate(_ seconds: Double, _ uncertainty: Double) -> IdentityHealth.Severity {
            health([preferred], clock: .offset(seconds: seconds, uncertainty: uncertainty)).severity
        }
        for direction in [-1.0, 1.0] {
            #expect(estimate(direction * 58, 1) == .good)
            #expect(estimate(direction * 59, 1) == .warning)
            #expect(estimate(direction * 60, 2) == .warning)
            #expect(estimate(direction * 298, 1) == .warning)
            #expect(estimate(direction * 299, 1) == .warning)
            #expect(estimate(direction * 301, 2) == .warning)
            #expect(estimate(direction * 301, 1) == .issue)
            #expect(estimate(direction * 600, 1) == .issue)
        }
        #expect(estimate(.infinity, 1) == .unknown)
        #expect(estimate(.nan, 1) == .unknown)
        #expect(estimate(0, -1) == .unknown)
        #expect(estimate(0, .nan) == .unknown)
        #expect(health([preferred], clock: .unavailable).severity == .unknown)
    }

    @Test func earlyClockWarningIsAReviewHintAndShowsTheReference() throws {
        let clock = ClockResult.offset(seconds: -65, uncertainty: 2)
        let view = health([preferred], clock: clock)
        let row = try #require(view.rows.first { $0.kind == .clock })
        #expect(row.detail.contains("Apple"))
        #expect(row.detail.contains("-65"))
        #expect(row.advice.contains("for review"))
        #expect(view.steps(for: .signIn).joined().contains(row.advice))
        #expect(health([], clock: clock).severity == .issue)
        let before = health([preferred], clock: .offset(seconds: 58.99, uncertainty: 1))
        let after = health([preferred], clock: .offset(seconds: 59.01, uncertainty: 1))
        #expect(after.differences(from: before) == ["Clock estimate · good → warning"])
    }

    @Test func baselineTracksCountsLifetimeAndOptionalChecksIndependently() {
        let initial = health([preferred, ticket("b", cloud)])
        let later = health([ticket("a", realm, active: true, lifetime: 120),
                            ticket("b", cloud, lifetime: -1), ticket("c", realm, lifetime: -1)],
                           sso: .current, dns: .found(udp: 1, tcp: 0),
                           clock: .offset(seconds: 0, uncertainty: 1), running: 3)
        #expect(initial.differences(from: initial).isEmpty)
        let changes = later.differences(from: initial)
        #expect(changes.contains("Entra · 1 of 1 valid → 0 of 1 valid"))
        #expect(changes.contains("Other realms · 1 of 1 valid → 1 of 2 valid"))
        #expect(changes.contains("Preferred realm · 1 of 1 valid → 1 of 2 valid"))
        #expect(changes.contains("Default lifetime · valid → expires within 10 min"))
        for field in ["Platform SSO", "KDC discovery", "Clock estimate", "Running clients"] {
            #expect(changes.contains { $0.hasPrefix(field) })
        }
        #expect(!changes.contains { $0.hasPrefix("Default category") })
        let unreadable = health(nil).differences(from: initial)
        #expect(unreadable.contains("Entra · 1 of 1 valid → unknown"))
        #expect(!unreadable.joined().contains("0 of 0"))
        let switched = health([ticket("b", cloud, active: true), ticket("a", realm)])
        #expect(switched.differences(from: initial).contains("Default category · Preferred → Entra"))
    }

    @Test func guidanceUsesTheSelectedSymptomAndObservedConcerns() {
        let idle = health([preferred])
        let trouble = health([preferred, ticket("second", realm)], sso: .attention,
                             dns: .partial, clock: .offset(seconds: 600, uncertainty: 2), running: 1)
        let plan = trouble.steps(for: .sap).joined()
        for marker in ["SNC", "Secure Login Client", "Multiple valid matches", "Platform SSO",
                       "KDC discovery", "Clock estimate", "Running clients"] {
            #expect(plan.contains(marker))
        }
        #expect(!idle.steps(for: .sap).joined().contains("Running clients"))
        #expect(idle.steps(for: .network).joined().contains("VPN"))
        #expect(idle.steps(for: .afterWake).joined().contains("Wake"))
        #expect(idle.steps(for: .browser).joined().contains("browser profile"))
        #expect(idle.steps(for: .platformSSO).joined().contains("Users & Groups"))
        #expect(health(nil).steps(for: .wrongAccount).joined().contains("Ticket Viewer"))
        #expect(health([]).steps(for: .signIn).joined().contains("No tickets available"))
        #expect(Set(IdentityHealth.Symptom.allCases.map { idle.steps(for: $0) }).count
                == IdentityHealth.Symptom.allCases.count)
    }

    @Test func assessmentDoesNotRetainIdentifiersOrInferSameCategoryAccountChanges() {
        let initial = health([preferred])
        let replacement = health([ticket("different", realm, active: true)])
        #expect(replacement.differences(from: initial).isEmpty)
        let different = health([ticket("c", cloud, active: true)], dns: .missing, running: 2)
        let text = String(reflecting: different) + different.differences(from: initial).joined()
            + IdentityHealth.Symptom.allCases.flatMap { different.steps(for: $0) }.joined()
        for marker in [realm, cloud, "private-person", "secret-", "API:", "@", "1800000000"] {
            #expect(!text.contains(marker))
        }
    }
}
