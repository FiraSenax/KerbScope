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
        await fetch(source, limit: UpdateRevocations.byteLimit)
    }

    /// Discovery only. Sparkle must still authenticate the selected feed and its archive.
    public static func candidateFeed(current: String, enabled: Bool) async -> URL? {
        guard enabled, let data = await fetch(
            "https://api.github.com/repos/FiraSenax/KerbScope/releases?per_page=30",
            limit: UpdatePolicy.releaseListByteLimit
        ) else { return nil }
        return UpdatePolicy.candidateFeed(from: data, current: current)
    }

    private static func fetch(_ source: String, limit: Int) async -> Data? {
        guard !Task.isCancelled, let url = URL(string: source) else { return nil }
        let session = URLSession(configuration: configuration(), delegate: PublicOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.absoluteString == source,
                  http.expectedContentLength < limit else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, data.count + 1 < limit else { return nil }
                data.append(byte)
            }
            return data
        } catch { return nil }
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
