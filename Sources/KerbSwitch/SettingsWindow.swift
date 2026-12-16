import AppKit
import KerbSwitchCore
import SwiftUI

@MainActor
final class SettingsWindow {
    private let window: NSWindow
    private let notifications: AppNotifications

    init(notifications: AppNotifications, onChange: @escaping () -> Void) {
        self.notifications = notifications
        let content = NotificationSettings(notifications: notifications, onChange: onChange)
        let host = NSHostingController(rootView: content)
        window = PreferencesPanel(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.title = "KerbSwitch Settings"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.setContentSize(host.view.fittingSize)
        window.center()
    }

    func show() {
        notifications.refreshAuthorization()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// An accessory app has no main menu to provide the standard Close shortcut.
private final class PreferencesPanel: NSWindow {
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
private struct NotificationSettings: View {
    @ObservedObject var notifications: AppNotifications
    let onChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Notifications").font(.title2.bold())
                    Text("These alerts never show usernames or realm names.")
                        .foregroundStyle(.secondary)
                }
            }

            group("Ticket activity") {
                option(.expiry, "10 minutes before your default ticket expires.", "clock", .indigo)
                Divider()
                option(.preferredSwitch, "After a verified switch to your work realm (except Entra).",
                       "checkmark.circle", .green)
                Divider()
                option(.entraDefault, "When the default changes to Entra outside KerbSwitch.",
                       "cloud", .blue)
                Divider()
                option(.temporaryEnded, "When the timer expires or you return early.",
                       "timer", .teal)
            }

            group("Needs attention") {
                option(.automaticFailure, "When KerbSwitch cannot restore the intended ticket.",
                       "exclamationmark.triangle", .orange)
                Divider()
                option(.launchBlocked, "When the application or ticket check blocks a launch.",
                       "lock", .red)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let message = notifications.statusMessage {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if notifications.isAuthorized {
                        Label {
                            Text("Notifications allowed").foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        .font(.callout)
                    } else {
                        Text("macOS may ask for permission.").font(.callout).foregroundStyle(.secondary)
                    }
                    if notifications.isDenied {
                        Button("Open System Settings", action: openNotificationSettings)
                            .buttonStyle(.link)
                    }
                }
                Spacer(minLength: 0)
                Button("Send Test Notification", action: notifications.sendTest)
                    .disabled(notifications.isDenied)
                    .help("Send a sample alert without changing your notification choices.")
            }
            // Reserve room for two lines and the link when authorization changes.
            .frame(minHeight: 50)
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 8)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            notifications.refreshAuthorization()
        }
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            GroupBox {
                VStack(spacing: 0, content: content).padding(.horizontal, 6)
            }
        }
    }

    private func option(_ kind: NotificationKind, _ detail: String,
                        _ symbol: String, _ color: Color) -> some View {
        let enabled = Binding(
            get: { notifications.isEnabled(kind) },
            set: { value in
                notifications.setEnabled(value, for: kind)
                onChange()
            })
        return Toggle(isOn: enabled) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(color).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).fontWeight(.medium)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch)
        .accessibilityLabel(kind.title)
        .accessibilityHint(detail)
        .padding(.vertical, 7)
    }

    private func openNotificationSettings() {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        let query = Bundle.main.bundleIdentifier.map { "?id=\($0)" } ?? ""
        if let url = URL(string: pane + query) { NSWorkspace.shared.open(url) }
    }
}
