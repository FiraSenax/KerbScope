import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct UpdateDiscoveryTests {
    private typealias Feed = UpdateRevocationFeed
    private let releases = Data(#"[{"tag_name":"v0.7.0-rc.2","draft":false,"prerelease":true}]"#.utf8)

    @Test func onlyOptedInChecksFetchReleases() async throws {
        var requests = 0
        for enabled in [false, true] {
            let feed = try await Feed.candidateFeed(current: "0.7.0fc2", enabled: enabled, load: {
                requests += 1
                return releases
            }, sleep: { _ in Issue.record("Unexpected retry") })
            #expect(feed == nil)
            #expect(requests == (enabled ? 1 : 0))
        }
    }

    @Test func timeoutThenServerFailureStillFindsCandidate() async throws {
        var attempts = 0
        var delays: [Duration] = []
        let feed = try await Feed.candidateFeed(current: "0.7.0fc1", enabled: true, load: {
            attempts += 1
            if attempts == 1 { throw URLError(.timedOut) }
            if attempts == 2 { throw Feed.HTTPFailure(statusCode: 503, hasRetryAfter: false) }
            return releases
        }, sleep: { delays.append($0) })
        #expect(attempts == 3)
        #expect(delays == [.seconds(1), .seconds(2)])
        #expect(feed?.absoluteString == "https://github.com/FiraSenax/KerbScope/releases/download/v0.7.0-rc.2/appcast.xml")
    }

    @Test func exhaustedRetriesThrowInsteadOfSelectingStable() async {
        var attempts = 0
        await #expect(throws: URLError.self) {
            try await Feed.candidateFeed(current: "0.7.0fc1", enabled: true, load: {
                attempts += 1
                throw URLError(.networkConnectionLost)
            }, sleep: { _ in })
        }
        #expect(attempts == 3)
    }

    @Test func rateLimitsRedirectsTLSAndMalformedDataFailImmediately() async {
        let failures: [Error?] = [
            Feed.HTTPFailure(statusCode: 403, hasRetryAfter: false),
            Feed.HTTPFailure(statusCode: 429, hasRetryAfter: false),
            Feed.HTTPFailure(statusCode: 503, hasRetryAfter: true),
            Feed.HTTPFailure(statusCode: 302, hasRetryAfter: false),
            URLError(.secureConnectionFailed), URLError(.dataLengthExceedsMaximum), nil
        ]
        for failure in failures {
            await #expect(throws: (any Error).self) {
                try await Feed.candidateFeed(current: "0.7.0fc1", enabled: true, load: {
                    if let failure { throw failure }
                    return Data("bad JSON".utf8)
                }, sleep: { _ in Issue.record("Unexpected retry") })
            }
        }
    }

    @Test func cancellationDuringBackoffStopsBeforeNextRequest() async {
        let check = Task {
            var attempts = 0
            await #expect(throws: CancellationError.self) {
                try await Feed.candidateFeed(current: "0.7.0fc1", enabled: true, load: {
                    attempts += 1
                    throw URLError(.timedOut)
                }, sleep: { _ in withUnsafeCurrentTask { $0?.cancel() } })
            }
            #expect(attempts == 1)
        }
        await check.value
    }
}
