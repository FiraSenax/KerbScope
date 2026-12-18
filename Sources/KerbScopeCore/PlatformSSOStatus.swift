import CryptoKit
import Foundation
import Security

/// A display-only snapshot. Never retain the diagnostic input in UI state, logs or reports.
public struct PlatformSSOStatus: Sendable {
    public enum Health: Sendable { case current, attention, unconfigured, unknown, unavailable }
    public struct Field: Sendable {
        public let label: String
        public let value: String
        init(_ label: String, _ value: String) { self.label = label; self.value = value }
    }

    public let health: Health
    public let summary: String
    public let configuration: [Field]
    public let session: [Field]
    public let keys: [Field]
    /// Based on the configured extension. Never infer the provider from installed apps or a realm.
    public private(set) var providerName: String?
    public private(set) var ticketMapping: PlatformTicketMapping?
    public private(set) var kerberosConfiguration: KerberosConfiguration?
    public private(set) var requiresUserSignIn = false
    /// Registration evidence only. macOS decides whether to offer a token refresh.
    public private(set) var registrationConfirmed = false
    var registration: Bool?
    var providerComparison: Int?
    // Adjacent history can describe legacy reports. Comparing across a reset also
    // requires an extension identifier on both sides of the marker.
    var extensionReported = false
    var resetScope: Int? { extensionReported ? providerComparison : nil }
    var accountReported = false
    var received: Date?
    var lastLogin: Date?
    var lifetime: Lifetime = .unknown

    enum Lifetime: String, Sendable {
        case current = "Within lifetime", expired = "Expired", unknown = "Expiry unknown"
    }

    public static func read(checkTickets: Bool = false) -> Self {
        guard let output = try? KerberosCommand.platformState.run() else {
            return Self(health: .unavailable, summary: "macOS could not provide a complete status report.",
                        configuration: [], session: [], keys: [])
        }
        // The background expiry monitor never requests a cache list.
        let tickets = checkTickets ? try? Kerberos.list() : nil
        return parse(output, now: Date(), tickets: tickets)
    }

    static func parse(_ output: String, now: Date, tickets: [Credential]? = nil) -> Self {
        guard let report = Report(output) else {
            return Self(health: .unknown, summary: "The macOS report is incomplete or uses an unfamiliar format.",
                        configuration: [], session: [], keys: [])
        }
        let device = report.device, user = report.user, login = report.login
        let config = [Field("Device", device == nil ? "Missing" : "Present"),
                      Field("Login", login == nil ? "Missing" : "Present"),
                      Field("User", user == nil ? "Missing" : "Present")]
        if device == nil && login == nil && user == nil && report.tokens.isEmpty {
            return Self(health: .unconfigured, summary: "macOS reports no Platform SSO configuration for this account.",
                        configuration: config, session: [], keys: [])
        }
        let registered = device?.registrationCompleted
        let state = user?.state == "POUserStateNormal (0)"
        let provider = ExtensionEvidence([device, login, user].compactMap { $0 }, account: user?.uniqueIdentifier?.value)
        var fields = [Field("SSO extension", provider.description)] + config
        fields.append(Field("Device registration", registered.map { $0 ? "Completed" : "Incomplete" } ?? "Unknown"))
        fields.append(Field("User state", state ? "Normal" : "Unconfirmed"))
        var methods = Set<String>()
        for (role, data) in [("Device", device), ("User", user)] {
            if let value = data?.loginType {
                let method = Configuration.methods[value] ?? "Unknown"
                methods.insert(method)
                fields.append(Field(role + " sign-in", method))
            }
        }
        if methods.contains("Smart card") {
            fields.append(Field("Smart card", "Configured · presence unverified"))
        }

        let dates = SessionDates(report.tokens)
        let lifetime: Lifetime = dates?.expiration.map { expiry in
            if let received = dates?.received, received > now || received >= expiry { return .unknown }
            if let flag = dates?.expired, flag != (expiry <= now) { return .unknown }
            return expiry <= now ? .expired : .current
        } ?? .unknown
        let lastLogin = parseDate(user?.lastLoginDate).flatMap { $0 <= now ? $0 : nil }
        var session = [Field("SSO tokens", lifetime.rawValue)]
        for (label, date) in [("Received", dates?.received), ("Expires", dates?.expiration),
                              ("Last login", lastLogin)] {
            if let date { session.append(Field(label, display(date))) }
        }
        let imports = user?.kerberosStatus ?? []
        let mapping = provider.isEntra || !imports.isEmpty
            ? PlatformTicketMapping(imports: imports, tickets: tickets, at: now, trusted: provider.isEntra)
            : nil
        let configuration = mapping != nil || login?.kerberosTicketMappings != nil
            ? KerberosConfiguration(mappings: login?.kerberosTicketMappings, imports: user?.kerberosStatus,
                                    trusted: provider.isEntra)
            : nil
        let imported = imports.filter { $0.importSuccessful == true }.count
        let failures = imports.filter { $0.failedToConnect == true }.count
        if !imports.isEmpty {
            session.append(Field("Kerberos imports reported", "\(imported) of \(imports.count) successful"))
            session.append(Field("Connection failures", "\(failures) reported"))
            session.append(Field("Exchanges required", "\(imports.filter { $0.exchangeRequired == true }.count) reported"))
        } else {
            session.append(Field("Kerberos imports", "No results reported"))
        }
        let consistent = registered == true && state && methods.count <= 1 && !methods.contains("Unknown")
            && !provider.conflicting
        let registrationConfirmed = consistent && login != nil && user?.registrationCompleted != false
            && login?.registrationCompleted != false
        let exchangeFailed = failures > 0 || imports.contains { $0.exchangeRequired == true && $0.importSuccessful == false }
        var needsSignIn = false
        let result: (Health, String)
        if registered == false || user?.registrationCompleted == false || login?.registrationCompleted == false
            || device == nil || user == nil || login == nil {
            result = (.attention, "Registration or configuration is incomplete. Check your device and user registration.")
        } else if let expiry = dates?.expiration, expiry <= now {
            // A date or expired flag alone cannot trigger an alert.
            needsSignIn = consistent && methods.count == 1 && !exchangeFailed && lifetime == .expired
                && dates?.expired == true && dates?.received != nil
            result = lifetime == .unknown
                ? (.attention, "The session times disagree. Refresh the status and check the Mac’s clock.")
                : (.attention, "The reported SSO token lifetime has ended. Check your sign-in with macOS.")
        } else if exchangeFailed {
            result = (.attention, "Review the Kerberos exchange and check the available tickets in the menu.")
        } else if consistent, lifetime == .current, dates?.received != nil {
            result = (.current, "Device registration is complete and the reported SSO session is current. Check each app separately.")
        } else {
            result = (.unknown, "macOS did not confirm a consistent registration and current SSO session.")
        }
        return Self(health: result.0, summary: result.1, configuration: fields, session: session,
                    keys: report.keyDetails(now: now), providerName: provider.name, ticketMapping: mapping,
                    kerberosConfiguration: configuration,
                    requiresUserSignIn: needsSignIn,
                    registrationConfirmed: registrationConfirmed, registration: registered,
                    providerComparison: provider.comparison, extensionReported: provider.hasIdentifier,
                    accountReported: user?.uniqueIdentifier?.value != nil,
                    received: registrationConfirmed && lifetime != .unknown ? dates?.received : nil,
                    lastLogin: registrationConfirmed ? lastLogin : nil, lifetime: lifetime)
    }
}

/// Opening System Settings can synchronously change window focus. Wait for
/// both a successful open and a full leave/return before consuming the check.
public struct PlatformSSOReturnCheck: Sendable {
    private enum Phase { case idle, opening, openingAway, openingReturned, waiting, away }
    private var phase: Phase = .idle
    public var pending: Bool { phase != .idle }
    public init() {}

    public enum Event: Sendable {
        case begin, opened(Bool), resignedKey, becameKey, cancel
    }

    /// Returns true exactly once when the inspector should re-read local status.
    public mutating func handle(_ event: Event) -> Bool {
        switch (phase, event) {
        case (_, .begin): phase = .opening
        case (_, .cancel), (_, .opened(false)): phase = .idle
        case (.opening, .opened(true)): phase = .waiting
        case (.opening, .resignedKey), (.openingReturned, .resignedKey): phase = .openingAway
        case (.openingAway, .becameKey): phase = .openingReturned
        case (.openingAway, .opened(true)), (.waiting, .resignedKey): phase = .away
        case (.openingReturned, .opened(true)), (.away, .becameKey):
            phase = .idle
            return true
        default: break
        }
        return false
    }
}

/// A separate short history for the inspector. No full snapshots, provider identifiers, token
/// timestamps, public key data or certificate metadata survive a subsequent refresh.
public struct PlatformSSOHistory: Sendable {
    public enum ReceiptComparison: String, Sendable {
        case later = "Later token receipt time"
        case earlier = "Earlier token receipt time"
        case same = "Unchanged token receipt time"
        case unavailable = "Token receipt times unavailable for comparison"
    }

    public struct Entry: Identifiable, Sendable {
        public let id: Int
        public let date: Date
        public let registration: String
        public let session: String
        public let receipt: ReceiptComparison?
        public var receiptChanged: Bool { receipt == .later || receipt == .earlier }
    }

    public static let capacity = 12
    public private(set) var entries: [Entry] = []
    public init() {}

    public mutating func record(_ status: PlatformSSOStatus, after previous: PlatformSSOStatus?, at date: Date) {
        let id = (entries.last?.id ?? 0) + 1
        let receipt = previous.map { prior -> ReceiptComparison in
            guard let provider = prior.providerComparison, provider == status.providerComparison,
                  let before = prior.received, let after = status.received else { return .unavailable }
            if after == before { return .same }
            return after > before ? .later : .earlier
        }
        let registration = status.registration.map { $0 ? "Registered" : "Incomplete" } ?? "Unknown"
        let session = status.health == .unavailable ? "Unavailable" : status.lifetime.rawValue
        entries.append(Entry(id: id, date: date, registration: registration, session: session, receipt: receipt))
        if entries.count > Self.capacity { entries.removeFirst() }
    }
}

private func display(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .standard)
}

private func parseDate(_ text: String?) -> Date? {
    // ISO8601DateFormatter normalizes some impossible dates and offsets. Keep these out of alerts.
    guard let text, text.utf8.count <= 40,
          text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,9})?(Z|[+-]((0[0-9]|1[0-3]):[0-5][0-9]|14:00))\z"#,
                     options: .regularExpression) != nil else { return nil }
    let parts = text.prefix(10).split(separator: "-")
    let day = DateComponents(year: Int(parts[0]), month: Int(parts[1]), day: Int(parts[2]))
    guard day.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
    let formatter = ISO8601DateFormatter()
    if text.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
    return formatter.date(from: text)
}

// Decode selected fields only. Identity data, key references and tokens are never display strings.
private struct Configuration: Decodable {
    // Record the presence of a non-null field only, without decoding its payload.
    struct Reference: Decodable { init(from decoder: Decoder) {} }
    let _deviceSigningKeyData, _deviceEncryptionKeyData, _sepKeyData: Reference?
    let registrationCompleted, sharedDeviceKeys: Bool?
    let extensionIdentifier, teamIdentifier: String?
    let deviceSigningCertificate: SigningCertificate?
    let loginType, state, lastLoginDate: String?
    let signingAlgorithm, encryptionAlgorithm, loginRequestEncryptionAlgorithm: String?
    let pendingSigningAlgorithm, pendingEncryptionAlgorithm: String?
    let lastSigningKeyChange, lastEncryptionKeyChange: String?
    let signingPublicKey, encryptionPublicKey: String?
    let kerberosStatus: [PlatformTicketImport]?
    let kerberosTicketMappings: KerberosMappings?
    struct ComparisonID: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            guard let text = try? decoder.singleValueContainer().decode(String.self),
                  !text.isEmpty, text.utf8.count <= 512,
                  text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
                value = nil
                return
            }
            value = text.hashValue
        }
    }
    let uniqueIdentifier: ComparisonID?

    static let methods = [
        "POLoginTypeUserSecureEnclaveKey (2)": "Secure Enclave key",
        "POLoginTypePassword (1)": "Password",
        "POLoginTypeSmartCard (3)": "Smart card",
        "POLoginTypeUserSmartCard (3)": "Smart card"
    ]
    static let algorithms: Set<String> = ["ES256", "ES384", "ES512", "RS256", "RS384", "RS512",
                                           "ECDHE-A256GCM", "ECDHE-A192GCM", "ECDHE-A128GCM",
                                           "HPKE", "EdDSA", "ECDH-ES", "none"]
}

/// The extension ID indicates configuration, not the running app or a successful sign-in.
private struct ExtensionEvidence {
    // Extension and team identifiers from the vendors' macOS Platform SSO deployment guides.
    private static let providers = [
        "com.microsoft.CompanyPortalMac.ssoextension": ("Microsoft Entra", "UBF8T346G9"),
        "com.okta.mobile.auth-service-extension": ("Okta Verify", "B7F62B65BN"),
        "com.ws1.hub.mac.SSOExtension": ("Omnissa Workspace ONE", "S2ZMFGQM93")
    ]
    let name: String?
    let conflicting: Bool
    let isEntra: Bool
    let hasIdentifier: Bool
    let description: String
    let comparison: Int?

    init(_ configurations: [Configuration], account: Int?) {
        let extensions = Set(configurations.compactMap(\.extensionIdentifier))
        hasIdentifier = extensions.count == 1
            && extensions.first?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let teams = Set(configurations.compactMap(\.teamIdentifier))
        let provider = extensions.first.flatMap { Self.providers[$0] }
        conflicting = extensions.count > 1 || teams.count > 1
            || (provider != nil && !teams.isEmpty && teams.first != provider?.1)
        // Compare adjacent snapshots even for unrecognized providers. Keep only a
        // process-local hash in the snapshot, never the identifiers or a history key.
        var hasher = Hasher()
        hasher.combine(extensions.first)
        hasher.combine(teams.first)
        // Keep comparisons within the same reported account without retaining its identifier.
        hasher.combine(account)
        comparison = conflicting ? nil : hasher.finalize()
        name = conflicting ? nil : provider?.0
        isEntra = !conflicting && extensions.first == "com.microsoft.CompanyPortalMac.ssoextension"
        if conflicting { description = "Conflicting identifiers" }
        else if let name { description = name }
        else { description = extensions.isEmpty ? "Identifier not reported" : "Unrecognized identifier" }
    }
}

/// Read only the validity end of an explicit public X.509 certificate. Avoid trust evaluation,
/// keychain access, and retaining certificate bytes, names or serial numbers in the snapshot.
private struct SigningCertificate: Decodable {
    let expiration: Date?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let text = try? container.decode(String.self), text.utf8.count <= 32_768,
              let data = Data(base64Encoded: text),
              let certificate = SecCertificateCreateWithData(nil, data as CFData),
              SecCertificateCopyData(certificate) as Data == data else {
            expiration = nil
            return
        }
        if #available(macOS 15, *) {
            expiration = SecCertificateCopyNotValidAfterDate(certificate) as Date?
        } else {
            // Security.framework returns the validity OID as a CFAbsoluteTime on older Macs.
            let oid = kSecOIDX509V1ValidityNotAfter
            let fields = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [String: [String: Any]]
            let seconds = fields?[oid as String]?[kSecPropertyKeyValue as String] as? TimeInterval
            expiration = seconds.flatMap { $0.isFinite ? Date(timeIntervalSinceReferenceDate: $0) : nil }
        }
    }
}

private struct SessionDates {
    var received: Date?
    var expiration: Date?
    var expired: Bool?

    init?(_ lines: [String]) {
        let parts = lines.joined(separator: " ").split(separator: " ").map(String.init)
        var index = 0
        if parts.first == "Received:" {
            guard parts.count >= 2, let date = parseDate(parts[1]) else { return nil }
            received = date
            index = 2
        }
        guard parts.count > index else { return }
        guard parts.count >= index + 2, parts[index] == "Expiration:",
              let date = parseDate(parts[index + 1]) else { return nil }
        expiration = date
        switch parts.dropFirst(index + 2).joined(separator: " ") {
        case "(Expired)": expired = true
        case "(Not Expired)": expired = false
        case "": break
        default: return nil
        }
    }
}

/// app-sso describes a diagnostic format, not a versioned API. Require recognizable
/// sections in order. Never guess based on a substring in a profile or identity.
private struct Report {
    let device, login, user: Configuration?
    let tokens: [String]

    init?(_ output: String) {
        let headers = ["Device Configuration:", "Login Configuration:", "User Configuration:", "SSO Tokens:"]
        var sections = [[String]]()
        var sawTime = false
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            if let index = headers.firstIndex(where: { text.hasPrefix($0) }) {
                guard index == sections.count else { return nil }
                let rest = text.dropFirst(headers[index].count).trimmingCharacters(in: .whitespaces)
                sections.append(rest.isEmpty ? [] : [rest])
            } else if sections.isEmpty {
                guard !sawTime, text.hasPrefix("Time:") else { return nil }
                sawTime = true
            } else {
                sections[sections.count - 1].append(text)
            }
        }
        guard sections.count >= 3 else { return nil }
        func config(_ index: Int) throws -> Configuration? {
            let text = sections[index].joined(separator: "\n")
            if text == "(null)" || text == "null" { return nil }
            return try JSONDecoder().decode(Configuration.self, from: Data(text.utf8))
        }
        do {
            device = try config(0)
            login = try config(1)
            user = try config(2)
        } catch { return nil }
        tokens = sections.count == 4 ? sections[3] : []
    }

    func keyDetails(now: Date) -> [PlatformSSOStatus.Field] {
        typealias Field = PlatformSSOStatus.Field
        var rows: [Field] = []
        if let certificate = device?.deviceSigningCertificate {
            let expiry = certificate.expiration.map { ($0 <= now ? "Expired · " : "Expires · ") + display($0) }
            rows.append(Field("Device signing certificate", expiry ?? "Expiry unavailable"))
        }
        if let shared = device?.sharedDeviceKeys {
            rows.append(Field("Shared device keys", shared ? "Enabled" : "Disabled"))
        }
        for (role, reference) in [("Device signing", device?._deviceSigningKeyData),
                                  ("Device encryption", device?._deviceEncryptionKeyData),
                                  ("User Secure Enclave", user?._sepKeyData)] where reference != nil {
            rows.append(Field(role + " key field", "Present · unverified"))
        }
        var seenPublicKey = false
        for (role, config) in [("Device", device), ("Login", login), ("User", user)] {
            guard let config else { continue }
            for (field, value) in [("signing", config.signingAlgorithm), ("encryption", config.encryptionAlgorithm),
                                   ("request encryption", config.loginRequestEncryptionAlgorithm),
                                   ("pending signing", config.pendingSigningAlgorithm),
                                   ("pending encryption", config.pendingEncryptionAlgorithm)] {
                guard let value else { continue }
                rows.append(Field(role + " " + field, Configuration.algorithms.contains(value) ? value : "Unknown"))
            }
            for (field, value) in [("signing key changed", config.lastSigningKeyChange),
                                   ("encryption key changed", config.lastEncryptionKeyChange)] {
                if let date = parseDate(value) { rows.append(Field(role + " " + field, display(date))) }
            }
            for (purpose, input) in [("signing", config.signingPublicKey), ("encryption", config.encryptionPublicKey)] {
                guard let input, let key = PublicKey(input) else { continue }
                seenPublicKey = true
                let name = role + " " + purpose
                rows.append(Field(name + " public key", key.curve))
                rows.append(Field(name + " SHA-256 (SPKI)", key.fingerprint))
                rows.append(Field(name + " SPKI (Base64)", key.der.base64EncodedString()))
            }
        }
        if !seenPublicKey { rows.append(Field("Public key / SHA-256", "No supported public key reported")) }
        return rows
    }
}

// Only canonical public SubjectPublicKeyInfo is eligible. Opaque *KeyData, private
// key encodings, certificates, IDs and key handles are never treated as public keys.
private struct PublicKey {
    let curve: String
    let der: Data
    var fingerprint: String { SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":") }

    init?(_ text: String) {
        guard text.utf8.count <= 256, let bytes = Data(base64Encoded: text) else { return nil }
        if let key = try? P256.Signing.PublicKey(derRepresentation: bytes), key.derRepresentation == bytes {
            curve = "NIST P-256"
        } else if let key = try? P384.Signing.PublicKey(derRepresentation: bytes), key.derRepresentation == bytes {
            curve = "NIST P-384"
        } else if let key = try? P521.Signing.PublicKey(derRepresentation: bytes), key.derRepresentation == bytes {
            curve = "NIST P-521"
        } else { return nil }
        der = bytes
    }
}
