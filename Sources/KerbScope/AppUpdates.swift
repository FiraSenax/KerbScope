import AppKit
import Combine
import KerbScopeCore
import Security
import Sparkle

/// The management profile selects the update provider and the allowed channel.
/// Sparkle retains the user's scheduling and installation preferences.
@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private var updater: SPUUpdater? { controller?.updater }
    private var observation: AnyCancellable?
    private var managementObservation: AnyCancellable?
    @Published private var activeOffer: SUAppcastItem?
    @Published private var relaunchDiscarded = false
    private var unseenOffer = false
    private var postponed: (item: SUAppcastItem, install: () -> Void)?
    @Published private var started = false
    private var revocations: UpdateRevocations?
    private var scheduledRefresh: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    @Published private var preflight = UpdatePreflight()
    private static let candidatePreference = "includeReleaseCandidates"
    @Published private var candidates = UserDefaults.standard.bool(forKey: AppUpdates.candidatePreference)
    @Published private var checkingKey = false
    private var reminderChanged: (() -> Void)?
    @Published private(set) var hasReminder = false {
        didSet { if hasReminder != oldValue { reminderChanged?() } }
    }
    @Published private(set) var relaunching = false
    @Published private var failure: String?
    @Published private var policy = UpdatePolicy(.current)
    @Published private(set) var paused = false
    @Published private var busy = true

    private var requiresRestart: Bool {
        failure == nil && policy.requiresRestart(sessionActive: updater?.sessionInProgress == true,
            activeChannel: activeOffer?.channel, userPreference: candidates, relaunchDiscarded: relaunchDiscarded)
    }

    var unavailable: String? {
        if !policy.valid { return "In-app updates are disabled because the managed update settings are invalid." }
        if !policy.allowsSparkle { return "Your organization manages updates through Intune." }
        if requiresRestart {
            return "Your organization's update settings changed. Quit and reopen KerbScope to check for updates."
        }
        return failure
    }

    // Managed preferences may have changed before a notification arrives.
    private var enabled: Bool { unavailable == nil && policy == UpdatePolicy(.current) }
    private var idle: Bool { enabled && !paused && !busy && !relaunching }
    private var readyToCheck: Bool {
        guard idle, started, !checkingKey, let updater, updater.canCheckForUpdates else { return false }
        // Sparkle can refocus an existing offer instead of checking the new channel.
        if updater.sessionInProgress, let activeOffer { return accepts(activeOffer) }
        return true
    }
    var canCheck: Bool { readyToCheck && !preflight.manualPending }
    var discoveryFailed: Bool { includeCandidates && preflight.failed }
    var channelManaged: Bool { policy.channel != nil }
    var canChangeChannel: Bool {
        enabled && !channelManaged && !checkingKey && !preflight.manualPending && !relaunching && !hasReminder &&
            postponed == nil && updater?.sessionInProgress == false
    }
    var includeCandidates: Bool {
        get { policy.includesCandidates(userPreference: candidates) }
        set {
            guard canChangeChannel, newValue != candidates else { return }
            preflight = UpdatePreflight()
            candidates = newValue
            UserDefaults.standard.set(newValue, forKey: Self.candidatePreference)
        }
    }
    var checkTitle: String {
        if !policy.valid { return "Invalid Managed Update Settings" }
        if !policy.allowsSparkle { return "Updates Managed by Intune" }
        if requiresRestart { return "Restart KerbScope to Check for Updates" }
        if failure != nil { return "Updates Unavailable · See Settings" }
        if paused { return "Updates Paused During Diagnostics" }
        if relaunching { return "Restarting KerbScope…" }
        if checkingKey { return includeCandidates ? "Checking Release Candidates…" : "Checking Update Key…" }
        if preflight.manualPending { return "Waiting to Check…" }
        if busy { return "Waiting for Ticket Check…" }
        if !started { return "Starting Updater…" }
        if !canCheck { return "Updater Busy…" }
        return hasReminder ? "Review Update…" : "Check for Updates…"
    }

    /// Settings observes this object through SwiftUI. The status menu needs the
    /// same changes even when it was opened before the first ticket read finished.
    func bindCheckItem(_ item: NSMenuItem) -> AnyCancellable {
        configureCheckItem(item)
        let refresh: @MainActor @Sendable () -> Void = { [weak self, weak item] in
            guard let item, item.menu != nil else { return }
            self?.configureCheckItem(item)
        }
        return objectWillChange.sink { _ in
            // Read after @Published stores the value, including during menu tracking.
            RunLoop.main.perform(inModes: [.default, .eventTracking]) {
                MainActor.assumeIsolated { refresh() }
            }
        }
    }

    private func configureCheckItem(_ item: NSMenuItem) {
        item.title = checkTitle
        item.isEnabled = canCheck
        item.toolTip = unavailable ?? (paused ? "Updates pause during read-only diagnostics." : nil)
    }

    var lastCheck: Date? { updater?.lastUpdateCheckDate }
    var checksAutomatically: Bool {
        get { enabled && updater?.automaticallyChecksForUpdates == true }
        set {
            guard enabled else { return }
            updater?.automaticallyChecksForUpdates = newValue
            if !newValue {
                scheduledRefresh?.cancel()
                if !preflight.manualPending {
                    preflight = UpdatePreflight()
                    refresh?.cancel()
                }
            }
        }
    }
    var installsAutomatically: Bool {
        get { enabled && updater?.automaticallyDownloadsUpdates == true }
        set {
            guard enabled else { return }
            updater?.automaticallyDownloadsUpdates = newValue
        }
    }
    var allowsInstallation: Bool { checksAutomatically && updater?.allowsAutomaticUpdates == true }

    func prepare(reminderChanged: @escaping () -> Void) {
        self.reminderChanged = reminderChanged
        managementObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshManagement() }
            }
        policy = UpdatePolicy(.current)
        configureIfNeeded()
    }

    func refreshManagement() {
        let current = UpdatePolicy(.current)
        guard current != policy else { return }
        policy = current
        scheduledRefresh?.cancel()
        refresh?.cancel()
        preflight = UpdatePreflight()
        if let deferred = postponed, !accepts(deferred.item) {
            postponed = nil
            relaunchDiscarded = true
        }
        // A temporary policy change can hide an offer and later allow it again.
        hasReminder = unseenOffer && activeOffer.map({ accepts($0) }) == true
        guard enabled else { return }
        configureIfNeeded()
        if started { updater?.resetUpdateCycleAfterShortDelay() }
        resumeWhenIdle()
    }

    private func configureIfNeeded() {
        guard controller == nil, enabled else { return }
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == "io.github.kerbswitch", Self.isDistributionBuild(),
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let rawKey = Data(base64Encoded: key), rawKey.count == 32,
              let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil else {
            failure = "In-app updates require a signed release of KerbScope."
            return
        }
        let app = bundle.bundleURL.resolvingSymlinksInPath()
        guard app.pathExtension == "app",
              let volume = try? app.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey]),
              volume.volumeIsLocal == true, volume.volumeIsReadOnly == false,
              FileManager.default.isWritableFile(atPath: app.path),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            failure = "Open KerbScope from a writable Applications folder to use in-app updates."
            return
        }

        do {
            guard let list = bundle.url(forResource: "revoked-update-keys", withExtension: "json") else {
                throw UpdateRevocations.Failure.invalidState
            }
            // One never-cleared marker per key. A stale empty list cannot replace it.
            let file = try FileHandle(forReadingFrom: list)
            defer { try? file.close() }
            let bundled = try file.read(upToCount: UpdateRevocations.byteLimit) ?? Data()
            revocations = try UpdateRevocations(publicKey: rawKey, bundled: bundled,
                readMarker: { fingerprint in
                    let key = "revokedUpdateKey." + fingerprint
                    guard let marker = UserDefaults.standard.object(forKey: key) else { return nil }
                    guard let value = marker as? String else { throw UpdateRevocations.Failure.invalidState }
                    return value
                },
                saveMarker: { UserDefaults.standard.set($0, forKey: "revokedUpdateKey." + $0) })
        } catch {
            block(error)
            return
        }

        let controller = SPUStandardUpdaterController(startingUpdater: false,
                                                       updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        _ = updater.clearFeedURLFromUserDefaults()
        updater.sendsSystemProfile = false
        updater.userAgentString = "KerbScope"
        observation = Publishers.MergeMany(
            updater.publisher(for: \.canCheckForUpdates),
            updater.publisher(for: \.sessionInProgress),
            updater.publisher(for: \.automaticallyChecksForUpdates),
            updater.publisher(for: \.automaticallyDownloadsUpdates),
            updater.publisher(for: \.allowsAutomaticUpdates)
        ).sink { [weak self] _ in
            self?.objectWillChange.send()
            // Sparkle can briefly become busy while rescheduling after didFinish.
            // Let both readiness properties settle before resuming a queued check.
            Task { @MainActor [weak self] in self?.resumeCheckIfReady() }
        }
    }

    private static func isDistributionBuild() -> Bool {
        let rule = """
        identifier "io.github.kerbswitch" and anchor apple generic and
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """
        var requirement: SecRequirement?
        var code: SecCode?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private func block(_ error: Error) {
        failure = (error as? UpdateRevocations.Failure) == .revoked
            ? "This update key has been revoked. Install a trusted release manually."
            : "KerbScope could not verify the local update key records. In-app updates are disabled."
        scheduledRefresh?.cancel()
        postponed = nil
        hasReminder = false
    }

    private func keyAllowed(_ remote: Data? = nil, manual: Bool = false) -> Bool {
        guard let revocations, unavailable == nil else { return false }
        do {
            try revocations.check(remote: remote)
            return true
        } catch {
            block(error)
            if manual, let unavailable {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Updates unavailable"
                alert.informativeText = unavailable
                alert.runModal()
            }
            return false
        }
    }

    /// The ticket queue reports idle only after the last operation has finished.
    func setActivity(readOnly: Bool, busy: Bool) {
        if paused != readOnly {
            paused = readOnly
            if paused {
                preflight = UpdatePreflight()
                scheduledRefresh?.cancel()
                refresh?.cancel()
            }
        }
        if self.busy != busy { self.busy = busy }
        refreshManagement()
        resumeWhenIdle()
    }

    private func resumeWhenIdle() {
        guard idle, controller != nil else { return }
        if !started && !checkingKey {
            if preflight.discovery() == nil, checksAutomatically, let updater,
               (lastCheck?.timeIntervalSinceNow ?? -.infinity) <= 30 - updater.updateCheckInterval {
                refreshKey()
            } else {
                startIfNeeded()
            }
        } else if let deferred = postponed {
            postponed = nil
            guard keyAllowed(), accepts(deferred.item) else {
                relaunchDiscarded = true
                return
            }
            deferred.install()
        } else {
            resumeCheckIfReady()
        }
    }

    private func startIfNeeded() {
        guard !started, idle, !checkingKey, let controller else { return }
        started = true
        controller.startUpdater()
    }

    func check() {
        refreshManagement()
        guard canCheck else { return }
        refreshKey(manual: true)
    }

    private func refreshKey(manual: Bool = false) {
        guard idle, !checkingKey, !preflight.manualPending,
              manual || checksAutomatically, keyAllowed(manual: manual) else { return }
        if manual { scheduledRefresh?.cancel() }
        checkingKey = true
        preflight.begin(manual: manual)
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let discover = includeCandidates
        let review = manual && hasReminder && updater?.sessionInProgress == true
        refresh = Task { [weak self] in
            guard !Task.isCancelled, self?.enabled == true else {
                self?.checkingKey = false
                self?.resumeWhenIdle()
                return
            }
            async let revocationList = UpdateRevocationFeed.fetch()
            let result: UpdatePreflight.Discovery
            if review {
                // Sparkle already holds the offer. Still check the revocation list.
                result = .reviewExistingOffer
            } else {
                do {
                    result = .ready(try await UpdateRevocationFeed.candidateFeed(current: current, enabled: discover))
                } catch {
                    result = .failed
                }
            }
            let data = await revocationList
            guard let self else { return }
            checkingKey = false
            guard keyAllowed(data, manual: manual && !Task.isCancelled) else { return }
            guard !Task.isCancelled else {
                resumeWhenIdle()
                return
            }
            preflight.complete(result)
            // A ticket operation may have started during discovery. Its completion
            // calls setActivity again and resumes the pending check exactly once.
            if !started { startIfNeeded() }
            else { resumeCheckIfReady() }
        }
    }

    // Sparkle delegates are synchronous. Prefetch just before a scheduled check
    // without delaying ticket operations or making requests while checks are off.
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        scheduledRefresh?.cancel()
        guard !paused, checksAutomatically, unavailable == nil else { return }
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, delay - 30))) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refreshKey()
        }
    }

    func updaterWillNotScheduleUpdateCheck(_ updater: SPUUpdater) { scheduledRefresh?.cancel() }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        enabled && includeCandidates ? ["rc"] : []
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        // mayPerform blocks failed or missing discovery before Sparkle requests a feed.
        guard enabled, includeCandidates, case let .ready(feed) = preflight.discovery() else { return nil }
        return feed?.absoluteString
    }

    private func resumeCheckIfReady() {
        guard preflight.pending, let updater, keyAllowed() else { return }
        let ready = readyToCheck
        guard let action = preflight.takeAction(canCheck: ready, sessionActive: updater.sessionInProgress,
                                                hasReminder: hasReminder) else { return }
        switch action {
        case .checkInBackground:
            if includeCandidates && checksAutomatically { updater.checkForUpdatesInBackground() }
        case .checkManually:
            NSApp.activate(ignoringOtherApps: true)
            controller?.checkForUpdates(nil)
        case .refreshManual:
            refreshKey(manual: true)
        case .showFailure:
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn’t check for release candidates"
            alert.informativeText = "KerbScope couldn’t verify the release list on GitHub. Check your connection or try again later."
            alert.addButton(withTitle: "Try Again")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            if alert.runModal() == .alertFirstButtonReturn { check() }
        }
    }

    // Both delegate callbacks can arrive after a new ticket operation started.
    // Only that transient conflict should requeue the user's manual request.
    private func requireCheckPermission(_ updateCheck: SPUUpdateCheck) throws {
        guard enabled, !paused, !relaunching,
              updateCheck != .updatesInBackground || checksAutomatically,
              preflight.canContinueCheck(manual: updateCheck == .updates, ticketBusy: busy),
              keyAllowed() else { throw CocoaError(.userCancelled) }
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try requireCheckPermission(updateCheck)
        if updateCheck == .updatesInBackground {
            if !includeCandidates && preflight.discovery() == nil { refreshKey() }
        }
        guard includeCandidates else { return }
        switch preflight.discovery() {
        case .ready: return
        case .failed: throw CocoaError(.userCancelled)
        case .reviewExistingOffer, nil:
            // A sleeping Mac may have missed the scheduled preflight.
            if updateCheck == .updatesInBackground {
                preflight.deferBackgroundCheck()
                refreshKey()
            }
            throw CocoaError(.userCancelled)
        }
    }

    private func accepts(_ item: SUAppcastItem) -> Bool {
        // Reject incomplete offers up front. Sparkle verifies the archive bytes before extraction.
        guard enabled, let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              item.signingValidationStatus == .succeeded,
              let enclosure = item.propertiesDictionary["enclosure"] as? [String: String],
              let signature = enclosure["sparkle:edSignature"], Data(base64Encoded: signature)?.count == 64,
              item.installationType == "application", !item.isDeltaUpdate,
              item.deltaUpdates?.isEmpty != false, !item.isInformationOnlyUpdate else { return false }
        return UpdatePolicy.accepts(current: current, version: item.versionString,
                                    asset: item.fileURL, size: item.contentLength,
                                    displayVersion: item.displayVersionString, channel: item.channel,
                                    includeCandidates: includeCandidates)
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        try requireCheckPermission(updateCheck)
        guard !checkingKey else { throw CocoaError(.userCancelled) }
        guard accepts(item) else {
            throw NSError(domain: "io.github.kerbswitch.update", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This update does not match a supported KerbScope release."
            ])
        }
        activeOffer = item
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // A visible offer can outlive its policy. This callback exposes a mutable
        // request but no cancellation token. Fail locally before any archive fetch.
        guard accepts(item), keyAllowed() else {
            request.url = URL(string: "about:blank")
            return
        }
        activeOffer = item
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        false
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        activeOffer = item
        guard keyAllowed(), accepts(item) else {
            relaunchDiscarded = true
            return true
        }
        guard paused || busy else { return false }
        postponed = (item, installHandler)
        return true
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        if let activeOffer, !accepts(activeOffer) { return false }
        return enabled && keyAllowed()
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { relaunching = true }

    private func clearOffer() {
        activeOffer = nil
        relaunchDiscarded = false
        unseenOffer = false
        hasReminder = false
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        clearOffer()
        postponed = nil
        relaunching = false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        clearOffer()
        objectWillChange.send() // lastUpdateCheckDate
        resumeCheckIfReady()
    }
}

// A menu bar app has no Dock icon. Surface scheduled updates without stealing focus.
extension AppUpdates: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                             andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        activeOffer = update
        unseenOffer = !handleShowingUpdate
        hasReminder = unseenOffer && accepts(update)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        unseenOffer = false
        hasReminder = false
    }

    func standardUserDriverWillFinishUpdateSession() {
        unseenOffer = false
        hasReminder = false
    }
}
