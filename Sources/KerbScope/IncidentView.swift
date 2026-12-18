import AppKit
import KerbScopeCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct IncidentView: View {
    let timeline: DiagnosticTimeline
    @State private var selection: UUID?

    var body: some View {
        let all = timeline.incidents
        let chosen = all.first { $0.id == selection }
        if let incident = chosen ?? all.last {
            HStack {
                Label(title(incident), systemImage: incident.source == .problem ? "flag" : "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Picker("Incident", selection: Binding(get: { chosen?.id }, set: { selection = $0 })) {
                    Text("Follow latest").tag(UUID?.none)
                    Divider()
                    ForEach(all.reversed()) { item in
                        Text(title(item)).tag(Optional(item.id))
                    }
                }
                .labelsHidden().frame(maxWidth: 265)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Text(incident.summary).fontWeight(.medium)
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Reading")
                            Text("Offset")
                            Text("Default").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Entra")
                            Text("Preferred")
                        }
                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(incident.readings, id: \.stage) { reading in
                            let sample = reading.snapshot
                            GridRow {
                                Text(reading.stage.rawValue)
                                Text(reading.seconds.map { "\($0 > 0 ? "+" : "")\($0)s" } ?? "—")
                                Text(sample?.headline ?? reading.description)
                                Text(sample.flatMap { $0.known ? "\($0.cloudValid)/\($0.cloud)" : nil } ?? "—")
                                Text(sample.flatMap { s in s.matches.map { "\(s.matchesValid)/\($0)" } } ?? "—")
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .monospacedDigit()
                    Text("Seconds from the event · valid/total tickets · — means unavailable")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(8)
            }
            Label(incident.nextStep, systemImage: "lightbulb")
            Text("Readings must be within 45 seconds of their event or marker. Timing alone cannot establish cause or which ticket the app used.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Label("Compare tickets around a sign-in problem", systemImage: "clock.arrow.circlepath").font(.headline)
                Text("Choose Capture before reproducing the issue. KerbScope compares readings around network and VPN changes, wake and unlock while switching is paused.")
                Text("Choose Mark Problem at the first sign of trouble. A marker within two minutes joins the latest change. Further markers start new comparisons.")
                Text("Up to 12 comparisons stay in memory until you clear diagnostics, resume switching or quit.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func title(_ incident: TicketIncident) -> String {
        incident.source.rawValue + " · " + incident.date.formatted(date: .omitted, time: .standard)
    }
}

@MainActor
struct SupportPreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var bundle: SupportBundle?
    @State private var error: String?
    init(timeline: DiagnosticTimeline) {
        // Keep the preview fixed even when a background read refreshes the presenting view.
        let policy = ManagedPolicy.current
        let prepared = policy.allowsExport
            ? try? SupportBundle(timeline: timeline, redacted: policy.requiresRedactedExport) : nil
        _bundle = State(initialValue: prepared)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Review support bundle", systemImage: "doc.text.magnifyingglass").font(.title2.bold())
            if let bundle {
                Text(bundle.summary).fontWeight(.medium)
                Text(bundle.redacted
                     ? "Your organization limits this file to the latest ticket finding and guidance. It excludes counts, times, events and incident comparisons."
                     : "This JSON file contains the current read-only session and incident comparisons. It excludes names, paths, exact times and optional check results. Counts and relative times may still reveal activity.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(verbatim: bundle.preview)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(height: 268)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("KerbScope could not prepare the support bundle.")
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text("Review before sharing. Choose a trusted folder.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Bundle…", action: save).disabled(bundle == nil).buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 620)
    }

    private func save() {
        let disabled = "Management settings prevent saving this preview. Close it and check the current export rules."
        guard let bundle else { return }
        guard ManagedPolicy.current.permitsDiagnosticExport(redacted: bundle.redacted) else { error = disabled; return }
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "KerbScope-support.json"
        dialog.allowedContentTypes = [.json]
        dialog.message = "Choose a new file name. Existing files are never replaced."
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        guard ManagedPolicy.current.permitsDiagnosticExport(redacted: bundle.redacted) else { error = disabled; return }
        do {
            try bundle.save(to: url)
            dismiss()
        } catch CocoaError.fileWriteFileExists {
            error = "That file already exists. Choose a new name."
        } catch {
            self.error = "Unable to save the bundle. Choose a writable folder and try again."
        }
    }
}
