import AppKit
import KerbScopeCore
import SwiftUI

@MainActor
final class SettingsWindow {
    private let window: AppPanel
    private let notifications: AppNotifications

    init(notifications: AppNotifications, updates: AppUpdates, onChange: @escaping () -> Void) {
        self.notifications = notifications
        let content = TabView {
            NotificationSettings(notifications: notifications, onChange: onChange)
                .tabItem { Label("Notifications", systemImage: "bell") }
            UpdateSettings(updates: updates)
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
            ManagementSettings()
                .tabItem { Label("Management", systemImage: "building.2") }
        }
        .fixedSize()
        .padding(12)
        window = AppPanel(title: "KerbScope Settings", content: content)
    }

    func show() {
        notifications.refreshAuthorization()
        window.show()
    }
}

@MainActor
private struct NotificationSettings: View {
    @ObservedObject var notifications: AppNotifications
    let onChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                option(.entraDefault, "When the default changes to Entra outside KerbScope.",
                       "cloud", .blue)
                Divider()
                option(.temporaryEnded, "When the timer expires or you return early.",
                       "timer", .teal)
            }

            group("Needs attention") {
                option(.platformSignIn, "Checks local sign-in at wake, unlock and every 5 minutes.",
                       "person.crop.circle.badge.exclamationmark", .indigo)
                Divider()
                option(.automaticFailure, "When KerbScope cannot restore the intended ticket.",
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
        .padding(.vertical, 5)
    }

    private func openNotificationSettings() {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        let query = Bundle.main.bundleIdentifier.map { "?id=\($0)" } ?? ""
        if let url = URL(string: pane + query) { NSWorkspace.shared.open(url) }
    }
}

@MainActor
private struct UpdateSettings: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        VStack(spacing: 20) {
            ProjectHeader(iconSize: 76)

            if let message = updates.unavailable {
                Text(message).multilineTextAlignment(.center)
            } else {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Update channel", selection: $updates.includeCandidates) {
                            Text("Stable").tag(false)
                            Text("Release Candidates").tag(true)
                        }
                        .disabled(!updates.canChangeChannel)
                        if updates.includeCandidates {
                            Text("Includes prereleases. Your install preference applies to these builds too.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Divider()
                        Toggle(isOn: $updates.checksAutomatically) {
                            Label("Automatically check for updates", systemImage: "arrow.triangle.2.circlepath")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                        Toggle(isOn: $updates.installsAutomatically) {
                            Label("Download and install on quit", systemImage: "arrow.down.circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(!updates.allowsInstallation)
                    }
                    .toggleStyle(.switch)
                    .padding(8)
                }
                VStack(spacing: 6) {
                    if updates.paused {
                        Label("Updates pause during read-only diagnostics.", systemImage: "pause.circle")
                    } else if updates.hasReminder {
                        Label("An update is available.", systemImage: "arrow.down.circle.fill")
                    } else if updates.discoveryFailed {
                        Label("Couldn’t check release candidates. Try again.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Button(updates.checkTitle, action: updates.check)
                        .disabled(!updates.canCheck)
                    if !updates.discoveryFailed {
                        Text(updates.lastCheck.map { "Last checked " + $0.formatted(date: .abbreviated, time: .shortened) }
                             ?? "No checks yet")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                Text("KerbScope checks GitHub daily when automatic checks are on. No ticket or account details are sent.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            HStack(spacing: 20) {
                Link("GitHub Repository", destination: Project.repository)
                Link("Releases", destination: Project.releases)
            }
        }
        .padding(24)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private struct ManagementSettings: View {
    @State private var policy = ManagedPolicy.current

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Managed settings", systemImage: "building.2").font(.title2.bold())
                Spacer()
                Button("Refresh") { policy = .current }
            }
            Text(policy.keys.isEmpty
                 ? "macOS reports no enforced KerbScope preferences. This Mac may still be enrolled in device management."
                 : "These rules apply to KerbScope on this Mac. They do not control other apps.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GroupBox {
                VStack(spacing: 0) {
                    row("Switching", policy.readOnly ? "Read-only" : "User choice")
                    Divider()
                    row("Preferred realm", policy.preferredRealm == nil ? "User choice" : "Set by organization")
                    Divider()
                    row("Automatic switching", policy.automatic.map { $0 ? "Enabled" : "Disabled" } ?? "User choice")
                    Divider()
                    row("Check interval", policy.interval.map { "\($0) seconds" } ?? "Adaptive")
                    Divider()
                    row("Network checks", policy.allowsNetwork ? "On request" : "Disabled")
                    Divider()
                    row("Diagnostic exports", policy.allowsExport ? "On request" : "Disabled")
                }.padding(.horizontal, 8)
            }
            if !policy.invalid.isEmpty {
                Label("Invalid profile settings", systemImage: "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(.orange)
                Text(policy.invalid.map(\.rawValue).sorted().joined(separator: ", "))
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            Text("Read-only diagnostics pause switching and renewal. Network restrictions apply to diagnostic checks and ticket renewal. Update settings are separate.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { policy = .current }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            policy = .current
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).fontWeight(.medium)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }.padding(.vertical, 10)
    }
}
