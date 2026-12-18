import Foundation

extension ManagedPolicy {
    /// Encode only explicitly selected policy facts. Never include a raw preference,
    /// realm, application identifier, ticket, or local user choice in CLI output.
    public func summaryJSON() throws -> String {
        struct Effective: Encodable {
            let readOnly: Bool
            let realmRestricted: Bool
            let automaticSwitching: Bool?
            let checkIntervalSeconds: Int?
            let networkChecksAllowed: Bool
            let exportAllowed: Bool
            let ticketRenewalAllowed: Bool
            let updateManagement: String
            let updateChannel: String?
            let applicationsRestricted: Bool
            let redactedExportRequired: Bool
            let notificationsEnabled: Bool?
            let expiryWarningMinutes: Int?
            let quietHoursConfigured: Bool
            let platformFailureThreshold: Int
        }
        struct Summary: Encodable {
            let schemaVersion = 1
            let valid: Bool
            let settings: [String: String]
            let effective: Effective
        }
        var settings: [String: String] = [:]
        for key in Key.allCases {
            settings[key.rawValue] = invalid.contains(key) ? "invalid" : (keys.contains(key) ? "forced" : "unmanaged")
        }
        let updater = UpdatePolicy(self)
        let effective = Effective(
            readOnly: readOnly, realmRestricted: preferredRealm != nil,
            automaticSwitching: readOnly ? false : automatic, checkIntervalSeconds: interval,
            networkChecksAllowed: allowsNetwork, exportAllowed: allowsExport,
            ticketRenewalAllowed: allowsTicketRenewal,
            updateManagement: updater.valid ? updater.management.rawValue : "disabled",
            updateChannel: updater.allowsSparkle ? updater.channel?.rawValue : nil,
            applicationsRestricted: allowedApplications != nil,
            redactedExportRequired: requiresRedactedExport, notificationsEnabled: notificationsEnabled,
            expiryWarningMinutes: expiryWarningMinutes, quietHoursConfigured: !quietHours.isEmpty,
            platformFailureThreshold: platformFailureThreshold
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let report = Summary(valid: invalid.isEmpty, settings: settings, effective: effective)
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }
}
