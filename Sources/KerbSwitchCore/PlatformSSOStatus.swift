import CryptoKit
import Foundation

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

    public static func read() -> Self {
        guard let output = try? KerberosCommand.platformState.run() else {
            return Self(health: .unavailable, summary: "macOS could not provide a complete status report.",
                        configuration: [], session: [], keys: [])
        }
        return parse(output, now: Date())
    }

    static func parse(_ output: String, now: Date) -> Self {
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
        var fields = config
        fields.append(Field("Device registration", registered.map { $0 ? "Completed" : "Incomplete" } ?? "Unknown"))
        fields.append(Field("User state", state ? "Normal" : "Unconfirmed"))
        for (role, data) in [("Device", device), ("User", user)] {
            if let value = data?.loginType {
                fields.append(Field(role + " sign-in", Configuration.methods[value] ?? "Unknown"))
            }
        }

        let dates = SessionDates(report.tokens)
        var session = [Field("SSO tokens", dates?.expiration.map { $0 <= now ? "Expired" : "Within lifetime" }
                             ?? "Expiry unknown")]
        for (label, date) in [("Received", dates?.received), ("Expires", dates?.expiration),
                              ("Last login", parseDate(user?.lastLoginDate))] {
            if let date { session.append(Field(label, display(date))) }
        }
        let imports = user?.kerberosStatus ?? []
        let imported = imports.filter { $0.importSuccessful == true }.count
        let failures = imports.filter { $0.failedToConnect == true }.count
        if !imports.isEmpty {
            session.append(Field("Kerberos imports reported", "\(imported) of \(imports.count) successful"))
            session.append(Field("Connection failures", "\(failures) reported"))
            session.append(Field("Exchanges required", "\(imports.filter { $0.exchangeRequired == true }.count) reported"))
        }
        let result: (Health, String)
        if registered == false || user?.registrationCompleted == false || login?.registrationCompleted == false
            || device == nil || user == nil || login == nil {
            result = (.attention, "Registration or configuration is incomplete. Check your device and user registration.")
        } else if let expiry = dates?.expiration, expiry <= now {
            result = (.attention, "The reported SSO token lifetime has ended. Check your sign-in with macOS.")
        } else if failures > 0 || imports.contains(where: { $0.exchangeRequired == true && $0.importSuccessful == false }) {
            result = (.attention, "Review the Kerberos exchange and check the available tickets in the menu.")
        } else if registered == true && state, let dates, let expiry = dates.expiration,
                  let received = dates.received, received <= now, now < expiry, dates.expired != true,
                  device?.loginType == nil || user?.loginType == nil || device?.loginType == user?.loginType {
            result = (.current, "Device registration is complete and the reported SSO session is current. Check each app separately.")
        } else {
            result = (.unknown, "macOS did not confirm a consistent registration and current SSO session.")
        }
        return Self(health: result.0, summary: result.1, configuration: fields, session: session,
                    keys: report.keyDetails())
    }
}

private func display(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .standard)
}

private func parseDate(_ text: String?) -> Date? {
    guard let text, text.utf8.count <= 40,
          text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$"#,
                     options: .regularExpression) != nil else { return nil }
    let formatter = ISO8601DateFormatter()
    if text.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
    return formatter.date(from: text)
}

// Decode selected fields only. Identity data, key references and tokens are never display strings.
private struct Configuration: Decodable {
    // Record the presence of a non-null field only, without decoding its payload.
    struct Reference: Decodable { init(from decoder: Decoder) {} }
    let _deviceSigningKeyData, _deviceEncryptionKeyData, _sepKeyData: Reference?
    struct Import: Decodable {
        let importSuccessful, exchangeRequired, failedToConnect: Bool?
    }
    let registrationCompleted, sharedDeviceKeys: Bool?
    let loginType, state, lastLoginDate: String?
    let signingAlgorithm, encryptionAlgorithm, loginRequestEncryptionAlgorithm: String?
    let pendingSigningAlgorithm, pendingEncryptionAlgorithm: String?
    let lastSigningKeyChange, lastEncryptionKeyChange: String?
    let signingPublicKey, encryptionPublicKey: String?
    let kerberosStatus: [Import]?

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

    func keyDetails() -> [PlatformSSOStatus.Field] {
        typealias Field = PlatformSSOStatus.Field
        var rows: [Field] = []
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
