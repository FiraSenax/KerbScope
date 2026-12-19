import AppKit
import Combine
import KerbScopeCore
import ServiceManagement

private enum Pref {
    static let preferredRealm = "preferredRealm"
    static let autoSwitch = "autoSwitch"
    static let temporary = "temporarySwitch"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    nonisolated static let readOnlyKey = "readOnlyDiagnostics"
    private let startReadOnly: Bool
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var followUp: Task<Void, Never>?
    private var pending: [ObservationSource] = []
    private var network: NetworkChanges?
    private var managementObservation: AnyCancellable?
    private var updateItemObservation: AnyCancellable?
    private var credentials: [Credential]?
    private var lastError: String?
    private var lastAutoSwitch: Date?
    private var returnWarning: String?
    private let notifications = AppNotifications()
    private let updates = AppUpdates()
    private var events = SwitchEvents()
    private let diagnostics = DiagnosticModel()
    private lazy var shortcut = ProblemShortcut { [weak self] in self?.diagnostics.mark() }
    private lazy var applications = ApplicationCatalog(defaults: defaults)
    private lazy var diagnosticWindow = DiagnosticWindow(model: diagnostics,
        capture: { [weak self] in self?.checkAgain() },
        resume: { [weak self] in self?.resumeSwitching() })
    private lazy var platformSSO = PlatformSSOWindow()
    private lazy var aboutPanel = AppPanel(title: "About KerbScope", content: AboutView())
    private lazy var settings = SettingsWindow(notifications: notifications, updates: updates) { [weak self] in
        self?.request(.observe, source: .check)
    }

    init(startReadOnly: Bool = false) {
        self.startReadOnly = startReadOnly
        super.init()
    }

    private var readOnly: Bool {
        get { defaults.bool(forKey: Self.readOnlyKey) }
        set { defaults.set(newValue, forKey: Self.readOnlyKey) }
    }

    private var canSwitch: Bool { !diagnostics.busy && !readOnly && !ManagedPolicy.current.readOnly && !updates.relaunching }

    private var session: TicketSession {
        TicketSession(preferred: defaults.string(forKey: Pref.preferredRealm),
                      automatic: defaults.bool(forKey: Pref.autoSwitch),
                      temporary: temporary, readOnly: readOnly, management: .current)
    }

    private var temporary: TemporarySwitch? {
        get {
            guard ManagedPolicy.current.preferredRealm == nil else { return nil }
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
        get { ManagedPolicy.current.preferredRealm ?? defaults.string(forKey: Pref.preferredRealm) }
        set {
            guard ManagedPolicy.current.preferredRealm == nil else { return }
            defaults.set(newValue, forKey: Pref.preferredRealm)
        }
    }

    private var autoSwitch: Bool {
        get { ManagedPolicy.current.automatic ?? defaults.bool(forKey: Pref.autoSwitch) }
        set {
            guard ManagedPolicy.current.automatic == nil else { return }
            defaults.set(newValue, forKey: Pref.autoSwitch)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if startReadOnly { readOnly = true }
        diagnostics.policy = { [weak self] in self?.session ?? TicketSession() }
        diagnostics.capture = { [weak self] in self?.request(.observe, source: .check) }
        if readOnly { diagnostics.hotKeyActive = shortcut.enable() }
        notifications.monitorPlatformSSO()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updates.prepare { [weak self] in self?.updateIcon() }
        managementObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.diagnostics.managed != ManagedPolicy.current else { return }
                    self.request(.observe, source: .check)
                }
            }
        updateIcon()

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(systemChanged(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(systemChanged(_:)), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionEnding(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionEnding(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(clientChanged(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(clientChanged(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        network = NetworkChanges { [weak self] source in self?.environmentChanged(source) }
        diagnostics.monitoringNetwork = network?.active == true
        request(.maintain, source: .start)
        if startReadOnly { diagnosticWindow.show() }
    }

    // MARK: - Observations and explicit changes

    func applicationWillTerminate(_ notification: Notification) {
        cancelFollowUp()
        notifications.monitorPlatformSSO(suspended: true)
        shortcut.disable()
        diagnostics.invalidateChecks()
    }

    @objc private func sessionEnding(_ note: Notification) {
        cancelFollowUp()
        notifications.monitorPlatformSSO(suspended: true)
        diagnostics.invalidateChecks()
        let event: DiagnosticTimeline.Event = note.name == NSWorkspace.willSleepNotification ? .sleep : .inactive
        diagnostics.timeline.note(event, session: session, at: Date(), running: diagnostics.clients.count)
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let current = temporary
        let monitoring = notifications.isEnabled(.expiry) || notifications.isEnabled(.entraDefault)
        let interval = ManagedPolicy.current.pollInterval(paused: readOnly, active: autoSwitch || current != nil || monitoring)
        let remaining = readOnly ? interval : current?.expiresAt.timeIntervalSinceNow ?? interval
        let next = Timer(timeInterval: remaining > 0 ? min(interval, remaining) : interval,
                         repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.request(.maintain, source: .poll) }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    @objc private func systemChanged(_ note: Notification) {
        notifications.monitorPlatformSSO()
        environmentChanged(note.name == NSWorkspace.didWakeNotification ? .wake : .unlock)
    }

    @objc private func clientChanged(_ note: Notification) {
        guard readOnly, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              applications.recognizes(app) else { return }
        let started = note.name == NSWorkspace.didLaunchApplicationNotification
        request(.observe, source: started ? .clientStart : .clientEnd)
    }

    private func cancelFollowUp() {
        followUp?.cancel()
        followUp = nil
        pending.removeAll { $0 == .followUp }
    }

    private func environmentChanged(_ source: ObservationSource) {
        cancelFollowUp()
        diagnostics.timeline.noteEnvironment(source, session: session, at: Date())
        diagnostics.invalidateChecks()
        request(.maintain, source: source)
        // Allow network-driven renewals to settle. A follow-up never initiates a switch.
        followUp = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.request(.observe, source: .followUp)
        }
    }

    private func refreshPolicy() {
        let current = ManagedPolicy.current
        diagnostics.updatePolicy(current)
        notifications.refreshManagement(current)
        updates.refreshManagement()
    }

    private func notify(_ event: NotificationKind?) {
        if let event { notifications.post(event) }
    }

    /// Keep a single operation in flight, including file pickers and launch verification.
    /// Only environmental observations can queue. Never replay a stale user action.
    private func request(_ action: TicketSession.Request, source: ObservationSource) {
        guard !updates.relaunching else { return }
        refreshPolicy()
        if diagnostics.busy {
            if action == .maintain || action == .observe, !pending.contains(source) { pending.append(source) }
            return
        }
        diagnostics.busy = true
        updates.setActivity(readOnly: readOnly, busy: true)
        Task {
            defer { finish() }
            let result = await perform(action, source: source)
            if let issue = result.issue, action != .maintain && action != .observe {
                present("Ticket selection failed", issue.localizedDescription)
            }
        }
    }

    private func finish() {
        diagnostics.busy = false
        if pending.isEmpty {
            scheduleTimer()
            updates.setActivity(readOnly: readOnly, busy: false)
        } else {
            let source = pending.removeFirst()
            let mayMaintain: Set<ObservationSource> = [.poll, .wake, .unlock, .network, .vpn]
            request(mayMaintain.contains(source) ? .maintain : .observe, source: source)
        }
    }

    @discardableResult
    private func perform(_ action: TicketSession.Request, source: ObservationSource,
                         launchBundleID: String? = nil) async -> TicketSession.Result {
        let managed = ManagedPolicy.current
        let policy = session
        let startedAt = Date()
        let result = await Task.detached(priority: .userInitiated) {
            policy.run(action, launchBundleID: launchBundleID, setDefault: { target in
                guard ManagedPolicy.current == managed else { throw KerberosError.managed }
                try Kerberos.setDefault(target)
            })
        }.value
        guard ManagedPolicy.current == managed else {
            refreshPolicy()
            credentials = nil
            lastError = "Management settings changed. Check tickets again."
            updateIcon()
            if !pending.contains(.check) { pending.append(.check) }
            return result
        }
        diagnostics.clients = applications.runningClients()
        let inconsistent = result.issue == .kerberos(.invalidSnapshot)
        diagnostics.record(source, tickets: result.before, previous: credentials, session: policy,
                           at: Date(), inconsistent: inconsistent && result.before == nil, startedAt: startedAt)
        if let before = result.before { notify(events.observe(before)) }
        if result.session.temporary != policy.temporary {
            temporary = result.session.temporary
            if temporary == nil { notify(.temporaryEnded) }
        }
        if result.session.preferred != policy.preferred { preferredRealm = result.session.preferred }
        credentials = result.current
        if result.attempted {
            let event: ObservationSource = result.confirmedSwitch ? (action == .maintain ? .automatic : .verified) : .failed
            diagnostics.record(event, tickets: credentials, previous: result.before, session: result.session,
                               at: Date(), inconsistent: inconsistent)
            if let credentials { _ = events.observe(credentials, intentional: true) }
        }
        lastError = result.issue?.localizedDescription
        if result.issue == .previousUnavailable { returnWarning = lastError }
        if result.confirmedSwitch, let selected = result.current?.first(where: \.isDefault) {
            returnWarning = nil
            if action == .maintain { lastAutoSwitch = Date() }
            let manualRestore = policy.temporary != nil && !policy.automatic && (action == .maintain || action == .endTemporary)
            if !manualRestore, selected.realm.caseInsensitiveCompare(result.session.preferred ?? "") == .orderedSame,
               result.session.temporary == nil {
                notify(SwitchEvents.preferredSwitch(realm: selected.realm))
            }
        }
        if !managed.readOnly, !policy.readOnly, action == .maintain || action == .endTemporary {
            var failed = result.issue != nil && (policy.automatic || policy.temporary != nil)
            if let credentials, policy.automatic, policy.preferred != nil {
                switch result.session.plan(credentials, at: Date()) {
                case .preferredMissing, .preferredExpired, .preferredAmbiguous, .noTickets: failed = true
                default: break
                }
            }
            notify(events.automaticCheck(failed: failed && notifications.isEnabled(.automaticFailure)))
        }
        notifications.update(credentials?.first(where: \.isDefault))
        updateIcon()
        return result
    }

    private func updateIcon() {
        let icon: MenuBarIcon
        let tooltip: String
        if let lastError {
            icon = .realmMismatch
            tooltip = lastError
        } else if let credentials {
            let snapshot = DiagnosticSnapshot(tickets: credentials, preferred: preferredRealm, at: Date())
            let isTemporary = temporary?.cacheName != nil && temporary?.cacheName == credentials.first(where: \.isDefault)?.cacheName
            if credentials.isEmpty { icon = .noTickets }
            else if snapshot.lifetime == .expired || snapshot.identity == .none { icon = .realmMismatch }
            else if isTemporary || snapshot.finding == .ready || snapshot.finding == .noPreference { icon = .ready }
            else { icon = .realmMismatch }
            tooltip = isTemporary ? "Temporary selection · " + snapshot.headline : snapshot.headline
        } else {
            icon = .noTickets
            tooltip = "Checking tickets…"
        }
        if let button = statusItem.button {
            button.image = icon.image
            let status = "KerbScope" + (readOnly ? " · Read-only" : "") + "\n" + tooltip
            button.imagePosition = updates.hasReminder ? .imageLeading : .imageOnly
            button.title = updates.hasReminder ? " ↑" : ""
            let label = updates.hasReminder ? status + "\nUpdate available" : status
            button.setAccessibilityLabel(label)
            button.toolTip = label
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Rendering uses the last completed observation and cannot trigger maintenance.
        menu.removeAllItems()
        let managed = ManagedPolicy.current
        if diagnostics.managed != managed { request(.observe, source: .check) }
        let creds = credentials ?? []
        let now = Date()
        let inspect = action(readOnly ? "Show Read-Only Diagnostics…" : "Start Read-Only Diagnostics…",
                             #selector(showDiagnostics), key: "d")
        inspect.isEnabled = !diagnostics.busy || readOnly
        inspect.toolTip = "Pause all switching and inspect the local timeline."
        menu.addItem(inspect)
        if readOnly {
            let marker = action("Mark Problem", #selector(markProblem))
            marker.toolTip = diagnostics.hotKeyActive ? "Mark this moment from any app with ⌃⌥⌘M." : "Mark this moment in the timeline."
            menu.addItem(marker)
            let resume = action(managed.readOnly ? "End Diagnostics…" : "Resume Switching…", #selector(resumeSwitching))
            resume.isEnabled = !diagnostics.busy && !diagnostics.checking && !diagnostics.sheetOpen
            if managed.readOnly { resume.toolTip = "Your organization requires read-only mode." }
            menu.addItem(resume)
        }
        let sso = action("Platform SSO Status…", #selector(showPlatformSSO))
        sso.isEnabled = !updates.relaunching
        sso.toolTip = "Read the local macOS status without changing tickets or interrupting diagnostics."
        menu.addItem(sso)
        let check = action("Check Again", #selector(checkAgain), key: "r")
        check.isEnabled = !diagnostics.busy
        menu.addItem(check)
        if diagnostics.busy { menu.addItem(disabled("Check in progress…")) }
        else if let time = diagnostics.lastSample {
            menu.addItem(disabled("Last checked " + time.formatted(date: .omitted, time: .standard)))
        }
        menu.addItem(.separator())
        menu.addItem(header("Kerberos credentials"))
        if creds.isEmpty {
            menu.addItem(disabled(credentials == nil ? (lastError ?? "Waiting for a snapshot…") : "No tickets found"))
        }
        let timeFmt = DateFormatter()
        timeFmt.dateStyle = .none
        timeFmt.timeStyle = .short
        for c in creds {
            let item = NSMenuItem(title: c.principal, action: #selector(selectCredential(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c
            item.state = c.isDefault ? .on : .off
            item.isEnabled = canSwitch && managed.permitsSelection(in: c.realm) && c.isValid(at: now)
            var detail = !c.isValid(at: now) ? "expired" : (c.expires.map { "expires \(timeFmt.string(from: $0))" } ?? "")
            if c.isDefault { detail += detail.isEmpty ? "default" : ", default" }
            if #available(macOS 14.4, *) {
                item.subtitle = detail
            } else if !detail.isEmpty {
                item.title = "\(c.principal)   (\(detail))"
            }
            item.toolTip = !canSwitch ? "Switching paused." : !managed.permitsSelection(in: c.realm)
                ? "Your organization manages the preferred realm." : item.isEnabled ? "Click to make this the default credential."
                                         : "Sign in again before selecting this ticket."
            menu.addItem(item)
        }

        let renew = action("Renew Default Ticket…", #selector(renewDefaultTicket(_:)))
        renew.isEnabled = false
        if let active = creds.first(where: \.isDefault) {
            renew.representedObject = active
            if !managed.permitsRenewal(in: active.realm) {
                renew.toolTip = "Managed settings prevent renewal."
            } else if readOnly {
                renew.toolTip = "Renewal is paused during read-only diagnostics."
            } else if temporary != nil {
                renew.toolTip = "End the temporary selection before renewing."
            } else if !TicketRenewal.eligible(active, at: now) {
                renew.toolTip = "Requires a valid default ticket in a supported macOS cache. Check Ticket Viewer."
            } else {
                renew.isEnabled = canSwitch
                renew.toolTip = "Check whether the default ticket is renewable and request a longer lifetime."
            }
        } else {
            renew.toolTip = "Select a valid default ticket first."
        }
        menu.addItem(renew)

        menu.addItem(.separator())

        if let current = temporary {
            menu.addItem(disabled("Temporary until \(timeFmt.string(from: current.expiresAt))"))
            let end = action("Return Now", #selector(returnNow))
            end.isEnabled = canSwitch
            menu.addItem(end)
        } else {
            let choices = temporaryMenu(creds, now: now)
            choices.isEnabled = canSwitch && managed.preferredRealm == nil
            menu.addItem(choices)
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
        realmItem.isEnabled = canSwitch && temporary == nil && managed.preferredRealm == nil
        menu.addItem(realmItem)

        let auto = NSMenuItem(title: "Keep preferred realm as default", action: #selector(toggleAuto), keyEquivalent: "")
        auto.target = self
        auto.state = autoSwitch ? .on : .off
        auto.isEnabled = canSwitch && preferredRealm != nil && temporary == nil && managed.automatic == nil
        auto.toolTip = "Re-applies the preferred realm whenever macOS resets the default (login, wake, ticket renewal)."
        menu.addItem(auto)

        menu.addItem(statusMenu(creds, now: now, timeFmt: timeFmt))
        if !managed.keys.isEmpty {
            menu.addItem(disabled(managed.invalid.isEmpty ? "Managed settings · See Settings → Management"
                                                        : "Invalid policy · See Settings → Management"))
        }
        menu.addItem(.separator())
        menu.addItem(action("Settings…", #selector(showSettings), key: ","))
        let alerts = action("Warn \(notifications.warningInterval) before expiry", #selector(toggleNotifications))
        alerts.state = notifications.isEnabled(.expiry) ? .on : .off
        alerts.isEnabled = notifications.permitted
        menu.addItem(alerts)
        if let message = notifications.statusMessage { menu.addItem(disabled(message)) }

        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(applications.menu(enabled: canSwitch, preferredRealm: preferredRealm,
                                      renewalBlockedReason: launchRenewalBlock) {
            [weak self] target, renew in self?.openClient(target, renew: renew)
        })
        menu.addItem(action("Open Ticket Viewer", #selector(openTicketViewer)))
        let update = action("", #selector(checkForUpdates))
        updateItemObservation = updates.bindCheckItem(update)
        menu.addItem(update)
        let aboutItem = action("About KerbScope", #selector(about))
        aboutItem.toolTip = "Version, developer and GitHub repository"
        menu.addItem(aboutItem)
        menu.addItem(action("Quit", #selector(quit), key: "q"))
    }

    func menuDidClose(_ menu: NSMenu) {
        updateItemObservation = nil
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
                    item.representedObject = c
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
        switch session.plan(creds, at: now) {
        case .noTickets: message = "No tickets. Sign in or renew a ticket in Ticket Viewer."
        case .idle:
            if !creds.contains(where: { $0.isValid(at: now) }) {
                message = "All tickets expired. Sign in again in Ticket Viewer."
            } else {
                message = preferredRealm == nil ? "Choose a preferred realm to enable automatic switching."
                                                : "Automatic switching is off."
            }
        case .preferredMissing: message = "No ticket for the preferred realm. Sign in to that realm."
        case .preferredExpired: message = "Preferred tickets expired. Sign in again in Ticket Viewer."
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
        if ManagedPolicy.current.readOnly { status.addItem(disabled("Managed settings prevent switching.")) }
        else if readOnly { status.addItem(disabled("Read-only diagnostics. Switching paused.")) }
        else if lastError == nil, credentials != nil { status.addItem(disabled(message)) }
        if let returnWarning { status.addItem(disabled(returnWarning)) }
        if let date = lastAutoSwitch {
            status.addItem(disabled("Last auto-switch: \(timeFmt.string(from: date))"))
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
        let managed = ManagedPolicy.current
        guard canSwitch, let selected = sender.representedObject as? Credential,
              managed.permitsSelection(in: selected.realm), minutes == nil || managed.preferredRealm == nil else { return }
        request(.select(selected, minutes: minutes), source: minutes == nil ? .select : .temporary)
    }

    @objc private func returnNow() {
        guard canSwitch else { return }
        request(.endTemporary, source: .ended)
    }

    private func confirmRenewal(_ selected: Credential, opening app: String? = nil) -> Bool {
        guard let expiry = selected.expires else { return false }
        let alert = NSAlert()
        alert.messageText = app.map { "Renew the Kerberos ticket and open \($0)?" }
            ?? "Renew the default Kerberos ticket?"
        alert.informativeText = """
        \(selected.principal)
        Expires \(expiry.formatted(date: .abbreviated, time: .shortened))

        macOS will contact the Kerberos server if this ticket is renewable. Cached service tickets may be replaced and apps may need to reconnect.
        """
        if app != nil {
            alert.informativeText += "\n\nThe renewed ticket will be the default for all apps. Existing sign-ins may stay active."
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: app == nil ? "Renew Ticket" : "Renew & Open")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private struct RenewalProblem: LocalizedError {
        let title: String
        let message: String
        var errorDescription: String? { title + ". " + message }
    }

    // Both entry points hold the same operation lock through the final re-read.
    private func renewTicket(_ selected: Credential, policy: ManagedPolicy,
                             launch: TicketSession.LaunchRenewal? = nil) async throws -> Date {
        let outcome = await Task.detached(priority: .userInitiated) {
            TicketRenewal.renew(selected, launch: launch, policy: policy) {
                !UserDefaults.standard.bool(forKey: AppDelegate.readOnlyKey)
            }
        }.value
        let snapshot = await perform(.observe, source: .renewalCheck)
        switch outcome {
        case .renewed(let expiry):
            if policy == ManagedPolicy.current, snapshot.issue == nil,
               let current = credentials, let active = current.first(where: { $0.cacheName == selected.cacheName }),
               active.rawPrincipal == selected.rawPrincipal, active.isDefault == selected.isDefault,
               active.expires == expiry, active.isValid(at: Date()) { return expiry }
            fallthrough
        case .unconfirmed:
            throw RenewalProblem(title: "Renewal unconfirmed", message: "Could not verify a later expiry for the same ticket. Check Ticket Viewer before retrying.")
        case .notRenewable:
            throw RenewalProblem(title: "Ticket is not renewable", message: "Sign in again through your SSO provider or Ticket Viewer.")
        case .unavailable:
            throw RenewalProblem(title: "Ticket unavailable", message: "The selected ticket changed, expired or could not be verified. Check Ticket Viewer.")
        case .blocked:
            throw RenewalProblem(title: "Renewal paused", message: "Check read-only diagnostics and Settings → Management.")
        case .failed:
            throw RenewalProblem(title: "Renewal failed", message: "Check your network and VPN. If the renewal period has ended, sign in again.")
        }
    }

    @objc private func renewDefaultTicket(_ sender: NSMenuItem) {
        let managed = ManagedPolicy.current
        guard canSwitch, temporary == nil,
              let selected = sender.representedObject as? Credential,
              managed.permitsRenewal(in: selected.realm), TicketRenewal.eligible(selected, at: Date()),
              confirmRenewal(selected), canSwitch, temporary == nil, managed == ManagedPolicy.current else { return }
        diagnostics.busy = true
        updates.setActivity(readOnly: readOnly, busy: true)
        Task {
            defer { finish() }
            do {
                let expiry = try await renewTicket(selected, policy: managed)
                present("Ticket renewed", "The default ticket now expires \(expiry.formatted(date: .abbreviated, time: .standard)).")
            } catch let problem as RenewalProblem {
                present(problem.title, problem.message)
            } catch {
                present("Renewal unconfirmed", "Check the current default in Ticket Viewer.")
            }
        }
    }

    @objc private func checkAgain() { request(.observe, source: .check) }
    @objc private func markProblem() { diagnostics.mark() }
    @objc private func showSettings() { settings.show() }
    @objc private func checkForUpdates() { updates.check() }

    @objc private func showPlatformSSO() {
        guard !updates.relaunching else { return }
        diagnostics.activeReview = { [weak platformSSO] in platformSSO?.activeReview }
        platformSSO.show()
    }

    @objc private func showDiagnostics() {
        guard !updates.relaunching, !diagnostics.busy || readOnly else { return }
        if !readOnly { readOnly = true }
        diagnostics.hotKeyActive = shortcut.enable()
        updateIcon()
        diagnosticWindow.show()
        request(.observe, source: .diagnostics)
    }

    @objc private func resumeSwitching() {
        guard readOnly, !diagnostics.busy,
              !diagnostics.checking, !diagnostics.sheetOpen else { return }
        let managed = ManagedPolicy.current
        let alert = NSAlert()
        alert.messageText = managed.readOnly ? "End diagnostics?" : "Resume ticket switching?"
        if managed.readOnly {
            let updateStatus = UpdatePolicy(managed).allowsSparkle
                ? "In-app update checks can resume." : "In-app update checks stay disabled."
            alert.informativeText = "Managed settings keep ticket switching disabled. " + updateStatus
        } else {
            alert.informativeText = "Automatic rules and any pending temporary return will apply immediately. This can change the default ticket for other applications."
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: managed.readOnly ? "End Diagnostics" : "Resume Switching")
        guard alert.runModal() == .alertSecondButtonReturn, !diagnostics.busy, managed == ManagedPolicy.current else { return }
        cancelFollowUp()
        diagnosticWindow.close()
        shortcut.disable()
        diagnostics.hotKeyActive = false
        diagnostics.invalidateChecks()
        diagnostics.removeBaseline()
        readOnly = false
        request(.maintain, source: .resume)
    }

    @objc private func toggleNotifications() {
        notifications.setEnabled(!notifications.isEnabled(.expiry), for: .expiry)
        request(.observe, source: .check)
    }

    @objc private func choosePreferredRealm(_ sender: NSMenuItem) {
        guard canSwitch, temporary == nil, ManagedPolicy.current.preferredRealm == nil else { return }
        preferredRealm = sender.representedObject as? String
        if preferredRealm == nil { autoSwitch = false }
        request(.maintain, source: .preference)
    }

    @objc private func toggleAuto() {
        guard canSwitch, temporary == nil, preferredRealm != nil, ManagedPolicy.current.automatic == nil else { return }
        autoSwitch.toggle()
        request(.maintain, source: .preference)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            present("Login setting unchanged", "Check Login Items in System Settings.")
        }
    }

    private var launchRenewalBlock: String? {
        if !ManagedPolicy.current.allowsTicketRenewal { return "Managed settings prevent ticket renewal." }
        if temporary != nil { return "End the temporary selection before renewing." }
        if preferredRealm == nil { return "Choose a preferred realm first." }
        return nil
    }

    private func prepareLaunchRenewal(_ approval: ClientApproval) async throws -> TicketSession.Request? {
        let managed = ManagedPolicy.current
        let original = session
        let snapshot = await perform(.observe, source: .launch)
        if let issue = snapshot.issue { throw issue }
        guard let tickets = snapshot.current, original == session else { throw TicketSession.Issue.unavailable }
        let plan = try original.renewalPlan(in: tickets, at: Date())
        guard managed.permitsApplication(bundleID: approval.pin.identity.bundleID, realm: plan.ticket.realm)
        else { throw KerberosError.managed }
        guard confirmRenewal(plan.ticket, opening: approval.name) else { return nil }
        _ = try await applications.revalidate(approval)
        guard session == original, managed == ManagedPolicy.current, !updates.relaunching else {
            throw TicketSession.Issue.unavailable
        }
        let expiry = try await renewTicket(plan.ticket, policy: managed, launch: plan)
        // A replacement app must not inherit approval to change the default.
        _ = try await applications.revalidate(approval)
        guard session == original, managed == ManagedPolicy.current else { throw TicketSession.Issue.unavailable }
        return .launchRenewed(plan, expiry: expiry)
    }

    private func openClient(_ target: ClientTarget, renew: Bool) {
        guard canSwitch, !renew || launchRenewalBlock == nil else { return }
        diagnostics.busy = true
        updates.setActivity(readOnly: readOnly, busy: true)
        Task {
            defer { finish() }
            do {
                guard let preferred = preferredRealm else { throw KerberosError.invalidRealm }
                let policy = ManagedPolicy.current
                guard let bundleID = target.bundleID,
                      policy.permitsApplication(bundleID: bundleID, realm: preferred) else { throw KerberosError.managed }
                guard let approval = try await applications.prepare(target) else { return }
                guard approval.pin.identity.bundleID == bundleID, policy == ManagedPolicy.current,
                      preferred == preferredRealm, !readOnly, !updates.relaunching else { throw KerberosError.notConfirmed }
                var request = TicketSession.Request.launch
                if renew {
                    guard let confirmed = try await prepareLaunchRenewal(approval) else { return }
                    request = confirmed
                }
                guard policy == ManagedPolicy.current, preferred == preferredRealm,
                      !readOnly, !updates.relaunching else { throw KerberosError.notConfirmed }
                let result = await perform(request, source: .launch, launchBundleID: bundleID)
                if let issue = result.issue { throw issue }
                guard let tickets = result.current, let active = tickets.first(where: \.isDefault),
                      let realm = preferredRealm, active.realm.caseInsensitiveCompare(realm) == .orderedSame,
                      active.isValid(at: Date()) else { throw KerberosError.notConfirmed }
                let matches = tickets.filter { $0.realm.caseInsensitiveCompare(realm) == .orderedSame && $0.isValid(at: Date()) }
                if !renew && matches.count > 1 {
                    let alert = NSAlert()
                    alert.messageText = "Confirm the account for " + target.name
                    alert.informativeText = "Several tickets match. Continue with the current default?\n\n" + active.principal
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Continue")
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                }
                let renewedUntil: Date?
                if case .launchRenewed(_, let expiry) = request { renewedUntil = expiry }
                else { renewedUntil = nil }
                let url = try await result.session.verifiedLaunchURL(
                    bundleID: bundleID, ticket: active, renewedUntil: renewedUntil,
                    verify: { try await self.applications.revalidate(approval) },
                    observe: { await self.perform(.observe, source: .check) })
                guard !readOnly, !updates.relaunching, session == result.session,
                      policy == ManagedPolicy.current, applications.isRemembered(approval),
                      approval.stillMatchesBuild() else { throw KerberosError.notConfirmed }
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                logClient(.opened)
            } catch {
                logClient(.blocked)
                notify(.launchBlocked)
                let detail = (error as? TicketSession.Issue)?.errorDescription
                    ?? (error as? RenewalProblem)?.errorDescription
                    ?? (error as? KerberosError)?.errorDescription
                    ?? (error as? ClientError)?.errorDescription
                    ?? "macOS could not open this application. Check the installation."
                present("Could not open " + target.name, detail + "\n\nCheck the current default before retrying.")
            }
        }
    }

    private func logClient(_ event: ObservationSource) {
        diagnostics.clients = applications.runningClients()
        diagnostics.timeline.noteClient(event, session: session, at: Date(), running: diagnostics.clients.count)
    }

    @objc private func openTicketViewer() {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Ticket Viewer.app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            if error != nil { Task { @MainActor in self?.present("Ticket Viewer unavailable", "Check your macOS installation.") } }
        }
    }

    @objc private func about() { aboutPanel.show() }

    @objc private func quit() { NSApp.terminate(nil) }

    private func present(_ title: String, _ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}
