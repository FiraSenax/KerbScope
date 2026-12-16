import AppKit
import KerbSwitchCore
import ServiceManagement

private enum Pref {
    static let preferredRealm = "preferredRealm"
    static let autoSwitch = "autoSwitch"
    static let temporary = "temporarySwitch"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var lastError: String?
    private var lastAutoSwitch: (Date, String)?
    private let defaults = UserDefaults.standard
    private let notifications = AppNotifications()
    private var events = SwitchEvents()
    private lazy var settings = SettingsWindow(notifications: notifications) { [weak self] in
        self?.tick()
    }
    private lazy var sapGUI = SAPGUI(defaults: defaults)
    private var returnWarning: String?

    private var temporary: TemporarySwitch? {
        get {
            guard let data = defaults.data(forKey: Pref.temporary) else { return nil }
            return try? JSONDecoder().decode(TemporarySwitch.self, from: data)
        }
        set {
            if let value = newValue {
                defaults.set(try? JSONEncoder().encode(value), forKey: Pref.temporary)
            } else {
                defaults.removeObject(forKey: Pref.temporary)
            }
        }
    }

    private var preferredRealm: String? {
        get { defaults.string(forKey: Pref.preferredRealm) }
        set { defaults.set(newValue, forKey: Pref.preferredRealm) }
    }

    private var autoSwitch: Bool {
        get { defaults.bool(forKey: Pref.autoSwitch) }
        set { defaults.set(newValue, forKey: Pref.autoSwitch) }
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

        tick()
    }

    // MARK: - Periodic check

    private func scheduleTimer() {
        timer?.invalidate()
        let current = temporary
        let monitoring = notifications.isEnabled(.expiry) || notifications.isEnabled(.entraDefault)
        let interval: TimeInterval = autoSwitch || current != nil || monitoring ? 30 : 120
        // Use the deadline itself for the final tick, even during menu tracking.
        let remaining = current?.expiresAt.timeIntervalSinceNow ?? interval
        let next = Timer(timeInterval: remaining > 0 ? min(interval, remaining) : interval,
                         repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    @objc private func systemChanged() {
        // Tickets are often re-fetched shortly after wake / unlock.
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.tick() }
    }

    private func tick() { _ = refresh() }

    private func notify(_ event: NotificationKind?) {
        if let event { notifications.post(event) }
    }

    private func plan(for credentials: [Credential], at now: Date) -> SwitchPlan {
        SwitchPlan.evaluate(credentials, preferredRealm: preferredRealm, autoSwitch: autoSwitch,
                            temporary: temporary, now: now)
    }

    /// Keep a single snapshot for the icon, notification and open menu.
    private func refresh(endTemporary: Bool = false, intentional: Bool = false) -> [Credential] {
        var credentials: [Credential] = []
        let hadTemporary = temporary != nil
        var failed = false
        defer {
            if hadTemporary && temporary == nil { notify(.temporaryEnded) }
            notify(events.automaticCheck(failed: failed && notifications.isEnabled(.automaticFailure)))
            notifications.update(credentials.first(where: \.isDefault))
            updateIcon(credentials)
            scheduleTimer()
        }
        do {
            credentials = try Kerberos.list()
            notify(events.observe(credentials, intentional: intentional))
            let now = Date()
            var target: Credential?
            var decision = plan(for: credentials, at: now)
            if let current = temporary,
               endTemporary || current.expiresAt <= now || decision == .temporaryUnavailable {
                // In manual mode restore the original ticket once, without changing preferences.
                if !autoSwitch {
                    target = current.previousDefault(in: credentials, at: now)
                    if target == nil && credentials.contains(where: { $0.isDefault && $0.cacheName == current.cacheName }) {
                        returnWarning = "The original ticket is unavailable. Choose a valid ticket."
                        failed = true
                    }
                }
                // Save an early return as due, so a failed manual restore can be retried.
                if target != nil {
                    temporary = TemporarySwitch(cacheName: current.cacheName, expiresAt: now,
                                                returnCacheName: current.returnCacheName)
                } else {
                    temporary = nil
                }
                decision = plan(for: credentials, at: now)
            }
            switch decision {
            case .switchToPreferred(let c), .switchToTemporary(let c): target = c
            case .preferredMissing, .preferredExpired, .preferredAmbiguous, .noTickets:
                failed = autoSwitch && preferredRealm != nil
            default: break
            }
            if let target {
                try Kerberos.setDefault(target)
                credentials = try Kerberos.list()
                notify(events.observe(credentials, intentional: true))
                guard target.isConfirmedDefault(in: credentials, at: Date()) else {
                    lastError = "Automatic switch could not be verified. Check your tickets."
                    failed = true
                    return credentials
                }
                if decision == .idle { temporary = nil }
                lastAutoSwitch = (now, target.principal)
                returnWarning = nil
                if case .switchToPreferred = decision, !intentional {
                    notify(SwitchEvents.preferredSwitch(realm: target.realm))
                }
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            failed = autoSwitch || hadTemporary
        }
        return credentials
    }

    private func updateIcon(_ creds: [Credential]) {
        let def = creds.first(where: \.isDefault)
        let icon: MenuBarIcon
        let tooltip: String
        if let lastError {
            icon = .realmMismatch
            tooltip = lastError
        } else if creds.isEmpty {
            icon = .noTickets
            tooltip = "No Kerberos tickets"
        } else if let current = temporary, current.cacheName == def?.cacheName {
            icon = .ready
            tooltip = "Temporary until " + current.expiresAt.formatted(date: .omitted, time: .shortened)
        } else if let realm = preferredRealm,
                  creds.contains(where: { $0.realm.caseInsensitiveCompare(realm) == .orderedSame && $0.isValid(at: Date()) }),
                  def?.realm.caseInsensitiveCompare(realm) != .orderedSame {
            icon = .realmMismatch
            tooltip = "Default is not \(realm)"
        } else {
            icon = .ready
            tooltip = "Default: \(def?.principal ?? "none")"
        }
        if let b = statusItem.button {
            b.image = icon.image
            b.setAccessibilityLabel("KerbSwitch, " + tooltip)
            b.toolTip = "KerbSwitch\n" + tooltip
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let creds = refresh()
        let now = Date()

        menu.addItem(header("Kerberos credentials"))
        if creds.isEmpty {
            menu.addItem(disabled(lastError == nil ? "No tickets found" : "Cannot read tickets"))
        }
        let timeFmt = DateFormatter()
        timeFmt.dateStyle = .none
        timeFmt.timeStyle = .short
        for c in creds {
            let item = NSMenuItem(title: c.principal, action: #selector(selectCredential(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.cacheName
            item.state = c.isDefault ? .on : .off
            item.isEnabled = c.isValid(at: now)
            var detail = !item.isEnabled ? "expired" : (c.expires.map { "expires \(timeFmt.string(from: $0))" } ?? "")
            if c.isDefault { detail += detail.isEmpty ? "default" : ", default" }
            if #available(macOS 14.4, *) {
                item.subtitle = detail
            } else if !detail.isEmpty {
                item.title = "\(c.principal)   (\(detail))"
            }
            item.toolTip = item.isEnabled ? "Click to make this the default credential."
                                         : "Renew this ticket before selecting it."
            menu.addItem(item)
        }

        menu.addItem(.separator())

        if let current = temporary {
            menu.addItem(disabled("Temporary until \(timeFmt.string(from: current.expiresAt))"))
            menu.addItem(action("Return Now", #selector(returnNow)))
        } else {
            menu.addItem(temporaryMenu(creds, now: now))
        }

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
        realmItem.isEnabled = temporary == nil
        menu.addItem(realmItem)

        let auto = NSMenuItem(title: "Keep preferred realm as default", action: #selector(toggleAuto), keyEquivalent: "")
        auto.target = self
        auto.state = autoSwitch ? .on : .off
        auto.isEnabled = preferredRealm != nil && temporary == nil
        auto.toolTip = "Re-applies the preferred realm whenever macOS resets the default (login, wake, ticket renewal)."
        menu.addItem(auto)

        menu.addItem(statusMenu(creds, now: now, timeFmt: timeFmt))
        menu.addItem(.separator())
        menu.addItem(action("Settings…", #selector(showSettings), key: ","))
        let alerts = action("Warn 10 minutes before expiry", #selector(toggleNotifications))
        alerts.state = notifications.isEnabled(.expiry) ? .on : .off
        menu.addItem(alerts)
        if let message = notifications.statusMessage { menu.addItem(disabled(message)) }

        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(sapMenu())
        menu.addItem(action("Open Ticket Viewer", #selector(openTicketViewer)))
        menu.addItem(action("About KerbSwitch", #selector(about)))
        menu.addItem(action("Quit", #selector(quit), key: "q"))
    }

    private func sapMenu() -> NSMenuItem {
        let root = NSMenuItem(title: "SAP GUI", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.addItem(disabled(preferredRealm.map { "Preferred realm: \($0)" } ?? "Choose a preferred realm first."))
        let launch = action("Open SAP GUI", #selector(openSAPGUI))
        launch.toolTip = "Check your preferred ticket and make it the default before opening SAP GUI."
        menu.addItem(launch)
        menu.addItem(.separator())
        let choose = action("Choose SAP GUI…", #selector(chooseSAPGUI))
        if let app = sapGUI.selected {
            choose.toolTip = app.path
            if #available(macOS 14.4, *) { choose.subtitle = app.deletingPathExtension().lastPathComponent }
        }
        menu.addItem(choose)
        root.submenu = menu
        return root
    }

    private func temporaryMenu(_ credentials: [Credential], now: Date) -> NSMenuItem {
        let root = NSMenuItem(title: "Switch Temporarily", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        let valid = credentials.filter { $0.isValid(at: now) }
        if !autoSwitch && !valid.contains(where: \.isDefault) {
            choices.addItem(disabled("Select a valid default ticket first."))
        } else {
            for c in valid where !c.isDefault {
                let ticket = NSMenuItem(title: c.principal, action: nil, keyEquivalent: "")
                let durations = NSMenu()
                for minutes in [15, 30, 60] {
                    let item = action("For \(minutes) minutes", #selector(switchTemporarily(_:)))
                    item.tag = minutes
                    item.representedObject = c.cacheName
                    durations.addItem(item)
                }
                ticket.submenu = durations
                choices.addItem(ticket)
            }
            if choices.items.isEmpty { choices.addItem(disabled("No other valid ticket available.")) }
        }
        root.submenu = choices
        return root
    }

    private func statusMenu(_ creds: [Credential], now: Date, timeFmt: DateFormatter) -> NSMenuItem {
        let root = NSMenuItem(title: "Switching Status", action: nil, keyEquivalent: "")
        let status = NSMenu()
        let message: String
        switch plan(for: creds, at: now) {
        case .noTickets: message = "No tickets. Sign in or renew a ticket in Ticket Viewer."
        case .idle:
            if !creds.contains(where: { $0.isValid(at: now) }) {
                message = "All tickets expired. Renew a ticket in Ticket Viewer."
            } else {
                message = preferredRealm == nil ? "Choose a preferred realm to enable automatic switching."
                                                : "Automatic switching is off."
            }
        case .preferredMissing: message = "No ticket for the preferred realm. Sign in to that realm."
        case .preferredExpired: message = "Preferred tickets expired. Renew one in Ticket Viewer."
        case .preferredAmbiguous: message = "Several tickets match the preferred realm. Choose one in the menu."
        case .preferredActive: message = "A valid ticket for the preferred realm is the default."
        case .switchToPreferred: message = "Waiting to restore the preferred realm."
        case .temporaryActive:
            message = autoSwitch ? "Temporary switch. The preferred realm will resume automatically."
                                 : "Temporary switch. The previous ticket will be restored if valid."
        case .switchToTemporary: message = "Waiting to restore the temporary ticket."
        case .temporaryUnavailable: message = "The temporary ticket is unavailable."
        }
        if let lastError { status.addItem(disabled("Error: \(lastError)")) }
        if lastError == nil || !creds.isEmpty { status.addItem(disabled(message)) }
        if let returnWarning { status.addItem(disabled(returnWarning)) }
        if let (date, who) = lastAutoSwitch {
            status.addItem(disabled("Last auto-switch: \(timeFmt.string(from: date)) to \(who)"))
        }
        status.addItem(.separator())
        status.addItem(action("Check Again", #selector(checkAgain)))
        root.submenu = status
        return root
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
        select(sender, minutes: nil)
    }

    @objc private func switchTemporarily(_ sender: NSMenuItem) {
        select(sender, minutes: sender.tag)
    }

    private func select(_ sender: NSMenuItem, minutes: Int?) {
        guard let cache = sender.representedObject as? String else { return }
        do {
            let creds = try Kerberos.list()
            let now = Date()
            let previous = creds.first(where: { $0.isDefault && $0.isValid(at: now) })
            guard let c = creds.first(where: { $0.cacheName == cache && $0.isValid(at: now) }),
                  minutes == nil || autoSwitch || previous != nil else {
                tick()
                return
            }
            try Kerberos.setDefault(c)
            if let minutes {
                let deadline = now.addingTimeInterval(TimeInterval(minutes * 60))
                temporary = TemporarySwitch(cacheName: cache, expiresAt: min(deadline, c.expires ?? deadline),
                                            returnCacheName: previous?.cacheName)
            } else {
                if temporary != nil { notify(.temporaryEnded) }
                temporary = nil
                preferredRealm = c.realm
            }
            returnWarning = nil
            let updated = refresh(intentional: true)
            if minutes == nil, !c.isDefault, c.isConfirmedDefault(in: updated, at: Date()) {
                notify(SwitchEvents.preferredSwitch(realm: c.realm))
            }
        } catch {
            lastError = error.localizedDescription
            showError(error)
        }
    }

    @objc private func returnNow() { _ = refresh(endTemporary: true) }
    @objc private func checkAgain() { tick() }
    @objc private func showSettings() { settings.show() }

    @objc private func toggleNotifications() {
        notifications.setEnabled(!notifications.isEnabled(.expiry), for: .expiry)
        tick()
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

    @objc private func chooseSAPGUI() { sapGUI.choose() }

    @objc private func openSAPGUI() {
        do {
            guard preferredRealm != nil else { throw SAPLaunch.Issue.noRealm }
            guard let url = sapGUI.selected ?? sapGUI.choose(), SAPGUI.confirmIfRunning(url) else { return }
            // Read fresh tickets after the picker and any cache warning. The menu may be stale.
            let switched = try SAPLaunch.prepare(preferredRealm: preferredRealm, temporary: temporary,
                                                 list: Kerberos.list, setDefault: Kerberos.setDefault)
            openApplication(url)
            if switched {
                notify(SwitchEvents.preferredSwitch(realm: preferredRealm))
                _ = refresh(intentional: true)
            }
        } catch let issue as SAPLaunch.Issue {
            notify(.sapBlocked)
            showSAPIssue(issue)
        } catch {
            notify(.sapBlocked)
            showError(error)
        }
    }

    private func showSAPIssue(_ issue: SAPLaunch.Issue) {
        let alert = NSAlert()
        alert.messageText = "SAP GUI was not opened"
        let realm = preferredRealm ?? "your preferred realm"
        switch issue {
        case .noRealm:
            alert.informativeText = "In KerbSwitch, choose the preferred realm used by your SAP system."
        case .temporaryConflict:
            alert.informativeText = "A temporary switch is active. Choose Return Now or wait for it to end."
        case .missing:
            alert.informativeText = "No ticket for \(realm). Sign in or connect to your work network, then try again."
        case .expired:
            alert.informativeText = "Your tickets for \(realm) have expired. Renew a ticket and try again."
        case .ambiguous:
            alert.informativeText = "Several tickets match \(realm). Choose the right account in KerbSwitch first."
        case .notConfirmed:
            alert.informativeText = "The selected ticket could not be verified as the default. Check your tickets and try again."
        }
        alert.addButton(withTitle: "OK")
        if issue == .missing || issue == .expired { alert.addButton(withTitle: "Open Ticket Viewer") }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { openTicketViewer() }
    }

    @objc private func openTicketViewer() {
        openApplication(URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Ticket Viewer.app"))
    }

    private func openApplication(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.showError(error) } }
        }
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
