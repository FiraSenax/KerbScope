import AppKit
import KerbScopeCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DiagnosticWindow: NSWindow {
    private let model: DiagnosticModel
    init(model: DiagnosticModel, capture: @escaping () -> Void, resume: @escaping () -> Void) {
        self.model = model
        let view = DiagnosticsView(model: model, capture: capture, resume: resume)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        super.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "KerbScope Diagnostics"
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace]
        contentView = host
        contentMinSize = NSSize(width: 680, height: 530)
        center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    override func close() {
        model.sheet = nil
        super.close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private enum DiagnosticTab: String, CaseIterable {
    case health = "Health", timeline = "Timeline", incidents = "Incidents", compare = "Compare", assistant = "Assistant"
}

private enum EventFilter: String, CaseIterable {
    case all = "All events", changes = "Ticket changes", problems = "Problem markers"
    case environment = "Network & session", clients = "Applications", checks = "Optional checks"

    func includes(_ entry: DiagnosticTimeline.Entry) -> Bool {
        switch self {
        case .all: return true
        case .changes: return entry.change != nil
        case .problems: return entry.source == .problem
        case .environment: return [.network, .vpn, .followUp, .sleep, .wake, .unlock, .inactive].contains(entry.source)
        case .clients: return [.clientStart, .clientEnd, .opened, .blocked, .launch].contains(entry.source)
        case .checks: return [.ssoCheck, .clockCheck, .dnsCheck].contains(entry.source)
        }
    }
}

@MainActor
struct DiagnosticsView: View {
    @ObservedObject var model: DiagnosticModel
    let capture: () -> Void
    let resume: () -> Void

    @State private var tab = DiagnosticTab.health
    @State private var filter = EventFilter.all
    @State private var symptom = IdentityHealth.Symptom.allCases[0]
    @State private var confirmClear = false
    @State private var exportFailed = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                header
                overview
                Picker("Diagnostics", selection: $tab) {
                    ForEach(DiagnosticTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.large)
            }
            .padding(.horizontal, 20).padding(.top, 16)

            switch tab {
            case .health: page { health }
            case .timeline: timeline
            case .incidents: page { IncidentView(timeline: model.timeline) }
            case .compare: page { comparison }
            case .assistant: page { assistant }
            }

            Divider()
            footer
        }
        .alert("The report could not be saved.", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .endpoint:
                EndpointView(canCheck: { ManagedPolicy.current.allowsNetwork && model.policy().readOnly })
            case .support:
                SupportPreview(timeline: model.timeline)
            case .validation:
                SupportPreview(validation: model.prepareValidation,
                               softwareCheck: { try await model.optionalReading(model.readSoftware) },
                               settingsCheck: { try await model.optionalReading { await SharedKerberosSettings.read() } })
            }
        }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 14)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.path.ecg.rectangle.fill").font(.system(size: 32))
                .foregroundStyle(.teal).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Read-only diagnostics").font(.title2.bold())
                Text(model.managed.readOnly ? "Your organization requires read-only mode."
                     : "Closing this window keeps switching paused.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: model.mark) {
                HStack(spacing: 6) {
                    Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text("Mark Problem")
                    if model.hotKeyActive { Text("⌃⌥⌘M").foregroundStyle(.secondary) }
                }
            }
            .help("Mark the current time and capture the ticket state.")
            Button(model.managed.readOnly ? "End Diagnostics…" : "Resume Switching…", action: resume)
                .disabled(model.busy || model.checking || model.sheetOpen)
        }
    }

    private var overview: some View {
        let snapshot = model.sample
        let health = model.health
        let known = snapshot?.known == true
        let missing = snapshot == nil ? "Not checked" : "Unavailable"
        let preferred = snapshot.flatMap { sample in sample.matches.map { "\(sample.matchesValid) of \($0)" } }
        return VStack(spacing: 10) {
            HStack(spacing: 0) {
                metric("Default", snapshot?.identity.rawValue ?? "—", snapshot?.lifetime.rawValue ?? missing)
                Divider()
                metric("Entra", snapshot.map { "\($0.cloudValid) of \($0.cloud)" }, known ? "valid tickets" : missing,
                       available: known)
                Divider()
                metric("Other realms", snapshot.map { "\($0.otherValid) of \($0.other)" }, known ? "valid tickets" : missing,
                       available: known)
                Divider()
                metric("Preferred realm", preferred, known ? (preferred == nil ? "Not configured" : "valid tickets") : missing)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                indicator(health?.severity ?? .unknown)
                Text(health?.summary ?? (model.busy ? "Reading tickets…" : "No ticket snapshot yet."))
                    .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.busy || model.checking { ProgressView().controlSize(.small).accessibilityLabel("Checking") }
                if let date = model.lastSample {
                    Text("Tickets at \(time(date))").font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary).fixedSize()
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String?, _ caption: String, available: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(available ? value ?? "—" : "—").font(.title3.bold().monospacedDigit())
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .combine)
    }

    private func indicator(_ severity: IdentityHealth.Severity) -> some View {
        let style: (symbol: String, color: Color, label: String)
        switch severity {
        case .good: style = ("checkmark.circle.fill", .green, "Good")
        case .warning: style = ("exclamationmark.triangle.fill", .orange, "Warning")
        case .issue: style = ("exclamationmark.circle.fill", .red, "Issue")
        case .unknown: style = ("questionmark.circle", .secondary, "Unknown")
        }
        return Image(systemName: style.symbol).foregroundStyle(style.color)
            .frame(width: 17).accessibilityLabel(style.label).help(style.label)
    }

    @ViewBuilder private var health: some View {
        if !model.managed.allowsNetwork {
            Label("Your organization has disabled network checks.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
        }
        if let result = model.health {
            GroupBox {
                VStack(spacing: 0) {
                    ForEach(result.rows.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        healthRow(result.rows[index])
                    }
                }
                .padding(.horizontal, 6)
            }
            if let mapping = model.ticketMapping, let date = model.lastSSO {
                PlatformTicketsView(mapping: mapping, date: date)
            }
            if let configuration = model.kerberosConfiguration {
                KerberosConfigurationView(configuration: configuration)
            }
            if let software = model.software, let date = model.lastSoftware {
                SoftwareView(snapshot: software, date: date)
            }
            HStack {
                Text("Optional checks expire after five minutes, a network change or wake.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Check TLS…") { model.sheet = .endpoint }
                    .disabled(!model.managed.allowsNetwork || model.checking)
                    .help("Review a server name before connecting to port 443.")
            }
        } else {
            hint("Capture a ticket snapshot to see health and optional checks.", symbol: "waveform.path.ecg")
        }
    }

    private func healthRow(_ row: IdentityHealth.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            indicator(row.severity)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.title).font(.headline).fixedSize()
                    Text(row.detail)
                }
                if !row.advice.isEmpty { Text(row.advice).font(.callout).foregroundStyle(.secondary) }
                switch row.kind {
                case .dns:
                    Text(!model.managed.allowsNetwork ? "Disabled by management." : model.dnsAvailable
                         ? "Sends two Kerberos SRV queries for your preferred realm to system DNS."
                         : "Requires a preferred DNS realm.")
                        .font(.callout)
                        .help("The system resolver sees the realm name. Names ending in .local may use multicast DNS.")
                case .clock:
                    Text(verbatim: "Uses HTTPS to www.apple.com for a rough time comparison.").font(.callout)
                case .sso:
                    Text("Compares Platform SSO imports with local ticket caches.").font(.callout)
                case .clients:
                    if !model.clients.isEmpty {
                        Text(model.clients.joined(separator: "  ·  ")).font(.callout.weight(.medium))
                    }
                case .kerberos:
                    EmptyView()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            switch row.kind {
            case .sso:
                check("Check SSO", date: model.lastSSO, action: model.checkSSO)
            case .dns:
                check("Check DNS", date: model.lastDNS, action: model.checkDNS)
                    .disabled(!model.dnsAvailable)
                    .help("Sends your preferred realm to system DNS. Names ending in .local may use multicast DNS.")
            case .clock:
                check("Check clock", date: model.lastClock, action: model.checkClock)
                    .disabled(!model.managed.allowsNetwork)
            case .clients:
                check("Check Software", date: model.lastSoftware, action: model.checkSoftware)
                    .help("Check known running apps and look for installed SSO and VPN clients on this Mac.")
            case .kerberos:
                EmptyView()
            }
        }
        .padding(.vertical, 9)
    }

    private func check(_ title: String, date: Date?, action: @escaping () -> Void) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            Button(title, action: action).disabled(model.checking)
            if let date { Text(time(date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .frame(width: 129, alignment: .trailing)
    }

    private var timeline: some View {
        let entries = model.timeline.entries.reversed().filter(filter.includes)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker("Show", selection: $filter) {
                    ForEach(EventFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Text("\(entries.count) of \(model.timeline.entries.count)").foregroundStyle(.secondary)
                Spacer()
                if !model.hotKeyActive {
                    Label("Marker shortcut unavailable", systemImage: "keyboard")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            if !model.monitoringNetwork {
                Text("Network events unavailable. Periodic checks remain active.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            if entries.isEmpty {
                hint("No matching events. Choose another filter or capture a snapshot.", symbol: "clock")
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        event(entry)
                        Divider()
                    }
                }
            }
            .id(filter)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 20).padding(.top, 14)
    }

    private func event(_ entry: DiagnosticTimeline.Entry) -> some View {
        let marked = entry.source == .problem
        let eventOnly = entry.eventDetail != nil || entry.source == .opened || entry.source == .blocked
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(time(entry.date)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 90, alignment: .leading).help(entry.date.formatted())
            Image(systemName: marked ? "flag.fill" : entry.change == nil ? "circle.fill" : "arrow.triangle.2.circlepath")
                .font(marked || entry.change != nil ? .body : .system(size: 6))
                .foregroundStyle(marked ? Color.orange : entry.change == nil ? .secondary : .teal)
                .frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.source.rawValue).fontWeight(.semibold)
                if let change = entry.change { Text(change.rawValue).font(.callout) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(eventOnly ? entry.eventDetail ?? "Event only" : entry.snapshot.headline)
                .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            Image(systemName: entry.readOnly ? "eye" : "arrow.left.arrow.right")
                .foregroundStyle(.secondary).frame(width: 18)
                .accessibilityLabel(entry.readOnly ? "Read-only" : "Switching enabled")
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(marked ? Color.orange.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .help(eventOnly ? "Event only. See nearby ticket observations." : entry.snapshot.summary)
    }

    @ViewBuilder private var comparison: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reference snapshot").font(.headline)
                Text(model.baselineDate.map { "Last sample " + $0.formatted(date: .abbreviated, time: .standard) }
                     ?? "Keep a snapshot in memory before reproducing the problem.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.baseline != nil {
                Button("Remove", action: model.removeBaseline)
            }
            Button(model.baseline == nil ? "Save Reference" : "Replace Reference", action: model.saveBaseline)
                .disabled(model.busy || model.checking || model.health == nil)
        }
        if let reference = model.baseline {
            let changes = model.changes
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label(reference.summary, systemImage: "bookmark").foregroundStyle(.secondary)
                    Divider()
                    Text("Changes since reference").font(.headline)
                    if model.health == nil {
                        Text("Capture a current snapshot to compare.")
                    } else if changes.isEmpty {
                        Text("No changes in the available checks.")
                    } else {
                        ForEach(changes.indices, id: \.self) { index in
                            Text(changes[index])
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
        } else {
            hint("Save a reference, reproduce the issue, then choose Capture to compare the results.", symbol: "bookmark")
        }
    }

    @ViewBuilder private var assistant: some View {
        Picker("Symptom", selection: $symptom) {
            ForEach(IdentityHealth.Symptom.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.fixedSize()
        if let result = model.health {
            let steps = result.steps(for: symptom)
            Text("Suggested steps based on the latest local checks").font(.headline)
            ForEach(steps.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)").font(.callout.bold().monospacedDigit())
                        .frame(width: 23, height: 23).background(Color.teal.opacity(0.16), in: Circle())
                    Text(steps[index]).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        } else {
            hint("Capture a snapshot for guidance based on this Mac.", symbol: "list.number")
        }
    }

    private func hint(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let marker = model.timeline.entries.last(where: { $0.source == .problem }) {
                    Text("Last problem marked at \(time(marker.date))").fontWeight(.medium)
                } else {
                    Text("Up to \(DiagnosticTimeline.capacity) events in memory").fontWeight(.medium)
                }
                Text(exportDescription).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Clear…") { confirmClear = true }
                .disabled(model.busy || model.checking || (model.timeline.entries.isEmpty && model.baseline == nil))
                .confirmationDialog("Clear diagnostics?", isPresented: $confirmClear) {
                    Button("Clear", role: .destructive, action: model.clear)
                } message: {
                    Text("This clears the timeline, optional checks and saved reference. Switching stays paused.")
                }
            Button("Capture", action: capture).keyboardShortcut("r").disabled(model.busy)
            Menu("Export") {
                Button("Review Support Bundle…") { model.sheet = .support }
                Button("Export Validation Report…") { model.sheet = .validation }
                    .disabled(model.managed.requiresRedactedExport || model.checking)
                    .help("Review this session with a fresh local SSO check and any active password reset comparison.")
                Button("Export Report…") { export() }
            }
            .fixedSize()
            .disabled(model.timeline.entries.isEmpty || !model.managed.allowsExport)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
    }

    private var exportDescription: String {
        guard model.managed.allowsExport else { return "Exports disabled by management." }
        if model.managed.requiresRedactedExport { return "Management limits reports to a summary." }
        return "Product names are optional in validation reports."
    }

    private func export() {
        let policy = ManagedPolicy.current
        guard policy.allowsExport else { exportFailed = true; return }
        let redacted = policy.requiresRedactedExport
        let report = model.timeline.supportReport(redacted: redacted)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KerbScope-diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = redacted ? "Only the latest ticket finding and guidance will be saved."
                                 : "Account, realm, cache and application names are excluded."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ManagedPolicy.current.permitsDiagnosticExport(redacted: redacted) else { exportFailed = true; return }
        do { try (report + "\n").write(to: url, atomically: true, encoding: .utf8) }
        catch { exportFailed = true }
    }
}
