import Foundation

/// A display name is never a trust decision. The pins are the stable macOS
/// editions' signed identifiers and publisher teams. Safari uses anchor apple.
public enum ClientProfile: String, CaseIterable, Sendable {
    case safari = "Safari"
    case chrome = "Google Chrome"
    case edge = "Microsoft Edge"
    case firefox = "Firefox"
    case windows = "Windows App"
    case sapGUI = "SAP GUI"

    public var identity: ClientIdentity {
        switch self {
        case .safari: return ClientIdentity("com.apple.Safari", team: nil)
        case .chrome: return ClientIdentity("com.google.Chrome", team: "EQHXZ8M8AV")
        case .edge: return ClientIdentity("com.microsoft.edgemac", team: "UBF8T346G9")
        case .firefox: return ClientIdentity("org.mozilla.firefox", team: "43AQ936H96")
        case .windows: return ClientIdentity("com.microsoft.rdc.macos", team: "UBF8T346G9")
        case .sapGUI: return ClientIdentity("com.sap.platin", team: "Q3U792Z354")
        }
    }

    public static func matching(_ bundleID: String) -> Self? {
        allCases.first { $0.identity.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

public struct ClientIdentity: Codable, Equatable, Sendable {
    public let bundleID: String
    public let team: String?

    public init(_ bundleID: String, team: String?) {
        self.bundleID = bundleID
        self.team = team
    }

    /// The caller checks this requirement against the actual signed app.
    /// Only interpolate strictly validated identifiers into requirement syntax.
    public var signingRequirement: String? {
        guard bundleID.wholeMatch(of: #/[A-Za-z0-9.-]{1,255}/#) != nil else { return nil }
        let identifier = "identifier \"\(bundleID)\" and "
        guard let team else { return identifier + "anchor apple" }
        guard team.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil else { return nil }
        // App Store distribution uses Apple's certificate. Match the signed
        // TeamIdentifier separately for both store and Developer ID apps.
        return identifier + """
        anchor apple generic and (
            (certificate leaf[subject.OU] = "\(team)" and
             certificate 1[field.1.2.840.113635.100.6.2.6] exists and
             certificate leaf[field.1.2.840.113635.100.6.1.13] exists)
            or certificate leaf[field.1.2.840.113635.100.6.1.9] exists)
        """
    }

    public func matches(_ expected: ClientProfile?) -> Bool {
        // Adding a custom app must never bypass a built-in publisher pin.
        if let expected, self != expected.identity { return false }
        if let known = ClientProfile.matching(bundleID) { return self == known.identity }
        return true
    }
}

public struct ClientPin: Codable, Equatable, Sendable {
    public let url: URL
    public let identity: ClientIdentity

    public init(url: URL, identity: ClientIdentity) {
        self.url = url
        self.identity = identity
    }

    public var name: String {
        if let profile = ClientProfile.matching(identity.bundleID) { return profile.rawValue }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Apply to the original and the resolved path. The file-system and
    /// signature checks are also mandatory, even for remembered URLs.
    public static func allowsLocation(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty,
              url.pathExtension.lowercased() == "app", url.query == nil, url.fragment == nil else { return false }
        let path = url.standardizedFileURL.path
        let directories = ["/Applications/", "/System/Applications/",
                           "/System/Cryptexes/App/System/Applications/",
                           "/System/Volumes/Preboot/Cryptexes/App/System/Applications/"]
        guard directories.contains(where: path.hasPrefix),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        return !url.deletingLastPathComponent().pathComponents.contains { $0.lowercased().hasSuffix(".app") }
    }
}

/// Process names are only hints for diagnostics and cached-session warnings.
/// No display or executable name is used to authorize opening an application.
public struct ClientActivity {
    private var running = Set<String>()
    public private(set) var loginClient = false
    public static let loginClientName = "SAP Secure Login Client"
    static let loginClientID = "com.sap.secureloginclient"

    public init() {}

    public mutating func observe(bundleID: String?, names: [String]) {
        if let bundleID { running.insert(bundleID.lowercased()) }
        let hints = names.filter { $0.first == "S" || $0.first == "s" }
        if bundleID?.lowercased() == Self.loginClientID || hints.contains(where: {
            $0.range(of: #"^(?:sap\s*)?secure\s*login\s*client(?:\s+\d.*)?$"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
        }) { loginClient = true }
        if hints.contains(where: {
            $0.range(of: #"^sap\s*gui(?:\s+for\s+java)?(?:\s*\d+(?:\.\d+)*(?:\s*(?:rev|patch|pl)\s*\d+)?)?$"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
        }) { running.insert(ClientProfile.sapGUI.identity.bundleID.lowercased()) }
    }

    public func includes(_ identity: ClientIdentity) -> Bool {
        includes(bundleID: identity.bundleID)
    }

    func includes(bundleID: String) -> Bool {
        running.contains(bundleID.lowercased())
    }

    public func warnings(for pin: ClientPin) -> [String] {
        var names = includes(pin.identity) ? [pin.name] : []
        if pin.identity == ClientProfile.sapGUI.identity, loginClient { names.append(Self.loginClientName) }
        return names
    }
}
