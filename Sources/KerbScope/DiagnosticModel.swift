import AppKit
import KerbScopeCore
import SwiftUI

@MainActor
final class DiagnosticModel: ObservableObject {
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
    @Published private var dns: DNSResult?
    @Published private var clock: ClockResult?
    @Published private(set) var lastSSO: Date?
    @Published private(set) var lastDNS: Date?
    @Published private(set) var lastClock: Date?

    // Ask the delegate for the live policy. Never save an account, cache or realm in a reference.
    var policy: () -> TicketSession = { TicketSession() }
    var capture: () -> Void = {}
    private var probe: Task<Void, Never>?
    private var expiration: Task<Void, Never>?
    private var defaultChanges = 0
    private var changesAtBaseline = 0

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
        guard let realm = policy().preferred else { return false }
        return EnvironmentChecks.validRealm(realm)
    }

    func record(_ source: ObservationSource, tickets: [Credential]?, previous: [Credential]?,
                session: TicketSession, at date: Date, inconsistent: Bool = false) {
        let lastID = timeline.entries.last?.id
        timeline.record(source, tickets: tickets, previous: previous, session: session,
                        at: date, running: clients.count, inconsistent: inconsistent)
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
        probe?.cancel()
        probe = nil
        checking = false
        expiration?.cancel()
        expiration = nil
        platform = nil
        dns = nil
        clock = nil
        lastSSO = nil
        lastDNS = nil
        lastClock = nil
    }

    func checkDNS() {
        guard let realm = policy().preferred, EnvironmentChecks.validRealm(realm) else { return }
        run { .dns(await EnvironmentChecks.dns(realm: realm)) }
    }

    func checkClock() {
        run { .clock(await EnvironmentChecks.clock()) }
    }

    func checkSSO() {
        run {
            let status = await Task.detached(priority: .userInitiated) { PlatformSSOStatus.read().health }.value
            return .sso(status)
        }
    }

    private func run(_ check: @escaping @Sendable () async -> DiagnosticTimeline.Event) {
        guard !checking, policy().readOnly else { return }
        checking = true
        probe = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let event = await check()
            guard !Task.isCancelled, let self else { return }
            checking = false
            let session = policy()
            guard session.readOnly else { return }
            let now = Date()
            switch event {
            case .dns(let result): dns = result; lastDNS = now
            case .clock(let result): clock = result; lastClock = now
            case .sso(let result): platform = result; lastSSO = now
            default: return
            }
            timeline.note(event, session: session, at: now, running: clients.count)
            scheduleExpiration()
        }
    }

    // One cancellable timer. A later check must not extend an earlier result's lifetime.
    private func scheduleExpiration() {
        expiration?.cancel()
        guard let first = [lastDNS, lastClock, lastSSO].compactMap({ $0 }).min() else { return }
        let delay = max(0, min(300, first.timeIntervalSinceNow + 300))
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            let cutoff = max(first, Date().addingTimeInterval(-300))
            if let date = lastDNS, date <= cutoff { dns = nil; lastDNS = nil }
            if let date = lastClock, date <= cutoff { clock = nil; lastClock = nil }
            if let date = lastSSO, date <= cutoff { platform = nil; lastSSO = nil }
            scheduleExpiration()
        }
    }
}
