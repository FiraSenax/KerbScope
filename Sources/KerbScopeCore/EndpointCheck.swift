import Foundation
import Network
import Security

/// No host, address, certificate, or raw network error is carried out of the probe.
public enum EndpointResult: Equatable, Sendable {
    case trusted(validFrom: Date?, expires: Date?)
    case invalidHost, cancelled, timeout, dns, refused, unreachable
    case nameMismatch, expired, notYetValid, untrusted, handshake

    static func failure(_ error: NWError) -> Self {
        switch error {
        case .dns: return .dns
        case .posix(.ECONNREFUSED): return .refused
        case .posix(.ETIMEDOUT): return .timeout
        case .tls(let code):
            switch code {
            case errSSLHostNameMismatch, errSecHostNameMismatch: return .nameMismatch
            case errSSLCertExpired, errSecCertificateExpired: return .expired
            case errSSLCertNotYetValid, errSecCertificateNotValidYet: return .notYetValid
            case errSSLUnknownRootCert, errSSLNoRootCert, errSSLXCertChainInvalid,
                 errSecNotTrusted, errSecCertificateRevoked, errSecCreateChainFailed: return .untrusted
            case errSSLNetworkTimeout: return .timeout
            default: return .handshake
            }
        default: return .unreachable
        }
    }

    public var connection: String {
        switch self {
        case .invalidHost, .cancelled: return "Not checked"
        case .dns: return "Name resolution failed"
        case .refused: return "Connection refused"
        case .timeout: return "Timed out"
        case .unreachable: return "Connection unavailable"
        case .handshake: return "TLS handshake failed"
        default: return "Host resolved and reached"
        }
    }

    public var certificate: String {
        switch self {
        case .trusted: return "Trusted for this host"
        case .nameMismatch: return "Host name mismatch"
        case .expired: return "Expired certificate in chain"
        case .notYetValid: return "Certificate not yet valid"
        case .untrusted: return "Chain not trusted"
        default: return "Unconfirmed"
        }
    }
}

public enum EndpointCheck {
    /// One DNS name only. The final label starts with a letter to reject numeric
    /// addresses including compact and hexadecimal IPv4 spellings.
    public static func validHost(_ host: String) -> Bool {
        guard host.utf8.count <= 253 else { return false }
        let labels = host.utf8.split(separator: 46, omittingEmptySubsequences: false)
        func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
        guard labels.count >= 2, let first = labels.last?.first, letter(first) else { return false }
        return labels.allSatisfy {
            (1...63).contains($0.count) && $0.first != 45 && $0.last != 45 &&
                $0.allSatisfy { letter($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    public static func run(host: String) async -> EndpointResult {
        guard validHost(host) else { return .invalidHost }
        guard !Task.isCancelled else { return .cancelled }
        let result = await TLSProbe().connect(host.lowercased())
        return Task.isCancelled ? .cancelled : result
    }
}

/// All state, including timeout and cancellation, runs on this single queue.
private final class TLSProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "KerbScope.EndpointCheck")
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<EndpointResult, Never>?
    private var cancelled = false

    func connect(_ host: String) async -> EndpointResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { completion in
                queue.async {
                    self.continuation = completion
                    if self.cancelled { self.finish(.cancelled) }
                    else { self.start(host) }
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.finish(.cancelled)
            }
        }
    }

    private func start(_ host: String) {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        // Absolute DNS lookup, undotted TLS name. Leave trust evaluation to macOS.
        sec_protocol_options_set_tls_server_name(options, host)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_challenge_block(options, { _, reply in reply(nil) }, queue)
        let socket = NWConnection(host: .name(host + ".", nil), port: .https,
                                  using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        connection = socket
        socket.stateUpdateHandler = { [weak self] state in
            guard let self, let active = self.connection else { return }
            switch state {
            case .ready: self.finish(Self.inspect(active))
            case .waiting(let error), .failed(let error): self.finish(.failure(error))
            case .cancelled: self.finish(.cancelled)
            default: break
            }
        }
        socket.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { self.finish(.timeout) }
    }

    private func finish(_ result: EndpointResult) {
        guard let continuation else { return }
        self.continuation = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        continuation.resume(returning: result)
    }

    private static func inspect(_ socket: NWConnection) -> EndpointResult {
        guard let tls = socket.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return .handshake }
        var leaf: SecCertificate?
        _ = sec_protocol_metadata_access_peer_certificate_chain(tls.securityProtocolMetadata) { certificate in
            if leaf == nil { leaf = sec_certificate_copy_ref(certificate).takeRetainedValue() }
        }
        guard let leaf else { return .trusted(validFrom: nil, expires: nil) }
        if #available(macOS 15, *) {
            return .trusted(validFrom: SecCertificateCopyNotValidBeforeDate(leaf) as Date?,
                            expires: SecCertificateCopyNotValidAfterDate(leaf) as Date?)
        }
        let ids = [kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter] as CFArray
        let values = SecCertificateCopyValues(leaf, ids, nil) as? [String: [String: Any]]
        func date(_ id: CFString) -> Date? {
            guard let seconds = values?[id as String]?[kSecPropertyKeyValue as String] as? Double,
                  seconds.isFinite else { return nil }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        return .trusted(validFrom: date(kSecOIDX509V1ValidityNotBefore),
                        expires: date(kSecOIDX509V1ValidityNotAfter))
    }
}
