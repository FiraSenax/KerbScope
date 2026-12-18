import AppKit
import KerbScopeCore
import UniformTypeIdentifiers

struct ClientTarget: Sendable {
    let profile: ClientProfile?
    let saved: ClientPin?
    var name: String { profile?.rawValue ?? saved?.name ?? "Application" }
    var bundleID: String? { profile?.identity.bundleID ?? saved?.identity.bundleID }
}

@MainActor
final class ApplicationCatalog: NSObject {
    private let defaults: UserDefaults
    private let storageKey = "verifiedApplications"
    private let legacyKey = "sapGUIApplication"
    private var pins: [ClientPin]
    private var choosing = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.pins = defaults.data(forKey: storageKey).flatMap {
            try? JSONDecoder().decode([ClientPin].self, from: $0)
        } ?? []
        super.init()
    }

    private var targets: [ClientTarget] {
        let builtIns = ClientProfile.allCases.map { profile in
            ClientTarget(profile: profile, saved: pins.first { $0.identity == profile.identity })
        }
        let custom = pins.filter { ClientProfile.matching($0.identity.bundleID) == nil }
        return builtIns + custom.map { ClientTarget(profile: nil, saved: $0) }
    }

    func menu(enabled: Bool = true, preferredRealm: String?, renewalBlockedReason: String?,
              onLaunch: @escaping @MainActor (ClientTarget, Bool) -> Void) -> NSMenuItem {
        let root = NSMenuItem(title: "Applications", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false
        let choose = NSMenu()
        let forget = NSMenu()
        let available = enabled && !choosing
        let heading = NSMenuItem(title: "Open with preferred ticket", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)

        let policy = ManagedPolicy.current
        for target in targets {
            let permitted = policy.allowedApplications == nil ||
                policy.permitsApplication(bundleID: target.bundleID ?? "", realm: preferredRealm ?? "")
            let title = target.profile == nil ? "Custom · " + target.name : target.name
            let commands = NSMenu(title: title)
            commands.autoenablesItems = false
            let check = action("Check Ticket & Open") { onLaunch(target, false) }
            check.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
            check.toolTip = "Check your preferred ticket and make it the default before opening this application."
            check.isEnabled = available && permitted
            commands.addItem(check)

            let renew = action("Renew Ticket & Open…") { onLaunch(target, true) }
            renew.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            renew.toolTip = renewalBlockedReason
                ?? "Confirm ticket renewal. KerbScope opens the app only after verifying a later expiry."
            renew.isEnabled = available && permitted && renewalBlockedReason == nil
            commands.addItem(renew)

            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = commands
            item.isEnabled = available && permitted
            if !permitted { item.toolTip = "Your organization does not allow this app with the preferred realm." }
            menu.addItem(item)
            if let profile = target.profile {
                choose.addItem(action(target.name) { [weak self] in self?.choose(profile) })
            }
            if let saved = target.saved {
                forget.addItem(action(target.name) { [weak self] in self?.forget(saved) })
            }
        }

        menu.addItem(.separator())
        let add = action("Add Application…") { [weak self] in self?.choose(nil) }
        add.isEnabled = available
        menu.addItem(add)
        for (title, submenu) in [("Choose Installation", choose), ("Forget Application", forget)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            item.isEnabled = !submenu.items.isEmpty && available
            menu.addItem(item)
        }
        root.submenu = menu
        return root
    }

    private func action(_ title: String, _ block: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = block
        return item
    }

    @objc private func performAction(_ item: NSMenuItem) {
        (item.representedObject as? @MainActor () -> Void)?()
    }

    /// The caller performs the ticket check only after all interactive prompts.
    func prepare(_ target: ClientTarget) async throws -> ClientApproval? {
        guard !choosing else { return nil }
        choosing = true
        defer { choosing = false }
        let pin: ClientPin
        if let saved = target.saved {
            pin = saved
        } else if let profile = target.profile {
            // The old URL is only a candidate, never a pre-approved installation.
            let legacy = profile == .sapGUI ? defaults.url(forKey: legacyKey) : nil
            let candidate = legacy ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: profile.identity.bundleID)
            guard let url = candidate ?? picker(profile),
                  let approved = try await register(url, profile: profile) else { return nil }
            pin = approved
        } else { throw ClientError.unavailable }

        let warnings = Self.activity().warnings(for: pin)
        if !warnings.isEmpty {
            let message = warnings.joined(separator: ", ") + " may still be using an earlier session. "
                + "Continuing can change your default ticket for other apps. KerbScope cannot verify sign-in."
            guard confirm("Application already running", message, "Continue") else { return nil }
        }
        guard pins.contains(pin) else { throw ClientError.unavailable }
        return try await ClientApproval.verify(pin.url, profile: target.profile, saved: pin)
    }

    func revalidate(_ approval: ClientApproval) async throws -> URL {
        let pin = approval.pin
        let current = try await ClientApproval.verify(pin.url, profile: nil, saved: pin)
        guard pins.contains(pin), current == approval else { throw ClientError.changed }
        return pin.url
    }

    func isRemembered(_ approval: ClientApproval) -> Bool {
        pins.contains(approval.pin)
    }

    /// Return only local display names for clients the catalog knows.
    func runningClients() -> [String] {
        let active = Self.activity()
        var names = targets.compactMap { target -> String? in
            guard let id = target.profile?.identity ?? target.saved?.identity, active.includes(id) else { return nil }
            return target.name
        }
        if active.loginClient { names.append(ClientActivity.loginClientName) }
        return names
    }

    func recognizes(_ app: NSRunningApplication) -> Bool {
        var active = ClientActivity()
        Self.observe(app, in: &active)
        return active.loginClient || targets.contains { target in
            guard let id = target.profile?.identity ?? target.saved?.identity else { return false }
            return active.includes(id)
        }
    }

    private static func observe(_ app: NSRunningApplication, in activity: inout ClientActivity) {
        let names = [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent,
                     app.executableURL?.lastPathComponent].compactMap { $0 }
        activity.observe(bundleID: app.bundleIdentifier, names: names)
    }

    private static func activity() -> ClientActivity {
        var result = ClientActivity()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            observe(app, in: &result)
        }
        return result
    }

    /// Ask Launch Services only about the catalog's SSO and VPN products. Verify local
    /// metadata to discard stale registrations. This never approves or opens an app.
    static func softwareSnapshot() async -> SoftwareSnapshot {
        let empty = SoftwareSnapshot(activity: ClientActivity(), installedBundleIDs: [])
        var candidates: [(String, [URL])] = []
        for id in SoftwareSnapshot.installationIDs {
            guard !Task.isCancelled else { return empty }
            candidates.append((id, NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)))
        }
        let worker = Task.detached(priority: .userInitiated) { [candidates] in
            var matches = Set<String>()
            for (id, urls) in candidates {
                if Task.isCancelled { break }
                if urls.contains(where: { url in
                    guard !Task.isCancelled, ClientPin.allowsLocation(url) else { return false }
                    let local = url.resolvingSymlinksInPath()
                    guard ClientPin.allowsLocation(local),
                          let values = try? local.resourceValues(forKeys: [.volumeIsLocalKey, .isDirectoryKey]),
                          values.volumeIsLocal == true, values.isDirectory == true,
                          let info = CFBundleCopyInfoDictionaryForURL(local as CFURL) as? [String: Any],
                          info["CFBundlePackageType"] as? String == "APPL",
                          let actual = info["CFBundleIdentifier"] as? String else { return false }
                    return actual.caseInsensitiveCompare(id) == .orderedSame
                }) { matches.insert(id) }
            }
            return matches
        }
        let installed = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return empty }
        return SoftwareSnapshot(activity: activity(), installedBundleIDs: installed)
    }

    private func choose(_ profile: ClientProfile?) {
        guard !choosing, let url = picker(profile) else { return }
        choosing = true
        Task {
            defer { choosing = false }
            do { _ = try await register(url, profile: profile) }
            catch {
                let alert = NSAlert()
                alert.messageText = "Application was not added"
                alert.informativeText = (error as? ClientError)?.localizedDescription ?? "Choose a signed application."
                alert.runModal()
            }
        }
    }

    private func picker(_ profile: ClientProfile?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose " + (profile?.rawValue ?? "Application")
        panel.message = "Select a signed app installed in Applications. KerbScope will verify its publisher."
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func register(_ url: URL, profile: ClientProfile?) async throws -> ClientPin? {
        let pin = try await ClientApproval.verify(url, profile: profile).pin
        let publisher = pin.identity.team.map { "Signing team " + $0 } ?? "Signed by Apple"
        let message = """
        \(pin.url.path)
        \(pin.identity.bundleID)
        \(publisher)

        Approve only an installation and publisher you trust. KerbScope will remember this choice and verify the signature before launch. Opening the app can change your default ticket for other apps.
        """
        guard confirm("Allow KerbScope to open \(pin.name)?", message, "Remember") else { return nil }
        pins.removeAll { $0.identity.bundleID == pin.identity.bundleID }
        pins.append(pin)
        save(for: pin)
        return pin
    }

    private func forget(_ pin: ClientPin) {
        pins.removeAll { $0 == pin }
        save(for: pin)
    }

    private func save(for pin: ClientPin) {
        defaults.set(try? JSONEncoder().encode(pins), forKey: storageKey)
        if pin.identity == ClientProfile.sapGUI.identity { defaults.removeObject(forKey: legacyKey) }
    }

    private func confirm(_ title: String, _ message: String, _ proceed: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: proceed)
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
