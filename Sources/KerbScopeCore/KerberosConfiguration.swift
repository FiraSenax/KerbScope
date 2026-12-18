import Foundation

/// Login Configuration describes the import definitions. Discard all field names
/// and values except the classification of each ticketKeyPath during decoding.
struct KerberosMappings: Decodable, Sendable {
    fileprivate enum Entry: Decodable, Sendable {
        case cloud, onPrem, other, invalid

        private enum CodingKeys: CodingKey { case ticketKeyPath }

        init(from decoder: Decoder) throws {
            guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
                  let path = try? fields.decode(String.self, forKey: .ticketKeyPath),
                  !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self = .invalid
                return
            }
            switch path {
            case "tgt_cloud": self = .cloud
            case "tgt_ad": self = .onPrem
            default: self = .other
            }
        }
    }

    // A malformed list must neither invalidate the enclosing SSO report nor
    // appear to be a successfully decoded list containing zero mappings.
    fileprivate let entries: [Entry]?

    init(from decoder: Decoder) throws {
        entries = try? [Entry](from: decoder)
    }
}

/// Reported mappings and user import flags are independent observations. Neither
/// establishes the effective management policy, cache validity or client sign-in.
public struct KerberosConfiguration: Encodable, Sendable {
    public struct Source: Encodable, Sendable {
        public let mapping, exchangeRequired, connectionFailed, importSuccessful: String

        fileprivate init(mapping: String, status: PlatformTicketImport? = nil, unavailable: String) {
            func flag(_ value: Bool?) -> String {
                value.map { $0 ? "Yes" : "No" } ?? unavailable
            }
            self.mapping = mapping
            // A successful import can be reported alongside a failed connection.
            exchangeRequired = flag(status?.exchangeRequired)
            connectionFailed = flag(status?.failedToConnect)
            importSuccessful = flag(status?.importSuccessful)
        }
    }

    public let cloud, onPrem: Source
    public let summary: String
    public let unclassifiedMappings: Int?

    init(mappings: KerberosMappings?, imports: [PlatformTicketImport]?, trusted: Bool) {
        let entries = mappings?.entries
        guard trusted else {
            summary = "Entra extension unconfirmed"
            unclassifiedMappings = entries?.count
            cloud = Source(mapping: "Unverified", unavailable: "Unverified")
            onPrem = cloud
            return
        }

        let cloudCount = entries?.filter { $0 == .cloud }.count ?? 0
        let adCount = entries?.filter { $0 == .onPrem }.count ?? 0
        let unknown = entries.map { $0.count - cloudCount - adCount }
        unclassifiedMappings = unknown
        let missing = mappings == nil ? "Not reported" : "Invalid list"
        if let entries {
            if entries.contains(.invalid) { summary = "Invalid mapping entries" }
            else if cloudCount > 1 || adCount > 1 { summary = "Duplicate mappings" }
            else if unknown != 0 { summary = "Unclassified mappings" }
            else if entries.isEmpty { summary = "Empty mapping list" }
            else if cloudCount == 0 { summary = "On-premises AD only" }
            else if adCount == 0 { summary = "Cloud only" }
            else { summary = "Cloud and on-premises AD" }
        } else {
            summary = missing
        }

        func source(_ path: String, count: Int) -> Source {
            let mapping: String
            switch count {
            case 0: mapping = entries == nil ? missing : (unknown == 0 ? "Not listed" : "Unclassified")
            case 1: mapping = "Listed"
            default: mapping = "Duplicate"
            }
            guard let imports else { return Source(mapping: mapping, unavailable: "Not reported") }
            let rows = imports.filter { $0.ticketKeyPath == path }
            guard let row = rows.first else {
                let other = imports.contains { $0.ticketKeyPath != "tgt_cloud" && $0.ticketKeyPath != "tgt_ad" }
                return Source(mapping: mapping, unavailable: other ? "Unclassified" : "No entry")
            }
            guard rows.count == 1 else { return Source(mapping: mapping, unavailable: "Duplicate") }
            return Source(mapping: mapping, status: row, unavailable: "Not reported")
        }
        cloud = source("tgt_cloud", count: cloudCount)
        onPrem = source("tgt_ad", count: adCount)
    }
}
