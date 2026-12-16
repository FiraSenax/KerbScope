import Foundation
import dnssd

public enum DNSResult: Equatable, Sendable {
    case found(udp: Int, tcp: Int), missing, partial, unavailable, invalid
}

public enum ClockResult: Equatable, Sendable {
    /// Local time minus the HTTPS server's Date. A positive offset means the Mac is ahead.
    case offset(seconds: Double, uncertainty: Double)
    case unavailable
}

/// One-shot diagnostics. No service endpoints or time-setting operations.
public enum EnvironmentChecks {
    public static func validRealm(_ realm: String) -> Bool {
        // The absolute query has at most 253 printable bytes before the final dot.
        guard realm.utf8.count <= 253 - "_kerberos._udp.".utf8.count else { return false }
        let labels = realm.utf8.split(separator: 46, omittingEmptySubsequences: false)
        func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
        guard labels.count >= 2, labels.last?.contains(where: letter) == true else { return false }
        return labels.allSatisfy {
            (1...63).contains($0.count) && $0.first != 45 && $0.last != 45 &&
                $0.allSatisfy { letter($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    public static func dns(realm: String) async -> DNSResult {
        guard validRealm(realm) else { return .invalid }
        guard !Task.isCancelled else { return .unavailable }
        async let udp = SRVQuery().count("_kerberos._udp.\(realm).")
        async let tcp = SRVQuery().count("_kerberos._tcp.\(realm).")
        let result = await combine(udp: udp, tcp: tcp)
        return Task.isCancelled ? .unavailable : result
    }

    /// A zero is an explicit negative response. Timeouts and errors are nil.
    static func combine(udp: Int?, tcp: Int?) -> DNSResult {
        guard let udp, let tcp else {
            return (udp ?? 0) > 0 || (tcp ?? 0) > 0 ? .partial : .unavailable
        }
        return udp + tcp > 0 ? .found(udp: udp, tcp: tcp) : .missing
    }

    static let clockURL = "https://www.apple.com/"

    static func clockRequest() -> URLRequest {
        var request = URLRequest(url: URL(string: clockURL)!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: 5)
        request.httpMethod = "HEAD"
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    public static func clock() async -> ClockResult {
        guard !Task.isCancelled else { return .unavailable }
        // Share the public-only HTTPS policy: no cookies, credentials, cache or redirects.
        let config = UpdateRevocationFeed.configuration()
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config, delegate: UpdateRevocationFeed.PublicOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let request = clockRequest()
        let start = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        do {
            // Only inspect headers. Never consume a response body, even if a server sends one.
            let (_, response) = try await session.bytes(for: request)
            let end = Date()
            let elapsed = ProcessInfo.processInfo.systemUptime - uptime
            guard !Task.isCancelled, let http = response as? HTTPURLResponse else { return .unavailable }
            return estimate(http, start: start, end: end, elapsed: elapsed)
        } catch { return .unavailable }
    }

    static func estimate(_ http: HTTPURLResponse, start: Date, end: Date, elapsed: Double) -> ClockResult {
        let duration = end.timeIntervalSince(start)
        guard http.url?.absoluteString == clockURL, http.statusCode == 200,
              (0...5).contains(elapsed), duration >= 0, abs(duration - elapsed) < 0.1,
              (http.value(forHTTPHeaderField: "Age") ?? "0") == "0",
              let stamp = http.value(forHTTPHeaderField: "Date"), stamp.utf8.count == 29 else { return .unavailable }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let server = parser.date(from: stamp), parser.string(from: server) == stamp else { return .unavailable }
        // HTTP dates have whole-second precision and can be generated anywhere in the round trip.
        let offset = start.timeIntervalSince(server) + duration / 2
        return .offset(seconds: offset, uncertainty: 1 + max(duration, elapsed) / 2)
    }
}

/// DNS-SD returns SRV data as priority, weight, port, then an uncompressed DNS name.
/// RFC 2782 uses the root target alone to signal an unavailable service.
enum SRVRecord {
    static func count(_ data: UnsafeRawBufferPointer) -> Int? {
        guard (7...261).contains(data.count) else { return nil }
        if data.count == 7 { return data[6] == 0 ? 0 : nil }
        guard data[4] != 0 || data[5] != 0 else { return nil }
        var index = 6
        while index < data.count {
            let length = Int(data[index])
            index += 1
            if length == 0 { return index == data.count ? 1 : nil }
            guard length <= 63, index + length < data.count else { return nil }
            index += length
        }
        return nil
    }
}

/// All mutable state, callbacks, cancellation and deallocation use one serial queue.
private final class SRVQuery: @unchecked Sendable {
    private let queue = DispatchQueue(label: "KerbScope.SRV")
    private var ref: DNSServiceRef?
    private var continuation: CheckedContinuation<Int?, Never>?
    private var cancelled = false
    private var replies = 0
    private var count = 0
    private var root = false

    func count(_ name: String) async -> Int? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { self.start(name, continuation) }
            }
        } onCancel: {
            queue.async {
                self.cancelled = true
                self.finish(nil)
            }
        }
    }

    private func start(_ name: String, _ completion: CheckedContinuation<Int?, Never>) {
        continuation = completion
        guard !cancelled else { return finish(nil) }
        let flags = DNSServiceFlags(kDNSServiceFlagsReturnIntermediates | kDNSServiceFlagsTimeout)
        var service: DNSServiceRef?
        let result = DNSServiceQueryRecord(&service, flags, 0, name, UInt16(kDNSServiceType_SRV),
                                           UInt16(kDNSServiceClass_IN), { _, flags, _, error, _, type, rrclass,
                                                                         length, data, _, context in
            guard let context else { return }
            let query = Unmanaged<SRVQuery>.fromOpaque(context).takeUnretainedValue()
            query.receive(error, flags, type, rrclass, length, data)
        }, Unmanaged.passUnretained(self).toOpaque())
        guard result == kDNSServiceErr_NoError, let service else { return finish(nil) }
        ref = service
        guard DNSServiceSetDispatchQueue(service, queue) == kDNSServiceErr_NoError else { return finish(nil) }
        // Keep the callback context alive until the operation has been deallocated.
        queue.asyncAfter(deadline: .now() + 5) { self.finish(nil) }
    }

    private func receive(_ error: DNSServiceErrorType, _ flags: DNSServiceFlags, _ type: UInt16,
                         _ rrclass: UInt16, _ length: UInt16, _ data: UnsafeRawPointer?) {
        guard error == kDNSServiceErr_NoError else {
            return finish(error == kDNSServiceErr_NoSuchRecord && replies == 0 ? 0 : nil)
        }
        replies += 1
        guard replies <= 128, type == kDNSServiceType_SRV, rrclass == kDNSServiceClass_IN,
              flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, let data,
              let value = SRVRecord.count(UnsafeRawBufferPointer(start: data, count: Int(length))) else {
            return finish(nil)
        }
        if value == 0 { root = true }
        count += value
        guard !root || replies == 1 else { return finish(nil) }
        if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 { finish(count) }
    }

    private func finish(_ result: Int?) {
        guard let completion = continuation else { return }
        continuation = nil
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
        completion.resume(returning: result)
    }
}
