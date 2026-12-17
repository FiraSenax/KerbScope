import AppKit
import KerbScopeCore
import SwiftUI

/// This inspector has its own lifecycle, independent of the ticket diagnostics session.
@MainActor
final class PlatformSSOWindow: NSWindow {
    private let model = PlatformSSOModel()

    init() {
        let host = NSHostingView(rootView: PlatformSSOView(model: model))
        host.sizingOptions = []
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "KerbScope — Platform SSO"
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace]
        contentView = host
        contentMinSize = NSSize(width: 490, height: 360)
        center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        if model.snapshot == nil { model.refresh() }
    }

    override func close() {
        model.clear()
        super.close()
    }

    override func resignKey() {
        super.resignKey()
        model.focusChanged(.resignedKey)
    }

    override func becomeKey() {
        super.becomeKey()
        model.focusChanged(.becameKey)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil)
            case "r": model.refresh()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class PlatformSSOModel: ObservableObject {
    @Published private(set) var snapshot: (status: PlatformSSOStatus, date: Date)?
    @Published private(set) var reading = false
    @Published private(set) var history = PlatformSSOHistory()
    @Published private(set) var settingsUnavailable = false
    @Published private(set) var returnCheck = PlatformSSOReturnCheck()
    private var request: Task<Void, Never>?

    func openUsersAndGroups() {
        guard !reading, snapshot != nil else { return }
        _ = returnCheck.handle(.begin)
        let pane = URL(string: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension")
        let opened = pane.map { NSWorkspace.shared.open($0) } == true
        guard returnCheck.pending else { return }
        settingsUnavailable = !opened
        if returnCheck.handle(.opened(opened)) { refresh() }
    }

    func focusChanged(_ event: PlatformSSOReturnCheck.Event) {
        guard returnCheck.pending else { return }
        if returnCheck.handle(event) { refresh() }
    }

    func refresh() {
        _ = returnCheck.handle(.cancel)
        settingsUnavailable = false
        guard !reading else { return }
        reading = true
        request = Task {
            let status = await Task.detached(priority: .userInitiated) { PlatformSSOStatus.read() }.value
            // A previous read might finish after close and reopen.
            guard !Task.isCancelled else { return }
            let date = Date()
            history.record(status, after: snapshot?.status, at: date)
            snapshot = (status, date)
            reading = false
            request = nil
        }
    }

    func clear() {
        _ = returnCheck.handle(.cancel)
        request?.cancel()
        request = nil
        reading = false
        history = PlatformSSOHistory()
        settingsUnavailable = false
        snapshot = nil
    }
}

@MainActor
private struct PlatformSSOView: View {
    @ObservedObject var model: PlatformSSOModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "person.text.rectangle").font(.system(size: 32))
                    .foregroundStyle(.teal).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Platform SSO").font(.title2.bold())
                    if let date = model.snapshot?.date {
                        Text("Last checked \(date.formatted(date: .abbreviated, time: .standard))")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.reading { ProgressView().controlSize(.small).accessibilityLabel("Reading local status") }
                Button(action: model.refresh) {
                    Label("Refresh Status", systemImage: "arrow.clockwise")
                }
                .disabled(model.reading)
                .help("Read the current status from macOS without requesting a new token (⌘R)")
            }
            .padding(20)
            Divider()
            GeometryReader { area in
                ScrollView {
                    if let status = model.snapshot?.status {
                        VStack(alignment: .leading, spacing: 16) {
                            summary(status)
                            renewal(status)
                            history
                            section("Session", symbol: "clock", fields: status.session)
                            section("Configuration", symbol: "slider.horizontal.3", fields: status.configuration)
                            section("Keys", symbol: "key", fields: status.keys)
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .topLeading)
                    } else {
                        Text("Reading Platform SSO status from macOS…").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: area.size.height)
                    }
                }
            }
            Divider()
            Label("Closing this window clears its status and history.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .textSelection(.disabled)
    }

    private func renewal(_ status: PlatformSSOStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Token renewal", systemImage: "arrow.triangle.2.circlepath").font(.headline)
                Spacer()
                Button("Open Users & Groups…", action: model.openUsersAndGroups)
                    .disabled(model.reading || model.returnCheck.pending)
                    .help("Open System Settings. KerbScope checks status once when you return to this window.")
            }
            Text(status.registrationConfirmed
                 ? "Open your account details and use the token refresh option if available. KerbScope checks status once when you return to this window."
                 : "Check your account’s Platform SSO registration in System Settings. macOS controls whether token refresh is available.")
                .font(.callout).foregroundStyle(.secondary)
            if model.settingsUnavailable {
                Text("Open System Settings → Users & Groups manually, then click Refresh Status here.").foregroundStyle(.orange)
            } else if model.returnCheck.pending {
                Text("Waiting for you to return. You can also click Refresh Status now.").foregroundStyle(.secondary)
            } else if !model.reading, let receipt = model.history.entries.last?.receipt {
                Text("Since the previous check · \(receipt.rawValue)").font(.callout.weight(.medium))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var history: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("Last \(PlatformSSOHistory.capacity) checks in this window. A new receipt time can reflect token renewal.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(model.history.entries.reversed()) { entry in
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(entry.date.formatted(date: .abbreviated, time: .standard))
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("Device · \(entry.registration)")
                            Text("Tokens · \(entry.session)")
                            if let receipt = entry.receipt {
                                Text(receipt.rawValue).font(.callout).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 6)
        } label: {
            Label("Registration and session history (\(model.history.entries.count))",
                  systemImage: "clock.arrow.circlepath").font(.headline)
        }
    }

    private func summary(_ status: PlatformSSOStatus) -> some View {
        let state: (title: String, symbol: String, color: Color)
        switch status.health {
        case .current: state = ("Current", "checkmark.circle.fill", .green)
        case .attention: state = ("Needs attention", "exclamationmark.triangle.fill", .orange)
        case .unconfigured: state = ("No configuration reported", "info.circle.fill", .secondary)
        case .unknown: state = ("Status unknown", "questionmark.circle.fill", .secondary)
        case .unavailable: state = ("Status unavailable", "info.circle.fill", .secondary)
        }
        return Group {
            if status.configuration.isEmpty, status.session.isEmpty, status.keys.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: state.symbol).font(.system(size: 36)).foregroundStyle(state.color)
                        .accessibilityHidden(true)
                    Text(state.title).font(.title3.bold())
                    Text(status.summary).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 350)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                banner(state.title, symbol: state.symbol, color: state.color, detail: status.summary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func banner(_ title: String, symbol: String, color: Color, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder
    private func section(_ title: String, symbol: String, fields: [PlatformSSOStatus.Field]) -> some View {
        if !fields.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Label(title, systemImage: symbol).font(.headline).accessibilityAddTraits(.isHeader)
                GroupBox {
                    VStack(spacing: 0) {
                        ForEach(fields.indices, id: \.self) { index in
                            if index > 0 { Divider() }
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(fields[index].label).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                Text(fields[index].value).fontWeight(.medium).multilineTextAlignment(.trailing)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 6)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
        }
    }
}
