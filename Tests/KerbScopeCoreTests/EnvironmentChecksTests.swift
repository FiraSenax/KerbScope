import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct EnvironmentChecksTests {
    @Test func dnsLimitsIncludeTheServiceAndTransportLabels() async {
        let label = String(repeating: "a", count: 63)
        let maximum = [label, label, label, String(repeating: "b", count: 46)].joined(separator: ".")
        for value in ["EXAMPLE.COM", "eng-2.example.test", "a.b", maximum] {
            #expect(EnvironmentChecks.validRealm(value))
        }
        for value in ["", "EXAMPLE", "corp..test", ".corp.test", "corp.test.", "corp-.test",
                      "-corp.test", "corp.tést", "corp.test\n", "a.test\0.com", "_service.corp.test",
                      "a.test:88", "https://a.test", "a@test.com", "127.0.0.1", "a\\046b.test",
                      "a" + label + ".test", maximum + "c"] {
            #expect(!EnvironmentChecks.validRealm(value))
        }
        #expect(await EnvironmentChecks.dns(realm: "") == .invalid)
    }

    @Test func inconclusiveDNSIsNeverAbsence() {
        #expect(EnvironmentChecks.combine(udp: 2, tcp: 1) == .found(udp: 2, tcp: 1))
        #expect(EnvironmentChecks.combine(udp: 0, tcp: 1) == .found(udp: 0, tcp: 1))
        #expect(EnvironmentChecks.combine(udp: 0, tcp: 0) == .missing)
        #expect(EnvironmentChecks.combine(udp: 1, tcp: nil) == .partial)
        #expect(EnvironmentChecks.combine(udp: nil, tcp: 2) == .partial)
        #expect(EnvironmentChecks.combine(udp: nil, tcp: 0) == .unavailable)
        #expect(EnvironmentChecks.combine(udp: nil, tcp: nil) == .unavailable)
    }

    @Test func srvDataIsBoundedAndRootTargetIsNotAService() {
        func count(_ bytes: [UInt8]) -> Int? { bytes.withUnsafeBytes { SRVRecord.count($0) } }
        let head: [UInt8] = [0, 0, 0, 0, 0, 88]
        #expect(count(head + [1, 97, 1, 98, 0]) == 1)
        #expect(count(head + [0]) == 0)
        #expect(count(head) == nil)
        #expect(count(head + [0, 1]) == nil)
        #expect(count(head + [1, 97]) == nil)
        #expect(count(head + [3, 97, 0]) == nil)
        #expect(count(head + [192, 12, 0]) == nil)
        #expect(count([0, 0, 0, 0, 0, 0, 1, 97, 0]) == nil)
        #expect(count(Array(repeating: 0, count: 262)) == nil)
    }

    @Test func clockRequestHasAFixedOriginAndNoBody() {
        let request = EnvironmentChecks.clockRequest()
        #expect(request.url?.absoluteString == "https://www.apple.com/")
        #expect(request.httpMethod == "HEAD")
        #expect(request.httpBody == nil)
        #expect(request.timeoutInterval == 5)
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache, no-store")
    }

    private func estimate(url: String = "https://www.apple.com/", code: Int = 200, age: String? = nil,
                          stamp: String? = "Thu, 01 Jan 1970 00:01:40 GMT", local: Double = 90,
                          duration: Double = 2, elapsed: Double = 2) throws -> ClockResult {
        var headers = [String: String]()
        headers["Date"] = stamp
        headers["Age"] = age
        let endpoint = try #require(URL(string: url))
        let http = try #require(HTTPURLResponse(url: endpoint, statusCode: code,
                                              httpVersion: "HTTP/1.1", headerFields: headers))
        let start = Date(timeIntervalSince1970: local)
        return EnvironmentChecks.estimate(http, start: start, end: start.addingTimeInterval(duration), elapsed: elapsed)
    }

    @Test func macMinusServerUsesMidpointAndIncludesUncertainty() throws {
        #expect(try estimate() == .offset(seconds: -9, uncertainty: 2))
        #expect(try estimate(age: "0", local: 102) == .offset(seconds: 3, uncertainty: 2))
    }

    @Test func clockRejectsStaleMalformedRedirectedOrUnreliableResponses() throws {
        #expect(try estimate(url: "https://other.invalid/") == .unavailable)
        #expect(try estimate(code: 302) == .unavailable)
        #expect(try estimate(code: 503) == .unavailable)
        #expect(try estimate(stamp: nil) == .unavailable)
        #expect(try estimate(stamp: "Wed, 01 Jan 1970 00:01:40 GMT") == .unavailable)
        #expect(try estimate(stamp: "Thu, 99 Jan 1970 00:01:40 GMT") == .unavailable)
        #expect(try estimate(age: "1") == .unavailable)
        #expect(try estimate(age: "bad") == .unavailable)
        #expect(try estimate(duration: 6, elapsed: 6) == .unavailable)
        #expect(try estimate(duration: 3, elapsed: 2) == .unavailable)
        #expect(try estimate(duration: -1, elapsed: 1) == .unavailable)
    }
}
