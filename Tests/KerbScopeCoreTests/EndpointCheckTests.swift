import Foundation
import Network
import Security
import Testing
@testable import KerbScopeCore

@Suite struct EndpointCheckTests {
    @Test func acceptsOnlyOneBoundedDNSName() async {
        let label = String(repeating: "a", count: 63)
        let maximum = [label, label, label, String(repeating: "z", count: 61)].joined(separator: ".")
        for value in ["login.example.com", "portal-12.CORP.TEST", "id.example.local", "xn--bcher-kva.test", maximum] {
            #expect(EndpointCheck.validHost(value))
        }
        for value in ["", "localhost", "localhost.", ".example.test", "login.example.test.",
                      "example..test", "-auth.example", "auth-.test", "auth.tést", "auth.test\n",
                      "login.example.test\0.com", "a" + label + ".test", maximum + "z",
                      " https://a.test", "https://a.test/", "a.test?x", "a.test/#auth", "a.test:443",
                      "name@host.test", "a.test,b.test", "a.test b.test", "a.test\\host", "_svc.test",
                      "[::1]", "127.0.0.1", "127.1", "127.0x1", "2130706433", "a%2etest"] {
            #expect(!EndpointCheck.validHost(value))
            #expect(await EndpointCheck.run(host: value) == .invalidHost)
        }
    }

    @MainActor @Test func cancellationBeforeStartSkipsTheConnection() async {
        let task = Task { @MainActor in await EndpointCheck.run(host: "example.invalid") }
        task.cancel()
        #expect(await task.value == .cancelled)
    }

    @Test func networkFailuresDoNotImplyTrustOrSuccessfulResolution() {
        for (error, expected) in [(NWError.dns(-65554), EndpointResult.dns), (.posix(.ECONNREFUSED), .refused),
                                  (.posix(.ETIMEDOUT), .timeout), (.posix(.ENETUNREACH), .unreachable),
                                  (.tls(errSSLNetworkTimeout), .timeout), (.tls(errSSLInternal), .handshake)] {
            let result = EndpointResult.failure(error)
            #expect(result == expected)
            #expect(result.certificate == "Unconfirmed")
            #expect(result.connection != "Host resolved and reached")
        }
    }

    @Test func distinguishesTrustFailuresFromLeafDates() {
        let success = EndpointResult.trusted(validFrom: nil, expires: nil)
        for (code, expected) in [(errSSLHostNameMismatch, EndpointResult.nameMismatch),
                                  (errSecHostNameMismatch, .nameMismatch), (errSSLCertExpired, .expired),
                                  (errSecCertificateExpired, .expired), (errSSLCertNotYetValid, .notYetValid),
                                  (errSSLUnknownRootCert, .untrusted), (errSecCertificateRevoked, .untrusted)] {
            let result = EndpointResult.failure(.tls(code))
            #expect(result == expected)
            #expect(result.certificate != success.certificate)
            #expect(result.connection == success.connection)
        }
    }
}
