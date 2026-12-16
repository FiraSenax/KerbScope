import CryptoKit
import Foundation

/// Only a newer stable KerbSwitch.zip from the matching GitHub tag is eligible.
/// Sparkle still authenticates the signed appcast, archive and application.
public enum UpdatePolicy {
    public static let maxArchiveSize: UInt64 = 50 * 1024 * 1024

    public static func accepts(current: String, version: String, asset: URL?, size: UInt64) -> Bool {
        guard size > 0, size <= maxArchiveSize,
              let installed = components(current), let proposed = components(version),
              installed.lexicographicallyPrecedes(proposed) else { return false }
        let source = "https://github.com/FiraSenax/kerbswitch/releases/download/v\(version)/KerbSwitch.zip"
        return asset?.absoluteString == source
    }

    private static func components(_ version: String) -> [UInt64]? {
        guard version.utf8.count <= 64 else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { UInt64($0) }
        guard numbers.map({ String($0) }).joined(separator: ".") == version else { return nil }
        return numbers
    }
}

/// A remote list can only add a permanent stop for this build's public key.
/// An offline or invalid response cannot grant trust or clear an earlier stop.
public final class UpdateRevocations {
    public enum Failure: Error { case invalidState, revoked }
    public static let byteLimit = 64 * 1024

    private let fingerprint: String
    private let readMarker: (String) throws -> String?
    private let saveMarker: (String) -> Void
    private var stopped = false

    public init(publicKey: Data, bundled: Data,
                readMarker: @escaping (String) throws -> String?,
                saveMarker: @escaping (String) -> Void) throws {
        guard publicKey.count == 32 else { throw Failure.invalidState }
        fingerprint = SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
        self.readMarker = readMarker
        self.saveMarker = saveMarker
        try verify(denied: Self.decode(bundled))
    }

    public func check(remote: Data? = nil) throws {
        try verify(denied: remote.flatMap { try? Self.decode($0) } ?? [])
    }

    private func verify(denied: Set<String>) throws {
        if stopped { throw Failure.revoked }
        if denied.contains(fingerprint) {
            stopped = true
            saveMarker(fingerprint)
            throw Failure.revoked
        }
        let saved: String?
        do { saved = try readMarker(fingerprint) }
        catch { throw Failure.invalidState }
        if let saved {
            guard saved == fingerprint else { throw Failure.invalidState }
            stopped = true
            throw Failure.revoked
        }
    }

    static func decode(_ data: Data) throws -> Set<String> {
        guard data.count < byteLimit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.count == 2, let version = object["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), !CFNumberIsFloatType(version),
              version == 1, let hashes = object["revoked"] as? [String], hashes.count <= 256,
              hashes.allSatisfy({ $0.wholeMatch(of: #/[a-f0-9]{64}/#) != nil }) else {
            throw Failure.invalidState
        }
        return Set(hashes)
    }
}
