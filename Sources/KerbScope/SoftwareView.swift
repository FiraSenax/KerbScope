import KerbScopeCore
import SwiftUI

struct SoftwareView: View {
    let snapshot: SoftwareSnapshot
    let date: Date

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if snapshot.products.isEmpty {
                    Text("No matching software found in this check.").foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                        GridRow {
                            Text("Product").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Category")
                            Text("Installation")
                            Text("Activity")
                        }
                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        Divider()
                        ForEach(snapshot.products, id: \.name) { product in
                            GridRow {
                                Text(product.name).fontWeight(.medium)
                                Text(product.category).foregroundStyle(.secondary)
                                Text(product.installed.map { $0 ? "Detected" : "Not detected" } ?? "Not checked")
                                Label {
                                    Text(product.running ? "Running" : "Not observed")
                                } icon: {
                                    Image(systemName: product.running ? "circle.fill" : "circle")
                                        .foregroundStyle(product.running ? Color.teal : Color.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Text(snapshot.scope + " Custom apps stay outside this list.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } label: {
            HStack {
                Label("Recognized software", systemImage: "app.dashed").font(.headline)
                Spacer()
                Text(date, style: .time).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}
