import KerbScopeCore
import SwiftUI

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
