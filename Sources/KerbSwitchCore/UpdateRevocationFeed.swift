import Foundation

/// A separate public endpoint, independent of the Sparkle appcast and its signing key.
public enum UpdateRevocationFeed {
    static let source = "https://raw.githubusercontent.com/FiraSenax/kerbswitch/main/Resources/revoked-update-keys.json"

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        config.httpAdditionalHeaders = ["User-Agent": "KerbSwitch"]
        return config
    }

    public static func fetch() async -> Data? {
        guard !Task.isCancelled, let url = URL(string: source) else { return nil }
        let session = URLSession(configuration: configuration(), delegate: PublicOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.absoluteString == source,
                  http.expectedContentLength < UpdateRevocations.byteLimit else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, data.count + 1 < UpdateRevocations.byteLimit else { return nil }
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
