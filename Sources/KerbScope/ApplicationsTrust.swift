import Foundation
import KerbScopeCore
import Security

enum ClientError: LocalizedError {
    case location, signature, identity, changed, unavailable

    var errorDescription: String? {
        switch self {
        case .location: return "Choose an installed application on a local disk in Applications."
        case .signature: return "The application’s Apple, App Store or Developer ID signature could not be verified."
        case .identity: return "The selected application or publisher does not match the expected identity."
        case .changed: return "The application changed. Verify the installation and choose it again."
        case .unavailable: return "This application is no longer available. Choose its installation again."
        }
    }
}

/// A pin survives signed updates. The in-memory approval is for this exact
/// build only, so an update during a ticket change cancels the launch.
struct ClientApproval: Sendable, Equatable {
    let pin: ClientPin
    private let codeHash: Data
    var name: String { pin.name }

    /// Catch replacement of the bundle during the final ticket read. The full
    /// signature and publisher check in verify() must already have succeeded.
    func stillMatchesBuild() -> Bool {
        var code: SecStaticCode?
        var attributes: CFDictionary?
        guard pin.url.resolvingSymlinksInPath() == pin.url,
              SecStaticCodeCreateWithPath(pin.url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &attributes) == errSecSuccess,
              let info = attributes as? [String: Any],
              let current = info[kSecCodeInfoUnique as String] as? Data else { return false }
        return current == codeHash
    }

    static func verify(_ candidate: URL, profile: ClientProfile?, saved: ClientPin? = nil) async throws -> Self {
        let ownID = Bundle.main.bundleIdentifier
        let result = try await Task.detached(priority: .userInitiated) {
            try inspect(candidate, profile: profile, saved: saved, ownID: ownID)
        }.value
        try Task.checkCancellation()
        return result
    }

    private static func inspect(_ candidate: URL, profile: ClientProfile?,
                                saved: ClientPin?, ownID: String?) throws -> Self {
        guard ClientPin.allowsLocation(candidate) else { throw ClientError.location }
        let url = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard ClientPin.allowsLocation(url),
              let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isDirectoryKey]),
              values.volumeIsLocal == true, values.isDirectory == true else { throw ClientError.location }

        var staticCode: SecStaticCode?
        var attributes: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &attributes) == errSecSuccess,
              let info = attributes as? [String: Any],
              let bundleID = info[kSecCodeInfoIdentifier as String] as? String,
              let plist = info[kSecCodeInfoPList as String] as? [String: Any],
              plist["CFBundleIdentifier"] as? String == bundleID,
              plist["CFBundlePackageType"] as? String == "APPL",
              let hash = info[kSecCodeInfoUnique as String] as? Data,
              let executable = info[kSecCodeInfoMainExecutable as String] as? URL,
              executable.resolvingSymlinksInPath().path.hasPrefix(url.path + "/Contents/MacOS/"),
              FileManager.default.isExecutableFile(atPath: executable.path) else { throw ClientError.signature }

        let identity = ClientIdentity(bundleID, team: info[kSecCodeInfoTeamIdentifier as String] as? String)
        let pin = ClientPin(url: url, identity: identity)
        guard bundleID != ownID, identity.matches(profile) else { throw ClientError.identity }
        guard saved == nil || saved == pin else { throw ClientError.changed }

        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard let rule = identity.signingRequirement,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
        else { throw ClientError.signature }
        return ClientApproval(pin: pin, codeHash: hash)
    }
}
