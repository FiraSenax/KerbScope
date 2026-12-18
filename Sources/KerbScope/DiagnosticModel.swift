import AppKit
import KerbScopeCore
import SwiftUI

@MainActor
final class DiagnosticModel: ObservableObject {
    enum ValidationError: Error { case contextChanged }

    enum Sheet: String, Identifiable {
        case endpoint, support, validation
        var id: String { rawValue }
    }

    @Published var sheet: Sheet?
    @Published private(set) var managed = ManagedPolicy.current
    var sheetOpen: Bool { sheet != nil }

    func updatePolicy(_ value: ManagedPolicy) {
        guard managed != value else { return }
        // A category such as "Preferred" has a different meaning under a new target.
        if managed.preferredRealm != value.preferredRealm { clear() }
        if !value.allowsExport || managed.requiresRedactedExport != value.requiresRedactedExport { sheet = nil }
        managed = value
        invalidateChecks()
        removeBaseline()
    }

    @Published var timeline = DiagnosticTimeline()
    @Published var clients: [String] = []
    @Published var lastSample: Date?
    @Published var busy = false
    @Published var monitoringNetwork = false
    @Published var hotKeyActive = false
    @Published private(set) var checking = false
    @Published private(set) var baseline: IdentityHealth?
    @Published private(set) var baselineDate: Date?
    @Published private(set) var sample: DiagnosticSnapshot?
    @Published private var platform: PlatformSSOStatus.Health?
    @Published private(set) var ticketMapping: PlatformTicketMapping?
    @Published private(set) var kerberosConfiguration: KerberosConfiguration?
    @Published private(set) var software: SoftwareSnapshot?
    @Published private(set) var lastSoftware: Date?
    @Published private var dns: DNSResult?
    @Published private var clock: ClockResult?
    @Published private(set) var lastSSO: Date?
    @Published private(set) var lastDNS: Date?
    @Published private(set) var lastClock: Date?

    // Ask the delegate for the live policy. Never save an account, cache or realm in a reference.
    var policy: () -> TicketSession = { TicketSession() }
    var capture: () -> Void = {}
    var activeReview: () -> PasswordReview? = { nil }
    private let readSSO: @Sendable () async -> PlatformSSOStatus
    var readSoftware: @MainActor @Sendable () async -> SoftwareSnapshot = { await ApplicationCatalog.softwareSnapshot() }
    private var checkContext = UUID()
    private var validationContext: UUID?
    private var probe: Task<Void, Never>?
    private var expiration: Task<Void, Never>?
    private var defaultChanges = 0
    private var changesAtBaseline = 0

    init(readSSO: @escaping @Sendable () async -> PlatformSSOStatus = {
        await Task.detached(priority: .userInitiated) { PlatformSSOStatus.read(checkTickets: true) }.value
    }) {
        self.readSSO = readSSO
    }

    var health: IdentityHealth? {
        guard let sample else { return nil }
        return IdentityHealth(snapshot: sample, sso: platform, dns: dns, clock: clock, running: clients.count)
    }

    var changes: [String] {
        guard let baseline, let health else { return [] }
        var result = health.differences(from: baseline)
        if defaultChanges > changesAtBaseline {
            result.append("Observed default changes since reference · \(defaultChanges - changesAtBaseline)")
        }
        return result
    }

    var dnsAvailable: Bool {
        guard managed.allowsNetwork, let realm = policy().preferred else { return false }
        return EnvironmentChecks.validRealm(realm)
    }

    func record(_ source: ObservationSource, tickets: [Credential]?, previous: [Credential]?,
                session: TicketSession, at date: Date, inconsistent: Bool = false, startedAt: Date? = nil) {
        let lastID = timeline.entries.last?.id
        timeline.record(source, tickets: tickets, previous: previous, session: session,
                        at: date, running: clients.count, inconsistent: inconsistent, startedAt: startedAt)
        if let latest = timeline.entries.last, latest.id != lastID,
           latest.change == .identity || latest.change == .lost { defaultChanges += 1 }
        sample = DiagnosticSnapshot(tickets: tickets, preferred: session.preferred, at: date, inconsistent: inconsistent)
        lastSample = date
    }

    func mark() {
        let session = policy()
        guard session.readOnly else { return }
        timeline.note(.problem, session: session, at: Date(), running: clients.count)
        capture()
    }

    func saveBaseline() {
        guard !busy, !checking, let health, let lastSample else { return }
        baseline = health
        baselineDate = [lastSample, lastSSO, lastDNS, lastClock].compactMap { $0 }.max()
        changesAtBaseline = defaultChanges
    }

    func removeBaseline() {
        baseline = nil
        baselineDate = nil
    }

    func clear() {
        invalidateChecks()
        removeBaseline()
        defaultChanges = 0
        timeline = DiagnosticTimeline()
        clients = []
        sample = nil
        lastSample = nil
    }

    func invalidateChecks() {
        checkContext = UUID()
        if sheet == .endpoint { sheet = nil }
        probe?.cancel()
        probe = nil
        checking = false
        expiration?.cancel()
        expiration = nil
        platform = nil
        ticketMapping = nil
        kerberosConfiguration = nil
        software = nil
        lastSoftware = nil
        dns = nil
        clock = nil
        lastSSO = nil
        lastDNS = nil
        lastClock = nil
    }

    func checkDNS() {
        guard ManagedPolicy.current.allowsNetwork,
              let realm = policy().preferred, EnvironmentChecks.validRealm(realm) else { return }
        run { .dns(await EnvironmentChecks.dns(realm: realm)) }
    }

    func checkClock() {
        guard ManagedPolicy.current.allowsNetwork else { return }
        run { .clock(await EnvironmentChecks.clock()) }
    }

    func checkSSO() {
        run { [readSSO] in .sso(await readSSO()) }
    }

    func checkSoftware() {
        run { [readSoftware] in .software(await readSoftware()) }
    }

    private func checkExportPermission() throws {
        try Task.checkCancellation()
        guard sheet == .validation, policy().readOnly,
              ManagedPolicy.current.permitsDiagnosticExport(redacted: false) else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    /// Only requested by the inclusion toggles. A changed context requires a new report.
    func optionalReading<T: Sendable>(_ read: @MainActor () async -> T) async throws -> T {
        try checkExportPermission()
        let context = checkContext
        guard validationContext == context else { throw ValidationError.contextChanged }
        let result = await read()
        try checkExportPermission()
        guard checkContext == context else { throw ValidationError.contextChanged }
        return result
    }

    /// Only the validation sheet requests this reading. Use the same observation for
    /// the mapping and the marker comparison, without retaining an inspector snapshot.
    func prepareValidation() async throws -> SupportBundle {
        try checkExportPermission()
        let context = checkContext
        let startedAt = Date()
        let status = await readSSO()
        try checkExportPermission()
        // A network or login change can land between the SSO and ticket cache reads.
        guard context == checkContext else { throw ValidationError.contextChanged }
        validationContext = context
        return try SupportBundle.validation(timeline: timeline, status: status, review: activeReview(),
                                            startedAt: startedAt,
                                            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    private enum Check: Sendable {
        case dns(DNSResult), clock(ClockResult), sso(PlatformSSOStatus), software(SoftwareSnapshot)
    }

    private func run(_ check: @escaping @Sendable () async -> Check) {
        guard !checking, policy().readOnly else { return }
        checking = true
        probe = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await check()
            guard !Task.isCancelled, let self else { return }
            checking = false
            let session = policy()
            guard session.readOnly else { return }
            let now = Date()
            let event: DiagnosticTimeline.Event
            switch result {
            case .dns(let value):
                dns = value
                lastDNS = now
                event = .dns(value)
            case .clock(let value):
                clock = value
                lastClock = now
                event = .clock(value)
            case .sso(let status):
                platform = status.health
                ticketMapping = status.ticketMapping
                kerberosConfiguration = status.kerberosConfiguration
                lastSSO = now
                event = .sso(status.health)
            case .software(let result):
                software = result
                lastSoftware = now
                scheduleExpiration()
                return
            }
            timeline.note(event, session: session, at: now, running: clients.count)
            scheduleExpiration()
        }
    }

    // One cancellable timer. A later check must not extend an earlier result's lifetime.
    private func scheduleExpiration() {
        expiration?.cancel()
        guard let first = [lastDNS, lastClock, lastSSO, lastSoftware].compactMap({ $0 }).min() else { return }
        let delay = max(0, min(300, first.timeIntervalSinceNow + 300))
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            let cutoff = max(first, Date().addingTimeInterval(-300))
            if let date = lastDNS, date <= cutoff { dns = nil; lastDNS = nil }
            if let date = lastClock, date <= cutoff { clock = nil; lastClock = nil }
            if let date = lastSSO, date <= cutoff {
                platform = nil
                ticketMapping = nil
                kerberosConfiguration = nil
                lastSSO = nil
            }
            if let date = lastSoftware, date <= cutoff { software = nil; lastSoftware = nil }
            scheduleExpiration()
        }
    }
}
