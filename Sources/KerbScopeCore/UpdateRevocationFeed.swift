import Foundation

/// A separate public endpoint, independent of the Sparkle appcast and its signing key.
public enum UpdateRevocationFeed {
    static let source = "https://raw.githubusercontent.com/FiraSenax/KerbScope/main/Resources/revoked-update-keys.json"

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        config.httpAdditionalHeaders = ["User-Agent": "KerbScope"]
        return config
    }

    public static func fetch() async -> Data? {
        try? await fetch(source, limit: UpdateRevocations.byteLimit)
    }

    /// Discovery only. Sparkle must still authenticate the selected feed and its archive.
    public static func candidateFeed(current: String, enabled: Bool) async throws -> URL? {
        try await candidateFeed(current: current, enabled: enabled, load: {
            try await fetch("https://api.github.com/repos/FiraSenax/KerbScope/releases?per_page=30",
                            limit: UpdatePolicy.releaseListByteLimit)
        }, sleep: { try await Task.sleep(for: $0) })
    }

    static func candidateFeed(current: String, enabled: Bool, load: () async throws -> Data,
                              sleep: (Duration) async throws -> Void) async throws -> URL? {
        guard enabled else { return nil }
        var delays = [Duration.seconds(1), .seconds(2)].makeIterator()
        while true {
            try Task.checkCancellation()
            let data: Data
            do { data = try await load() }
            catch {
                try Task.checkCancellation()
                guard transient(error), let delay = delays.next() else { throw error }
                try await sleep(delay)
                continue
            }
            try Task.checkCancellation()
            return try UpdatePolicy.candidateFeed(from: data, current: current)
        }
    }

    struct HTTPFailure: Error {
        let statusCode: Int
        let hasRetryAfter: Bool
    }

    private static func transient(_ error: Error) -> Bool {
        if let http = error as? HTTPFailure {
            // Leave rate limits and explicit retry times to a later check.
            guard !http.hasRetryAfter else { return false }
            return http.statusCode == 408 || (500...599).contains(http.statusCode)
        }
        guard let urlError = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .notConnectedToInternet].contains(urlError.code)
    }

    private static func fetch(_ source: String, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string: source) else { throw URLError(.badURL) }
        let session = URLSession(configuration: configuration(), delegate: PublicOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.url?.absoluteString == source else {
            throw URLError(.badServerResponse)
        }
        guard http.statusCode == 200 else {
            throw HTTPFailure(statusCode: http.statusCode, hasRetryAfter: http.value(forHTTPHeaderField: "Retry-After") != nil)
        }
        guard http.expectedContentLength < limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count + 1 < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    // Reject redirects and both session- and task-level client authentication,
    // including integrated authentication on managed Macs. Keep normal TLS validation.
    final class PublicOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            return (trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await urlSession(session, didReceive: challenge)
        }
    }
}
