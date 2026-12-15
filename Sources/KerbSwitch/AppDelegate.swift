import AppKit
import KerbSwitchCore
import ServiceManagement

private enum Pref {
    static let preferredRealm = "preferredRealm"
    static let autoSwitch = "autoSwitch"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var lastError: String?
    private var lastAutoSwitch: (Date, String)?
    private let defaults = UserDefaults.standard

    private var preferredRealm: String? {
        get { defaults.string(forKey: Pref.preferredRealm) }
        set { defaults.set(newValue, forKey: Pref.preferredRealm) }
    }

    private var autoSwitch: Bool {
        get { defaults.bool(forKey: Pref.autoSwitch) }
        set { defaults.set(newValue, forKey: Pref.autoSwitch); scheduleTimer() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemChanged), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemChanged), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        scheduleTimer()
        tick()
    }

    // MARK: - Periodic check

    private func scheduleTimer() {
        timer?.invalidate()
        // Poll often enough to catch ticket renewals that reset the default.
        timer = Timer.scheduledTimer(withTimeInterval: autoSwitch ? 30 : 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    @objc private func systemChanged() {
        // Tickets are often re-fetched shortly after wake / unlock.
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.tick() }
    }

    private func tick() {
        if autoSwitch, let realm = preferredRealm {
            do {
                if let c = try Kerberos.ensureDefault(realm: realm) {
                    lastAutoSwitch = (Date(), c.principal)
                }
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
        updateIcon()
    }

    private func currentCredentials() -> [Credential] {
        do {
            let c = try Kerberos.list()
            return c
        } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    private func updateIcon() {
        let creds = currentCredentials()
        let def = creds.first(where: \.isDefault)
        let symbol: String
        var tooltip: String
        if creds.isEmpty {
            symbol = "key.slash"
            tooltip = "No Kerberos tickets"
        } else if let realm = preferredRealm,
                  creds.contains(where: { $0.realm.caseInsensitiveCompare(realm) == .orderedSame && !$0.isExpired }),
                  def?.realm.caseInsensitiveCompare(realm) != .orderedSame {
            symbol = "exclamationmark.triangle"
            tooltip = "Default is not \(realm)"
        } else {
            symbol = "key.fill"
            tooltip = "Default: \(def?.principal ?? "none")"
        }
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
            b.image?.isTemplate = true
            b.toolTip = "KerbSwitch\n" + tooltip
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let creds = currentCredentials()
        updateIcon()

        menu.addItem(header("Kerberos credentials"))
        if creds.isEmpty {
            menu.addItem(disabled("No tickets found"))
        }
        let timeFmt = DateFormatter()
        timeFmt.dateStyle = .none
        timeFmt.timeStyle = .short
        for c in creds {
            let item = NSMenuItem(title: c.principal, action: #selector(selectCredential(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.cacheName
            item.state = c.isDefault ? .on : .off
            var detail = c.isExpired ? "expired" : (c.expires.map { "expires \(timeFmt.string(from: $0))" } ?? "")
            if c.isDefault { detail += detail.isEmpty ? "default" : ", default" }
            if #available(macOS 14.4, *) {
                item.subtitle = detail
            } else {
                item.title = "\(c.principal)   (\(detail))"
            }
            item.toolTip = "Cache \(c.cacheName)\nClick to make this the default credential."
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let realmItem = NSMenuItem(title: "Preferred realm: \(preferredRealm ?? "none")", action: nil, keyEquivalent: "")
        let realmMenu = NSMenu()
        let none = NSMenuItem(title: "None", action: #selector(choosePreferredRealm(_:)), keyEquivalent: "")
        none.target = self
        none.state = preferredRealm == nil ? .on : .off
        realmMenu.addItem(none)
        var realms = Array(Set(creds.map(\.realm))).sorted()
        if let p = preferredRealm, !realms.contains(p) { realms.append(p) }
        for r in realms {
            let it = NSMenuItem(title: r, action: #selector(choosePreferredRealm(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = r
            it.state = r == preferredRealm ? .on : .off
            realmMenu.addItem(it)
        }
        realmItem.submenu = realmMenu
        menu.addItem(realmItem)

        let auto = NSMenuItem(title: "Keep preferred realm as default", action: #selector(toggleAuto), keyEquivalent: "")
        auto.target = self
        auto.state = autoSwitch ? .on : .off
        auto.isEnabled = preferredRealm != nil
        auto.toolTip = "Re-applies the preferred realm whenever macOS resets the default (login, wake, ticket renewal)."
        menu.addItem(auto)

        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        if let (date, who) = lastAutoSwitch {
            menu.addItem(disabled("Last auto-switch: \(timeFmt.string(from: date)) to \(who)"))
        }
        if let err = lastError {
            menu.addItem(disabled("Error: \(err)"))
        }

        menu.addItem(.separator())
        menu.addItem(action("Open Ticket Viewer", #selector(openTicketViewer)))
        menu.addItem(action("About KerbSwitch", #selector(about)))
        menu.addItem(action("Quit", #selector(quit), key: "q"))
    }

    private func header(_ t: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: t) }
        return disabled(t)
    }

    private func disabled(_ t: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func action(_ t: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    // MARK: - Actions

    @objc private func selectCredential(_ sender: NSMenuItem) {
        guard let cache = sender.representedObject as? String,
              let c = currentCredentials().first(where: { $0.cacheName == cache }) else { return }
        do {
            try Kerberos.setDefault(c)
            // Remember the choice so "Keep preferred realm as default" can re-apply it.
            preferredRealm = c.realm
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            showError(error)
        }
        updateIcon()
    }

    @objc private func choosePreferredRealm(_ sender: NSMenuItem) {
        preferredRealm = sender.representedObject as? String
        if preferredRealm == nil { autoSwitch = false }
        tick()
    }

    @objc private func toggleAuto() {
        autoSwitch.toggle()
        tick()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showError(error)
        }
    }

    @objc private func openTicketViewer() {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/Ticket Viewer.app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    @objc private func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Choose which Kerberos ticket is the default on macOS, and keep it that way."),
        ])
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(error: error)
        a.runModal()
    }
}
