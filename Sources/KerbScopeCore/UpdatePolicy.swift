import CryptoKit
import Foundation

/// Sparkle asks for the feed synchronously. Only a successful lookup with no
/// newer candidate can select the default feed on the candidate channel.
public struct UpdatePreflight {
    public enum Discovery: Equatable {
        case ready(URL?), failed, reviewExistingOffer
    }
    public enum Action: Equatable {
        case checkManually, refreshManual, showFailure, checkInBackground
    }

    private var refreshedAt: Date?
    private var result: Discovery?
    private var backgroundPending = false
    private var waitingForSessionEnd = false
    public private(set) var manualPending = false
    public var pending: Bool { manualPending || backgroundPending }
    public var failed: Bool { result == .failed }

    public init() {}

    public mutating func begin(manual: Bool = false) {
        refreshedAt = nil
        result = nil
        if manual { deferManualCheck() }
    }

    public mutating func deferManualCheck() {
        manualPending = true
        backgroundPending = false
    }

    /// Ticket work may begin during either Sparkle's asynchronous installer
    /// probe or its subsequent appcast fetch. Only retry a user request.
    public mutating func canContinueCheck(manual: Bool, ticketBusy: Bool) -> Bool {
        guard ticketBusy else { return true }
        if manual {
            deferManualCheck()
            waitingForSessionEnd = true
        }
        return false
    }

    public mutating func complete(_ discovery: Discovery, now: Date = Date()) {
        result = discovery
        refreshedAt = now
    }

    public func discovery(at now: Date = Date()) -> Discovery? {
        guard let refreshedAt, abs(refreshedAt.timeIntervalSince(now)) <= 120 else { return nil }
        return result
    }

    public mutating func deferBackgroundCheck() {
        if !manualPending { backgroundPending = true }
    }

    /// Either ticket work or a Sparkle session can finish before the lookup.
    /// Consume each request once, and never retry a failed lookup in a loop.
    public mutating func takeAction(canCheck: Bool, sessionActive: Bool, hasReminder: Bool = false,
                                    now: Date = Date()) -> Action? {
        // canCheck may already be true for a progress window belonging to the
        // cancelled check. Bringing it forward would consume the user's retry.
        guard canCheck, !waitingForSessionEnd || !sessionActive,
              result != nil || waitingForSessionEnd else { return nil }
        if manualPending {
            waitingForSessionEnd = false
            manualPending = false
            if hasReminder && sessionActive { return .checkManually }
            switch discovery(at: now) {
            case .ready: return .checkManually
            case .failed: return .showFailure
            case .reviewExistingOffer, nil: return .refreshManual
            }
        }
        guard backgroundPending, !sessionActive else { return nil }
        backgroundPending = false
        guard case .ready = discovery(at: now) else { return nil }
        return .checkInBackground
    }
}

/// Only a newer KerbScope.zip from the matching channel and GitHub tag is eligible.
/// Sparkle still authenticates the signed appcast, archive and application.
public struct UpdatePolicy: Equatable, Sendable {
    public let management: ManagedPolicy.UpdateManagement
    public let channel: ManagedPolicy.UpdateChannel?
    public let valid: Bool

    public init(_ policy: ManagedPolicy) {
        management = policy.updateManagement
        channel = policy.updateChannel
        valid = policy.invalid.isDisjoint(with: [.updateManagement, .updateChannel])
    }

    public var allowsSparkle: Bool { valid && management != .intune }

    public func includesCandidates(userPreference: Bool) -> Bool {
        guard allowsSparkle else { return false }
        return channel.map { $0 == .rc } ?? userPreference
    }

    /// Sparkle won't start a second check while an existing offer awaits a decision.
    /// Never refocus a forbidden candidate or replay a discarded installation.
    public func requiresRestart(sessionActive: Bool, activeChannel: String?, userPreference: Bool,
                                relaunchDiscarded: Bool) -> Bool {
        guard sessionActive, allowsSparkle else { return false }
        return relaunchDiscarded || (activeChannel == "rc" && !includesCandidates(userPreference: userPreference))
    }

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

    /// A valid list with no newer candidate selects Stable. An unusable list
    /// cannot tell us whether the installed version is current.
    public static func candidateFeed(from data: Data, current: String) throws -> URL? {
        guard data.count < releaseListByteLimit, let installed = Version(current),
              let releases = try? JSONDecoder().decode([Release].self, from: data),
              releases.count <= 100 else { throw URLError(.cannotParseResponse) }
        var newest: Version?
        for release in releases where !release.draft {
            guard release.tag.utf8.count <= 65, release.tag.hasPrefix("v"),
                  let version = Version(String(release.tag.dropFirst()), separator: "-rc."),
                  release.prerelease == (version.candidate != nil) else { throw URLError(.cannotParseResponse) }
            if newest.map({ $0 < version }) ?? true { newest = version }
        }
        guard let newest else { throw URLError(.cannotParseResponse) }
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
