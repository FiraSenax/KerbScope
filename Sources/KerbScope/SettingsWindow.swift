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
            ManagementSettings {
                updates.refreshManagement()
                onChange()
            }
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
                option(.expiry, "\(notifications.warningInterval) before your default ticket expires.", "clock", .indigo)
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
                option(.platformSignIn, notifications.platformThreshold == 1
                       ? "Checks local sign-in at wake, unlock and every 5 minutes."
                       : "After \(notifications.platformThreshold) consecutive reports of session expiry.",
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
                    if !notifications.permitted {
                        Label("Notifications are disabled by your organization.", systemImage: "bell.slash")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if let message = notifications.statusMessage {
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
                    .disabled(notifications.isDenied || !notifications.permitted)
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
        .disabled(!notifications.permitted)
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
                        if updates.channelManaged {
                            Label("Your organization sets the update channel.", systemImage: "lock")
                                .font(.callout).foregroundStyle(.secondary)
                        }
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
    let onRefresh: () -> Void

    private var updateSource: String {
        guard UpdatePolicy(policy).valid else { return "Disabled – invalid profile" }
        return switch policy.updateManagement {
        case .intune: "Intune"
        case .sparkle: "Sparkle"
        case .user: "User choice"
        }
    }

    private var channel: String {
        guard UpdatePolicy(policy).valid else { return "Disabled" }
        guard policy.updateManagement != .intune else { return "Managed in Intune" }
        switch policy.updateChannel {
        case .stable: return "Stable"
        case .rc: return "Release candidates"
        case nil: return "User choice"
        }
    }

    private func refresh() {
        policy = .current
        onRefresh()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Managed settings", systemImage: "building.2").font(.title2.bold())
                Spacer()
                Button("Refresh", action: refresh)
            }
            Text(policy.keys.isEmpty
                 ? "macOS reports no enforced KerbScope preferences. This Mac may still be enrolled in device management."
                 : "These rules apply to KerbScope on this Mac. They do not control other apps.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tickets and applications").font(.headline)
                    row("Switching", policy.readOnly ? "Read-only" : "User choice")
                    row("Preferred realm", policy.preferredRealm == nil ? "User choice" : "Set by organization")
                    row("Automatic switching", policy.readOnly ? "Disabled" :
                        policy.automatic.map { $0 ? "Enabled" : "Disabled" } ?? "User choice")
                    row("Check interval", policy.interval.map { "\($0) seconds" } ?? "Adaptive")
                    row("Ticket renewal", policy.allowsTicketRenewal ? "On request" : "Disabled")
                    row("App launches", policy.readOnly ? "Disabled" :
                        policy.allowedApplications.map { $0.isEmpty ? "Disabled" : "Restricted by realm" } ?? "Approved apps")
                    Divider()
                    Text("Diagnostics").font(.headline)
                    row("Network checks", policy.allowsNetwork ? "On request" : "Disabled")
                    row("Diagnostic exports", !policy.allowsExport ? "Disabled" :
                        policy.requiresRedactedExport ? "Summary only" : "On request")
                    Divider()
                    Text("Updates and notifications").font(.headline)
                    row("Update management", updateSource)
                    row("Update channel", channel)
                    row("Notifications", policy.notificationsEnabled == false ? "Disabled" : "User choice")
                    row("Expiry warning", policy.notificationsEnabled == false ? "Disabled" :
                        ExpiryWarning.intervalLabel(policy.expiryWarningMinutes ?? ExpiryWarning.defaultMinutes))
                    if policy.notificationsEnabled != false {
                        let samples = policy.platformFailureThreshold
                        row("Platform SSO expiry", samples == 1 ? "One confirmation" : "\(samples) confirmations in a row")
                        if !policy.quietHours.isEmpty {
                            Divider()
                            Text("Quiet hours (local time)").font(.headline)
                            ForEach(NotificationKind.allCases, id: \.self) { kind in
                                if let hours = policy.quietHours[kind] {
                                    row(kind.title, hours.label)
                                }
                            }
                        }
                    }
                }
                .padding(.trailing, 10)
            }
            .frame(height: 350)
            if !policy.invalid.isEmpty {
                Label("Invalid profile settings", systemImage: "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(.orange)
                Text(policy.invalid.map(\.rawValue).sorted().joined(separator: ", "))
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            Text("Read-only diagnostics pause switching and renewal. Each application must still pass signature verification.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            policy = .current
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)) { _ in
            let current = ManagedPolicy.current
            if policy != current { policy = current }
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).fontWeight(.medium)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }.padding(.vertical, 2)
    }
}
