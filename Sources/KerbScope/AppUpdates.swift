import AppKit
import Combine
import KerbScopeCore
import Security
import Sparkle

/// Owned by the menu app only. Sparkle owns the schedule and the user's update preferences.
@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private var updater: SPUUpdater? { controller?.updater }
    private var observation: AnyCancellable?
    private var postponed: (() -> Void)?
    private var started = false
    private var revocations: UpdateRevocations?
    private var scheduledRefresh: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var preflight = UpdatePreflight()
    private static let candidatePreference = "includeReleaseCandidates"
    @Published private var candidates = UserDefaults.standard.bool(forKey: AppUpdates.candidatePreference)
    @Published private var checkingKey = false
    private var reminderChanged: (() -> Void)?
    @Published private(set) var hasReminder = false {
        didSet { if hasReminder != oldValue { reminderChanged?() } }
    }
    @Published private(set) var relaunching = false
    @Published private(set) var unavailable: String?
    @Published private(set) var paused = false
    @Published private var busy = true

    private var idle: Bool { unavailable == nil && !paused && !busy && !relaunching }
    var canCheck: Bool { idle && started && !checkingKey && updater?.canCheckForUpdates == true }
    var canChangeChannel: Bool {
        !checkingKey && !relaunching && !hasReminder && postponed == nil && updater?.sessionInProgress == false
    }
    var includeCandidates: Bool {
        get { candidates }
        set {
            guard canChangeChannel, newValue != candidates else { return }
            preflight = UpdatePreflight()
            candidates = newValue
            UserDefaults.standard.set(newValue, forKey: Self.candidatePreference)
        }
    }
    var checkTitle: String {
        if checkingKey { return "Checking Update Key…" }
        return hasReminder ? "Review Update…" : "Check for Updates…"
    }
    var lastCheck: Date? { updater?.lastUpdateCheckDate }
    var checksAutomatically: Bool {
        get { updater?.automaticallyChecksForUpdates == true }
        set {
            updater?.automaticallyChecksForUpdates = newValue
            if !newValue {
                preflight = UpdatePreflight()
                scheduledRefresh?.cancel()
                refresh?.cancel()
            }
        }
    }
    var installsAutomatically: Bool {
        get { updater?.automaticallyDownloadsUpdates == true }
        set { updater?.automaticallyDownloadsUpdates = newValue }
    }
    var allowsInstallation: Bool { checksAutomatically && updater?.allowsAutomaticUpdates == true }

    func prepare(reminderChanged: @escaping () -> Void) {
        guard controller == nil, unavailable == nil else { return }
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == "io.github.kerbswitch", Self.isDistributionBuild(),
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let rawKey = Data(base64Encoded: key), rawKey.count == 32,
              let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil else {
            unavailable = "In-app updates require a signed release of KerbScope."
            return
        }
        let app = bundle.bundleURL.resolvingSymlinksInPath()
        guard app.pathExtension == "app",
              let volume = try? app.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey]),
              volume.volumeIsLocal == true, volume.volumeIsReadOnly == false,
              FileManager.default.isWritableFile(atPath: app.path),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            unavailable = "Open KerbScope from a writable Applications folder to use in-app updates."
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
        self.reminderChanged = reminderChanged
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
        ).sink { [weak self] _ in self?.objectWillChange.send() }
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
        unavailable = (error as? UpdateRevocations.Failure) == .revoked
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
        guard idle, controller != nil else { return }
        if !started && !checkingKey {
            if checksAutomatically, let updater,
               (lastCheck?.timeIntervalSinceNow ?? -.infinity) <= 30 - updater.updateCheckInterval {
                refreshKey()
            } else {
                startIfNeeded()
            }
        } else if let install = postponed, keyAllowed() {
            postponed = nil
            install()
        }
    }

    private func startIfNeeded() {
        guard !started, idle, !checkingKey, let controller else { return }
        started = true
        controller.startUpdater()
    }

    func check() {
        guard canCheck else { return }
        refreshKey(manual: true)
    }

    private func refreshKey(manual: Bool = false) {
        guard idle, !checkingKey, manual || checksAutomatically, keyAllowed(manual: manual) else { return }
        checkingKey = true
        preflight.begin()
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let discover = includeCandidates
        refresh = Task { [weak self] in
            async let feed = UpdateRevocationFeed.candidateFeed(current: current, enabled: discover)
            let data = await UpdateRevocationFeed.fetch()
            let selectedFeed = await feed
            guard let self else { return }
            checkingKey = false
            defer { resumeCandidateCheckIfReady() }
            guard keyAllowed(data, manual: manual && !Task.isCancelled), idle else { return }
            if !Task.isCancelled {
                preflight.complete(feed: selectedFeed)
            }
            if !started {
                startIfNeeded()
            } else if manual, !Task.isCancelled, canCheck {
                NSApp.activate(ignoringOtherApps: true)
                controller?.checkForUpdates(nil)
            }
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
        includeCandidates ? ["rc"] : []
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        // Returning nil keeps the stable feed from Info.plist, including on discovery failure.
        includeCandidates ? preflight.candidateFeed()?.absoluteString : nil
    }

    private func resumeCandidateCheckIfReady() {
        guard let updater,
              preflight.takeRetry(refreshing: checkingKey, sessionActive: updater.sessionInProgress),
              includeCandidates, checksAutomatically, canCheck, keyAllowed() else { return }
        updater.checkForUpdatesInBackground()
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard idle, keyAllowed() else { throw CocoaError(.userCancelled) }
        if updateCheck == .updatesInBackground {
            guard checksAutomatically else { throw CocoaError(.userCancelled) }
            // A sleeping Mac may have missed the scheduled preflight.
            if includeCandidates && preflight.deferIfNeeded() {
                refreshKey()
                throw CocoaError(.userCancelled)
            }
            if !preflight.isFresh() { refreshKey() }
        }
    }

    private func accepts(_ item: SUAppcastItem) -> Bool {
        // Reject incomplete offers up front. Sparkle verifies the archive bytes before extraction.
        guard let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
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
        guard idle, !checkingKey, updateCheck != .updatesInBackground || checksAutomatically,
              keyAllowed() else { throw CocoaError(.userCancelled) }
        guard accepts(item) else {
            throw NSError(domain: "io.github.kerbswitch.update", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This update does not match a supported KerbScope release."
            ])
        }
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        false
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard keyAllowed(), accepts(item) else { return true }
        guard paused || busy else { return false }
        postponed = installHandler
        return true
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { relaunching = true }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        postponed = nil
        relaunching = false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        objectWillChange.send() // lastUpdateCheckDate
        resumeCandidateCheckIfReady()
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
        hasReminder = !handleShowingUpdate
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { hasReminder = false }
    func standardUserDriverWillFinishUpdateSession() { hasReminder = false }
}
