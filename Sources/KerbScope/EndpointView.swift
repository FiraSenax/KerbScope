import KerbScopeCore
import SwiftUI

/// This sheet owns the only copy of the input and result. Neither enters the timeline.
@MainActor
struct EndpointView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var probe: Task<Void, Never>?
    @State private var result: EndpointResult?
    @State private var checkedAt: Date?
    @State private var restricted = false
    private let canCheck: () -> Bool

    init(canCheck: @escaping () -> Bool = { true }) {
        self.canCheck = canCheck
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Check a TLS connection", systemImage: "lock.shield")
                .font(.title2.bold())
            Text("Enter a DNS name you’re authorized to check. Omit https://, paths and ports.")
            TextField("login.example.com", text: $host)
                .accessibilityLabel("Server host name")
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
                .disabled(probe != nil)
                .onChange(of: host) { _ in clear() }

            if restricted || !canCheck() {
                Label("Your organization restricts network checks.", systemImage: "lock")
            } else if !host.isEmpty && !EndpointCheck.validHost(host) {
                Text("Use a full DNS name with ASCII letters, numbers, dots and hyphens.")
                    .foregroundStyle(.secondary)
            }

            Text("**Check Host** sends the name to your system resolver and connects on TCP port 443. Local names may use multicast DNS. macOS may contact certificate services.")
            Text("KerbScope sends no HTTP request, credentials or client certificate. This check stays out of reports and cannot confirm sign-in.")
                .foregroundStyle(.secondary)

            if let result, let checkedAt {
                GroupBox {
                    VStack(spacing: 8) {
                        row("Connection", result.connection)
                        row("Trust and name", result.certificate)
                        if case let .trusted(from, expiry) = result {
                            row("Server certificate valid from", date(from))
                            row("Expires", date(expiry))
                        }
                        Divider()
                        row("Checked", date(checkedAt))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(6)
                }
            }

            HStack {
                if probe != nil {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                    Button("Cancel", action: clear)
                }
                Spacer()
                Button("Check Host", action: check)
                    .disabled(probe != nil || !EndpointCheck.validHost(host) || !canCheck())
                Button("Done") {
                    clear()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: checkedAt) {
            guard checkedAt != nil else { return }
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            if !Task.isCancelled { clear() }
        }
        .onDisappear {
            clear()
            host = ""
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func date(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .shortened) ?? "Unavailable"
    }

    private func clear() {
        probe?.cancel()
        probe = nil
        result = nil
        checkedAt = nil
        restricted = false
    }

    private func check() {
        guard probe == nil, EndpointCheck.validHost(host) else { return }
        clear()
        probe = Task { [host] in
            guard !Task.isCancelled else { return }
            guard canCheck() else { restricted = true; probe = nil; return }
            let measurement = await EndpointCheck.run(host: host)
            guard !Task.isCancelled else { return }
            probe = nil
            guard canCheck() else { restricted = true; return }
            result = measurement
            checkedAt = Date()
        }
    }
}
