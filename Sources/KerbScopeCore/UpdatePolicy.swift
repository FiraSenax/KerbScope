import CryptoKit
import Foundation

/// Sparkle asks for the feed synchronously. A scheduled check after sleep can
/// arrive before the release list does, so wait for both operations to finish.
public struct UpdatePreflight {
    private var refreshedAt: Date?
    private var feed: URL?
    private var pending = false

    public init() {}

    public mutating func begin() {
        refreshedAt = nil
        feed = nil
    }

    public mutating func complete(feed: URL?, now: Date = Date()) {
        self.feed = feed
        refreshedAt = now
    }

    public func isFresh(at now: Date = Date()) -> Bool {
        guard let refreshedAt else { return false }
        return abs(refreshedAt.timeIntervalSince(now)) <= 120
    }

    public func candidateFeed(at now: Date = Date()) -> URL? {
        isFresh(at: now) ? feed : nil
    }

    public mutating func deferIfNeeded(at now: Date = Date()) -> Bool {
        guard !isFresh(at: now) else { return false }
        pending = true
        return true
    }

    public mutating func takeRetry(refreshing: Bool, sessionActive: Bool, now: Date = Date()) -> Bool {
        guard pending, !refreshing, !sessionActive else { return false }
        pending = false
        return isFresh(at: now)
    }
}

/// Only a newer KerbScope.zip from the matching channel and GitHub tag is eligible.
/// Sparkle still authenticates the signed appcast, archive and application.
public enum UpdatePolicy {
    public static let maxArchiveSize: UInt64 = 50 * 1024 * 1024
    public static let releaseListByteLimit = 2 * 1024 * 1024
    private static let download = "https://github.com/FiraSenax/KerbScope/releases/download/v"

    public static func accepts(current: String, version: String, asset: URL?, size: UInt64,
                               displayVersion: String? = nil, channel: String? = nil,
                               includeCandidates: Bool = false) -> Bool {
        guard size > 0, size <= maxArchiveSize,
              let installed = Version(current), let proposed = Version(version),
              installed < proposed else { return false }
        if proposed.candidate != nil {
            guard includeCandidates, channel == "rc", displayVersion == proposed.release else { return false }
        } else {
            guard channel == nil, displayVersion == nil || displayVersion == proposed.release else { return false }
        }
        return asset?.absoluteString == "\(download)\(proposed.release)/KerbScope.zip"
    }

    public static func releaseVersion(forBuild build: String) -> String? {
        Version(build)?.release
    }

    /// Discovery only. Construct the URL locally and fall back to the stable feed
    /// when a final release supersedes the candidates or discovery fails.
    public static func candidateFeed(from data: Data, current: String) -> URL? {
        guard data.count < releaseListByteLimit, let installed = Version(current),
              let releases = try? JSONDecoder().decode([Release].self, from: data),
              releases.count <= 100 else { return nil }
        var newest = installed
        for release in releases where !release.draft {
            guard release.tag.utf8.count <= 65, release.tag.hasPrefix("v"),
                  let version = Version(String(release.tag.dropFirst()), separator: "-rc.") else { continue }
            guard release.prerelease == (version.candidate != nil) else { return nil }
            if newest < version { newest = version }
        }
        guard newest > installed, newest.candidate != nil else { return nil }
        return URL(string: "\(download)\(newest.release)/appcast.xml")
    }

    private struct Release: Decodable {
        let tag: String
        let draft: Bool
        let prerelease: Bool
        enum CodingKeys: String, CodingKey {
            case tag = "tag_name"
            case draft, prerelease
        }
    }

    /// macOS build 0.7.0fc1 corresponds to tag v0.7.0-rc.1. A final version
    /// sorts after every candidate with the same three numeric components.
    private struct Version: Comparable {
        let numbers: [UInt64]
        let candidate: UInt8?

        var release: String {
            numbers.map { String($0) }.joined(separator: ".") + (candidate.map { "-rc.\($0)" } ?? "")
        }

        init?(_ value: String, separator: String = "fc") {
            guard value.utf8.count <= 64 else { return nil }
            let fields = value.components(separatedBy: separator)
            guard fields.count <= 2 else { return nil }
            numbers = fields[0].split(separator: ".").compactMap { UInt64($0) }
            guard numbers.count == 3, numbers.map({ String($0) }).joined(separator: ".") == fields[0] else {
                return nil
            }
            if fields.count == 2 {
                guard let rc = UInt8(fields[1]), rc > 0, String(rc) == fields[1] else { return nil }
                candidate = rc
            } else {
                candidate = nil
            }
            guard release.utf8.count <= 64 else { return nil }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
            guard let candidate = lhs.candidate else { return false }
            return rhs.candidate.map { candidate < $0 } ?? true
        }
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
