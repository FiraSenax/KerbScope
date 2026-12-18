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
    private struct Options: Equatable {
        var software = false
        var settings = false
    }

    @State private var options = Options()
    @State private var additional: SupportBundle?
    @State private var software: SoftwareSnapshot?
    @State private var settings: SharedKerberosSettings?
    private let validation: (() async throws -> SupportBundle)?
    private let softwareCheck: (() async throws -> SoftwareSnapshot)?
    private let settingsCheck: (() async throws -> SharedKerberosSettings)?
    private var selected: SupportBundle? {
        if options == Options() { return bundle }
        return additional
    }

    init(timeline: DiagnosticTimeline) {
        // Keep the preview fixed even when a background read refreshes the presenting view.
        validation = nil
        softwareCheck = nil
        settingsCheck = nil
        let policy = ManagedPolicy.current
        let prepared = policy.allowsExport
            ? try? SupportBundle(timeline: timeline, redacted: policy.requiresRedactedExport) : nil
        _bundle = State(initialValue: prepared)
    }

    init(validation: @escaping () async throws -> SupportBundle,
         softwareCheck: (() async throws -> SoftwareSnapshot)? = nil,
         settingsCheck: (() async throws -> SharedKerberosSettings)? = nil) {
        self.validation = validation
        self.softwareCheck = softwareCheck
        self.settingsCheck = settingsCheck
    }

    private func description(_ bundle: SupportBundle) -> String {
        if bundle.redacted {
            return "Your organization limits this file to the latest ticket finding and guidance. It excludes counts, times, events and incident comparisons."
        }
        if validation != nil {
            return "Includes the session, incident comparisons and a fresh SSO check with Kerberos configuration. An active marker adds reset timing. Counts and timing can reveal activity."
        }
        return "This JSON file contains the current read-only session and incident comparisons. It excludes names, paths, exact times and optional check results. Counts and relative times may still reveal activity."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(validation == nil ? "Review support bundle" : "Review validation report",
                  systemImage: "doc.text.magnifyingglass").font(.title2.bold())
            if let bundle {
                Text(bundle.validationSummary ?? bundle.summary).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                Text(description(bundle))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if validation != nil { optionalChecks }
                Group {
                    if let selected {
                        ScrollView {
                            Text(verbatim: selected.preview)
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                    } else {
                        ProgressView("Reading selected details…").frame(maxWidth: .infinity)
                    }
                }
                .frame(height: validation == nil ? 268 : 210)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            } else if validation == nil {
                Text("KerbScope could not prepare the support bundle.")
            } else if error == nil {
                ProgressView("Checking local Platform SSO status and ticket caches…")
                    .frame(maxWidth: .infinity, minHeight: 140)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text("Unencrypted JSON. Review before sharing.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(validation == nil ? "Save Bundle…" : "Save Report…", action: save)
                    .disabled(selected == nil).buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 620)
        .task(id: options) { await updatePreview(options) }
        .task {
            guard let validation, bundle == nil else { return }
            do {
                bundle = try await validation()
            } catch DiagnosticModel.ValidationError.contextChanged {
                error = "The network, session or settings changed during the check. Close this preview and export again."
            } catch {
                if !Task.isCancelled {
                    self.error = "Unable to prepare the report. Check the managed export settings and try again."
                }
            }
        }
    }

    // Drop a deselected result immediately. Re-enabling the option must check
    // the current context and permissions again before preparing a new preview.
    private func inclusion(_ key: WritableKeyPath<Options, Bool>) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] }, set: { enabled in
            additional = nil
            options[keyPath: key] = enabled
            if !options.software { software = nil }
            if !options.settings { settings = nil }
        })
    }

    private var optionalChecks: some View {
        VStack(alignment: .leading, spacing: 6) {
            if softwareCheck != nil {
                Toggle("Check and include recognized software", isOn: inclusion(\.software))
                if options.software, let software {
                    Text(software.products.isEmpty ? "No matching products detected."
                         : software.products.map(\.name).joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if settingsCheck != nil {
                Toggle("Check and include shared Kerberos settings", isOn: inclusion(\.settings))
                if options.settings, let settings {
                    Text(settings.summary).font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("Each option runs a local check. Only catalog product names, activity, settings and counts can be added.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .toggleStyle(.checkbox)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func updatePreview(_ request: Options) async {
        guard let bundle, request != Options() else { return }
        error = nil
        do {
            if request.software, software == nil, let softwareCheck {
                let result = try await softwareCheck()
                try Task.checkCancellation()
                software = result
            }
            if request.settings, settings == nil, let settingsCheck {
                let result = try await settingsCheck()
                try Task.checkCancellation()
                settings = result
            }
            guard !Task.isCancelled, options == request else { return }
            additional = try bundle.including(software: request.software ? software : nil,
                                              sharedSettings: request.settings ? settings : nil)
        } catch {
            guard !Task.isCancelled, options == request else { return }
            options = Options()
            software = nil
            settings = nil
            additional = nil
            self.error = error is DiagnosticModel.ValidationError
                ? "The network, session or settings changed. Close this preview and export again."
                : "The extra checks could not be included. Review the export rules and reopen the report."
        }
    }

    private func save() {
        let disabled = "Management settings prevent saving this preview. Close it and check the current export rules."
        guard let bundle = selected else { return }
        guard ManagedPolicy.current.permitsDiagnosticExport(redacted: bundle.redacted) else { error = disabled; return }
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = validation == nil ? "KerbScope-support.json" : "KerbScope-validation.json"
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
            self.error = "Unable to save the file. Check the export settings and choose a writable folder."
        }
    }
}
