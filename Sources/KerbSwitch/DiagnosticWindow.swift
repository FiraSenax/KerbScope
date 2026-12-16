import AppKit
import KerbSwitchCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DiagnosticModel: ObservableObject {
    @Published var timeline = DiagnosticTimeline()
    @Published var clients: [String] = []
    @Published var lastSample: Date?
    @Published var busy = false
    @Published var monitoringNetwork = false

    func record(_ source: ObservationSource, tickets: [Credential]?, previous: [Credential]?,
                session: TicketSession, at date: Date, inconsistent: Bool = false) {
        timeline.record(source, tickets: tickets, previous: previous, session: session,
                        at: date, running: clients.count, inconsistent: inconsistent)
        lastSample = date
    }
}

@MainActor
final class DiagnosticWindow: NSWindow {
    init(model: DiagnosticModel, capture: @escaping () -> Void, resume: @escaping () -> Void) {
        let view = DiagnosticsView(model: model, capture: capture, resume: resume)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        super.init(contentRect: NSRect(x: 0, y: 0, width: 660, height: 610),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "KerbSwitch Diagnostics"
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace]
        contentView = host
        contentMinSize = NSSize(width: 600, height: 540)
        setContentSize(NSSize(width: 660, height: 610))
        center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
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

@MainActor
struct DiagnosticsView: View {
    @ObservedObject var model: DiagnosticModel
    let capture: () -> Void
    let resume: () -> Void
    @State private var exportFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg.rectangle.fill").font(.system(size: 32))
                    .foregroundStyle(.teal).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Read-only diagnostics").font(.title2.bold())
                    Text("Switching stays paused when you close this window.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Resume Switching…", action: resume).disabled(model.busy)
            }

            if let snapshot = model.timeline.entries.last?.snapshot {
                HStack(spacing: 12) {
                    metric("Default", snapshot.identity.rawValue, snapshot.lifetime.rawValue)
                    metric("Entra", snapshot.known ? "\(snapshot.cloudValid) of \(snapshot.cloud)" : "—", "valid tickets")
                    metric("Other realms", snapshot.known ? "\(snapshot.otherValid) of \(snapshot.other)" : "—", "valid tickets")
                    metric("Preferred realm", snapshot.matches.map { "\(snapshot.matchesValid) of \($0)" } ?? "—",
                           snapshot.matches == nil ? (snapshot.known ? "not configured" : "unknown") : "valid tickets")
                }
                HStack(alignment: .top, spacing: 9) {
                    let ready = snapshot.finding == .ready
                    Image(systemName: ready ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(ready ? Color.green : Color.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(snapshot.finding.rawValue).fontWeight(.semibold)
                        Text(snapshot.finding.guidance).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text(model.busy ? "Reading the current ticket list…" : "Capture a snapshot to start the timeline.")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Running clients").font(.headline)
                let names = model.clients.joined(separator: "  ·  ")
                Text(model.clients.isEmpty ? "No recognized clients observed" : names)
                    .lineLimit(2).truncationMode(.tail).help(names)
                Text("Process names are local hints. Client caches and sign-in results remain private to each app.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                Text("Timeline").font(.headline)
                if let time = model.lastSample {
                    Text("Last check \(time.formatted(date: .omitted, time: .standard))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear") {
                    model.timeline = DiagnosticTimeline()
                    model.clients = []
                    model.lastSample = nil
                }.disabled(model.busy || model.timeline.entries.isEmpty)
                Button("Capture", action: capture).disabled(model.busy).keyboardShortcut("r")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.timeline.entries.reversed()) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(entry.date.formatted(date: .omitted, time: .standard))
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 96, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.source.rawValue).fontWeight(.medium)
                                if let change = entry.change {
                                    Text(change.rawValue).foregroundStyle(.primary).font(.callout.weight(.medium))
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.snapshot.headline).foregroundStyle(.secondary)
                            Image(systemName: entry.readOnly ? "eye" : "arrow.left.arrow.right")
                                .foregroundStyle(.secondary).frame(width: 19)
                                .accessibilityLabel(entry.readOnly ? "Read-only" : "Switching enabled")
                        }.padding(.vertical, 7).help(entry.snapshot.summary)
                        Divider()
                    }
                }
            }.frame(minHeight: 75)
            if !model.monitoringNetwork {
                Text("Network events unavailable. Periodic checks remain active.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Up to \(DiagnosticTimeline.capacity) events in memory").fontWeight(.medium)
                    Text("Export includes counts, status and relative times only.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Export Report…") { export(model.timeline.supportReport) }
                    .disabled(model.timeline.entries.isEmpty).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .alert("The report could not be saved.", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func metric(_ title: String, _ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }

    private func export(_ report: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KerbSwitch-diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = "Account, realm, cache and application names are excluded."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try (report + "\n").write(to: url, atomically: true, encoding: .utf8) }
        catch { exportFailed = true }
    }
}
