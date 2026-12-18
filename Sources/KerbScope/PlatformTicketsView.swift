import KerbScopeCore
import SwiftUI

struct KerberosConfigurationView: View {
    let configuration: KerberosConfiguration

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(configuration.summary).fontWeight(.medium)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text("Platform SSO")
                        Text("Entra cloud")
                        Text("On-premises AD")
                    }
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    Divider()
                    row("Login mapping", \.mapping)
                    row("Exchange required", \.exchangeRequired)
                    row("Import successful", \.importSuccessful)
                    row("Connection failed", \.connectionFailed)
                }
                if let count = configuration.unclassifiedMappings, count > 0 {
                    Text("Unclassified mappings · \(count)")
                }
                Text("Login mappings describe the provider configuration. Exchange and import results come from the user status. Check local tickets separately.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } label: {
            Label("Kerberos configuration", systemImage: "slider.horizontal.3").font(.headline)
        }
    }

    private func row(_ title: String, _ path: KeyPath<KerberosConfiguration.Source, String>) -> some View {
        GridRow {
            Text(title)
            value(configuration.cloud[keyPath: path], path)
            value(configuration.onPrem[keyPath: path], path)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), Entra cloud \(configuration.cloud[keyPath: path]), on-premises AD \(configuration.onPrem[keyPath: path])")
    }

    @ViewBuilder private func value(_ text: String, _ path: KeyPath<KerberosConfiguration.Source, String>) -> some View {
        if (path == \.connectionFailed && text == "Yes") || (path == \.importSuccessful && text == "No") {
            Label { Text(text).fontWeight(.medium) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } else {
            Text(text)
        }
    }
}

/// A point-in-time match. The diagnostics window can have a more recent, independent ticket poll.
struct PlatformTicketsView: View {
    let mapping: PlatformTicketMapping
    let date: Date

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Ticket source")
                        Text("SSO import")
                        Text("Local cache")
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    row("Entra cloud", mapping.cloud)
                    row("On-premises AD", mapping.onPrem)
                }
                Divider()
                Text("Default at this check · \(mapping.defaultSource.rawValue)").fontWeight(.medium)
                if let reason = mapping.defaultReason {
                    Text(reason.rawValue).font(.callout).foregroundStyle(.secondary)
                }
                if let count = mapping.unmappedCount, count > 0 {
                    Text("Unmapped caches · \(count)")
                }
                if mapping.unclassifiedImports > 0 {
                    Text("Unclassified imports · \(mapping.unclassifiedImports)")
                }
                Text("Matches use the Entra extension, cache ID and realm. A matching ticket cannot confirm an app sign-in.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } label: {
            HStack {
                Label("Kerberos tickets", systemImage: "ticket").font(.headline)
                Spacer()
                Text(date, style: .time).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func row(_ title: String, _ status: PlatformTicketMapping.Status) -> some View {
        GridRow {
            Text(title).fontWeight(.medium)
            Text(status.result.rawValue)
            Label(status.cache.rawValue, systemImage: symbol(status.cache))
        }
        .accessibilityElement(children: .combine)
        if let reason = status.reason, reason != mapping.defaultReason {
            Text(reason.rawValue)
                .font(.callout).foregroundStyle(.secondary)
                .gridCellUnsizedAxes(.horizontal)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func symbol(_ cache: PlatformTicketMapping.CacheState) -> String {
        switch cache {
        case .valid: return "checkmark.circle"
        case .expired, .ambiguous: return "exclamationmark.triangle"
        case .unavailable, .unmatched: return "questionmark.circle"
        }
    }
}
