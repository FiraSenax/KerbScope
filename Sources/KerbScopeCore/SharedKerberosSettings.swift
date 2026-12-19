import Foundation

/// User-initiated diagnostics for Apple's Kerberos SSO extension. Only fixed labels,
/// explicit booleans and counts survive the read. This is separate from Platform SSO.
public struct SharedKerberosSettings: Encodable, Sendable {
    fileprivate struct Flags: Encodable, Sendable {
        let usePlatformSSOTGT, performKerberosOnly, syncLocalPassword: Bool?
        let preferredKDCCount: Int?
    }

    public struct Realm: Encodable, Sendable {
        public let label: String
        fileprivate let reported: Flags?

        public var fields: [PlatformSSOStatus.Field] {
            guard let reported else { return [.init("Shared settings", "Unavailable")] }
            func state(_ value: Bool?) -> String { value.map { $0 ? "Yes" : "No" } ?? "Not reported" }
            return [
                .init("Use Platform SSO TGT", state(reported.usePlatformSSOTGT)),
                .init("Kerberos only", state(reported.performKerberosOnly)),
                .init("Sync local password", state(reported.syncLocalPassword)),
                .init("Preferred KDC count", reported.preferredKDCCount.map(String.init) ?? "Not reported")
            ]
        }
    }

    public let summary: String
    public let realms: [Realm]

    private static let unavailable = Self(summary: "Shared Kerberos settings are unavailable.", realms: [])
    private static let limit = 4

    // Ignore case only for display and priority. Keep the configured spelling
    // for the local query and require an exact match if the response names a realm.
    private static func isCloudRealm(_ name: String) -> Bool {
        name.caseInsensitiveCompare("KERBEROS.MICROSOFTONLINE.COM") == .orderedSame
    }

    public static func read() async -> Self {
        guard !Task.isCancelled else { return unavailable }
        let task = Task.detached(priority: .userInitiated) { collect { try $0.run() } }
        return await withTaskCancellationHandler {
            let result = await task.value
            return Task.isCancelled ? unavailable : result
        } onCancel: {
            task.cancel()
        }
    }

    /// One list and at most four targeted reads, each bounded by the command runner.
    static func collect(using command: (KerberosCommand) throws -> String) -> Self {
        guard !Task.isCancelled, let text = try? command(.configuredRealms),
              let names = try? JSONDecoder().decode([String].self, from: Data(text.utf8)) else {
            return unavailable
        }
        guard !names.isEmpty else { return Self(summary: "No Kerberos SSO realms were reported.", realms: []) }
        var seen = Set<String>()
        var targets = names.filter { EnvironmentChecks.validRealm($0) && seen.insert($0).inserted }
        guard !targets.isEmpty else { return unavailable }
        if let index = targets.firstIndex(where: isCloudRealm) {
            targets.insert(targets.remove(at: index), at: 0)
        }
        var rows: [Realm] = []
        var other = 0
        var missing = false
        for name in targets.prefix(limit) {
            guard !Task.isCancelled else { return unavailable }
            let result = try? command(.sharedSettings(name))
            guard !Task.isCancelled else { return unavailable }
            let fields = result.flatMap { fieldsForRealm(name, output: $0) }
            if fields == nil { missing = true }
            let cloud = isCloudRealm(name)
            if !cloud { other += 1 }
            rows.append(Realm(label: cloud ? "Entra cloud" : "Other realm \(other)", reported: fields))
        }
        var summary = "Reported by the Kerberos SSO extension. Effective management policy is unverified."
        if names.contains(where: { !EnvironmentChecks.validRealm($0) }) || targets.count > limit {
            summary += " Some realms were skipped."
        }
        if missing { summary += " Some settings could not be read." }
        return Self(summary: summary, realms: rows)
    }

    /// app-sso describes a diagnostic format, not a stable configuration API.
    /// Ignore unrelated fields. Never infer defaults or copy KDC addresses into UI state.
    private static func fieldsForRealm(_ name: String, output: String) -> Flags? {
        guard let data = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] else {
            return nil
        }
        for key in ["Realm", "realm"] where data[key] != nil {
            guard data[key] as? String == name else { return nil }
        }
        func flag(_ key: String) -> Bool? {
            guard let value = data[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                return nil
            }
            return value.boolValue
        }
        let kdcs = (data["preferredKDCs"] as? [String]).flatMap { entries -> Int? in
            guard entries.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            return entries.count
        }
        return Flags(usePlatformSSOTGT: flag("usePlatformSSOTGT"), performKerberosOnly: flag("performKerberosOnly"),
                     syncLocalPassword: flag("syncLocalPassword"), preferredKDCCount: kdcs)
    }
}
