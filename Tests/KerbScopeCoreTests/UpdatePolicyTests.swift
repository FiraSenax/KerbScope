import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct UpdatePolicyTests {
    private let expected = "https://github.com/FiraSenax/KerbScope/releases/download/v0.10.0/KerbScope.zip"
    private let key = Data(repeating: 0, count: 32)
    private let fingerprint = "66687aadf862bd776c8fc18b8e9f8e20089714856ee233b3902a591d0d5f2925"
    private typealias Failure = UpdateRevocations.Failure

    @Test func onlyNewerStableVersionsWithBoundedSizes() {
        func accepts(_ version: String, size: UInt64 = 10) -> Bool {
            let url = URL(string: expected.replacingOccurrences(of: "0.10.0", with: version))
            return UpdatePolicy.accepts(current: "0.9.9", version: version, asset: url, size: size)
        }
        #expect(accepts("0.10.0"))
        #expect(accepts("1.0.0", size: 50 * 1024 * 1024))
        #expect(!accepts("1.0.0", size: 0))
        #expect(!accepts("1.0.0", size: 50 * 1024 * 1024 + 1))
        for value in ["0.9.9", "0.9.8", "1.0.0-rc.2", "1.0.0+1", "v1.0.0", "01.0.0", "+1.0.0",
                      "1.0", "1..0", "1.0.0.", "1.0.0\n", "18446744073709551616.0.0"] {
            #expect(!accepts(value))
        }
        #expect(!UpdatePolicy.accepts(current: "unknown", version: "0.10.0", asset: URL(string: expected), size: 1))
    }

    @Test func archiveIsBoundToOneOriginTagAndFile() {
        let changes = [("https:", "http:"), ("github.com", "github.com.example.org"), ("github.com", "x@github.com"),
                       ("github.com", "github.com:443"), ("FiraSenax", "someone"),
                       ("/KerbScope/releases/", "/kerbswitch/releases/"), ("KerbScope.zip", "KerbSwitch.zip"),
                       ("v0.10.0", "v0.10.1"), ("v0.10.0", "v0.10.0%2fother"), (".zip", ".dmg"),
                       (".zip", ".zip?download=1"), (".zip", ".zip#anchor")]
        for (part, replacement) in changes {
            let url = URL(string: expected.replacingOccurrences(of: part, with: replacement))
            #expect(!UpdatePolicy.accepts(current: "0.9.9", version: "0.10.0", asset: url, size: 1))
        }
        #expect(!UpdatePolicy.accepts(current: "0.9.9", version: "0.10.0", asset: nil, size: 1))
    }

    private func list(_ hashes: [String] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": 1, "revoked": hashes])
    }

    @Test func strictFormatAndLimits() throws {
        for json in ["{}", "[]", #"{"version":true,"revoked":[]}"#, #"{"version":1.0,"revoked":[]}"#,
                     #"{"version":2,"revoked":[]}"#, #"{"version":1,"revoked":[1]}"#,
                     #"{"version":1,"revoked":[],"trusted":[]}"#] {
            #expect(throws: Failure.invalidState) { try UpdateRevocations.decode(Data(json.utf8)) }
        }
        for bad in ["", fingerprint.uppercased(), fingerprint + "\n", String(repeating: "g", count: 64)] {
            #expect(throws: Failure.invalidState) { try UpdateRevocations.decode(list([bad])) }
        }
        let many = (0..<256).map { String(format: "%064x", $0) }
        #expect(try UpdateRevocations.decode(list(many)).count == 256)
        #expect(throws: Failure.invalidState) { try UpdateRevocations.decode(list(many + [fingerprint])) }
        var padded = try list()
        padded.append(Data(repeating: 32, count: 65_535 - padded.count))
        #expect(try UpdateRevocations.decode(padded).isEmpty)
        padded.append(32)
        #expect(throws: Failure.invalidState) { try UpdateRevocations.decode(padded) }
    }

    @Test func remoteStopSurvivesOlderListsOfflineAndRestart() throws {
        var markers: [String: String] = [:]
        func load(_ publicKey: Data) throws -> UpdateRevocations {
            try UpdateRevocations(publicKey: publicKey, bundled: list(),
                                  readMarker: { markers[$0] }, saveMarker: { markers[$0] = $0 })
        }
        let live = try load(key)
        try live.check(remote: Data("broken".utf8))
        try live.check(remote: list([String(repeating: "a", count: 64)]))
        #expect(markers.isEmpty)
        #expect(throws: Failure.revoked) { try live.check(remote: list([fingerprint])) }
        #expect(markers == [fingerprint: fingerprint])
        #expect(throws: Failure.revoked) { try live.check(remote: list()) }
        #expect(throws: Failure.revoked) { try live.check() }
        #expect(throws: Failure.revoked) { try load(key) }
        // A different key can only arrive with a new build.
        try load(Data(repeating: 1, count: 32)).check()
        markers.removeAll()
        #expect(throws: Failure.revoked) { try live.check() }
    }

    @Test func bundledRevocationPersistsAndUnreadableLocalEvidenceBlocks() throws {
        var saved: String?
        #expect(throws: Failure.revoked) {
            try UpdateRevocations(publicKey: key, bundled: list([fingerprint]),
                                  readMarker: { _ in nil }, saveMarker: { saved = $0 })
        }
        #expect(saved == fingerprint)
        #expect(throws: Failure.invalidState) {
            try UpdateRevocations(publicKey: key, bundled: Data(), readMarker: { _ in nil }, saveMarker: { _ in })
        }
        #expect(throws: Failure.invalidState) {
            try UpdateRevocations(publicKey: Data(), bundled: list(), readMarker: { _ in nil }, saveMarker: { _ in })
        }
        #expect(throws: Failure.invalidState) {
            try UpdateRevocations(publicKey: key, bundled: list(), readMarker: { _ in "invalid" }, saveMarker: { _ in })
        }
        let status = try UpdateRevocations(publicKey: key, bundled: list(), readMarker: { _ in
            if saved == nil { throw CocoaError(.fileReadNoPermission) }
            return nil
        }, saveMarker: { _ in })
        saved = nil
        #expect(throws: Failure.invalidState) { try status.check(remote: list()) }
    }

    @Test func revocationLookupDoesNotShareCredentialsOrFollowRedirects() async throws {
        let config = UpdateRevocationFeed.configuration()
        #expect(config.urlCredentialStorage == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.urlCache == nil)
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: UpdateRevocationFeed.source))
        let redirect = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let target = try #require(URL(string: "https://example.invalid/blocked"))
        let task = session.dataTask(with: url) // Suspended. No network request.
        let result = await UpdateRevocationFeed.PublicOnly().urlSession(session, task: task,
            willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: target))
        #expect(result == nil)
    }
}
