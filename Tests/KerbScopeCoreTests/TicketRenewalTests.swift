import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct TicketRenewalTests {
    private let cache = "API:12345678-ABCD-4321-9ABC-123456789012"
    private let other = "API:87654321-ABCD-4321-9ABC-123456789012"
    private let principal = "user@EXAMPLE.ORG"
    private let now = Calendar(identifier: .gregorian).date(from: DateComponents(
        year: 2027, month: 1, day: 20, hour: 12))!
    private let tgt = #"{"Principal":"krbtgt/EXAMPLE.ORG@EXAMPLE.ORG","Flags":"FRIA","Issued":"20270120110000","Expires":"20270120130000"}"#

    private func ticket(_ remaining: TimeInterval = 3600, id: String? = nil, account: String? = nil,
                        active: Bool = true, expired: Bool = false) -> Credential {
        Credential(rawPrincipal: account ?? principal, cacheName: id ?? cache, isDefault: active,
                   isExpired: expired, expires: now.addingTimeInterval(remaining))
    }

    private func report(_ rows: String) -> String {
        #"{"version":1,"cache":"\#(cache)","principal":"\#(principal)","tickets":[\#(rows)]}"#
    }

    private func reject(_ result: TicketRenewal.Outcome) {
        if case .renewed = result { Issue.record("Unexpected renewal confirmation") }
        #expect(!String(describing: result).contains("PRIVATE_MARKER"))
    }

    @Test func invalidSelectionOrDeniedPolicyRunsNoCommands() {
        for selected in [ticket(), ticket(0), ticket(expired: true), ticket(active: false),
                         ticket(id: "API:invalid"), ticket(id: "FILE:/tmp/example")] {
            reject(TicketRenewal.run(selected, list: {
                Issue.record("Unexpected ticket read")
                return []
            }, details: { _ in
                Issue.record("Unexpected detail read")
                return ""
            }, renew: { _ in Issue.record("Unexpected renewal") },
               allowed: { selected != ticket() }, now: { now }))
        }
    }

    @Test func selectionMustStillIdentifyTheUniqueDefault() {
        for before in [[], [ticket(active: false)], [ticket(id: other)], [ticket(account: "other@EXAMPLE.ORG")],
                       [ticket(expired: true)], [ticket(), ticket(id: other)], [ticket(), ticket(active: false)]] {
            reject(TicketRenewal.run(ticket(), list: { before }, details: { _ in report(tgt) },
                                     renew: { _ in Issue.record("Unexpected renewal") },
                                     allowed: { true }, now: { now }))
        }
    }

    @Test func onlyMatchingRenewableLocalTGTCanAuthorizeRenewal() {
        let service = tgt.replacingOccurrences(of: "krbtgt/EXAMPLE.ORG", with: "HTTP/host.example.org")
        let fixed = tgt.replacingOccurrences(of: "FRIA", with: "FIA")
        for metadata in ["PRIVATE_MARKER", report(""), report(service), report(fixed + "," + service),
                         report(tgt + "," + tgt), report(tgt.replacingOccurrences(of: "FRIA", with: "FRiA")),
                         report(tgt).replacingOccurrences(of: principal, with: "other@EXAMPLE.ORG"),
                         report(tgt).replacingOccurrences(of: cache, with: other),
                         report(tgt).replacingOccurrences(of: "20270120130000", with: "20270120130100")] {
            reject(TicketRenewal.run(ticket(), list: { [ticket()] }, details: { _ in metadata },
                                     renew: { _ in Issue.record("Unexpected renewal") },
                                     allowed: { true }, now: { now }))
        }
    }

    @Test func policyChangeWhileCheckingFlagsStopsRenewal() {
        var permitted = true
        reject(TicketRenewal.run(ticket(), list: { [ticket()] }, details: { _ in
            permitted = false
            return report(tgt)
        }, renew: { _ in Issue.record("Unexpected renewal") }, allowed: { permitted }, now: { now }))
    }

    @Test func changedOrExpiredDuringInspectionStopsBeforeWrite() {
        for fresh in [ticket(7200), ticket(id: other), ticket(active: false), ticket(expired: true)] {
            var inspected = false
            let result = TicketRenewal.run(ticket(), list: { [inspected ? fresh : ticket()] },
                details: { _ in
                    inspected = true
                    return report(tgt)
                }, renew: { _ in Issue.record("Unexpected renewal") }, allowed: { true }, now: { now })
            #expect(inspected)
            #expect(result == .unavailable)
        }
    }

    @Test func distinguishesMissingRenewableFlagFromTimeout() {
        let fixed = tgt.replacingOccurrences(of: "FRIA", with: "FIA")
        let result = TicketRenewal.run(ticket(), list: { [ticket()] }, details: { _ in report(fixed) },
            renew: { _ in Issue.record("Unexpected renewal") }, allowed: { true }, now: { now })
        #expect(result == .notRenewable)
        let timeout = TicketRenewal.run(ticket(), list: { [ticket()] }, details: { _ in report(tgt) },
            renew: { _ in throw KerberosError.timedOut }, allowed: { true }, now: { now })
        #expect(timeout == .unconfirmed)
    }

    @Test func successRequiresLongerExpiryOnTheSameDefault() {
        let later = ticket(7200)
        for after in [[later], [], [ticket()], [ticket(300)], [ticket(7200, id: other)],
                      [ticket(7200, account: "other@EXAMPLE.ORG")], [ticket(7200, active: false)],
                      [ticket(7200, expired: true)], [later, ticket(id: other)]] {
            var writes = 0
            let result = TicketRenewal.run(ticket(), list: { writes == 0 ? [ticket()] : after },
                details: { name in
                    #expect(name == cache)
                    return report(tgt)
                }, renew: { name in
                    #expect(name == cache)
                    writes += 1
                }, allowed: { true }, now: { now })
            #expect(writes == 1)
            if after == [later] {
                #expect(result == .renewed(now.addingTimeInterval(7200)))
            } else {
                reject(result)
            }
        }
    }

    @Test func commandFailuresStayPrivateAndNeverReportSuccess() {
        let error = NSError(domain: "PRIVATE_MARKER", code: 1, userInfo: [NSLocalizedDescriptionKey: "PRIVATE_MARKER"])
        for failure in ["details", "renew", "verify"] {
            var attempted = false
            reject(TicketRenewal.run(ticket(), list: {
                if attempted { throw error }
                return [ticket()]
            }, details: { _ in
                if failure == "details" { throw error }
                return report(tgt)
            }, renew: { _ in
                attempted = true
                if failure == "renew" { throw error }
            }, allowed: { true }, now: { now }))
            #expect(attempted == (failure != "details"))
        }
    }
}
