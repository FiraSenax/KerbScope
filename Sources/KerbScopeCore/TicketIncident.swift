import Foundation

/// A comparison of observed ticket categories. Never retains the account, cache, or preferred realm.
public struct TicketIncident: Identifiable, Sendable {
    public enum Stage: String, Sendable {
        case before = "Before", change = "First check", followUp = "Follow-up", marker = "Marker"
    }

    public struct Reading: Sendable {
        public let stage: Stage
        public let seconds: Int?
        public let snapshot: DiagnosticSnapshot?
        fileprivate let outsideWindow: Bool

        public var description: String {
            if let snapshot { return snapshot.summary }
            return outsideWindow ? "Outside time window" : "No sample"
        }

        fileprivate init(_ stage: Stage, seconds: TimeInterval? = nil, snapshot: DiagnosticSnapshot? = nil) {
            self.stage = stage
            outsideWindow = seconds != nil && snapshot == nil
            self.seconds = outsideWindow ? nil : seconds.flatMap { Int(exactly: $0.rounded()) }
            self.snapshot = snapshot
        }
    }

    public let id = UUID()
    public let date: Date
    public let source: ObservationSource
    public fileprivate(set) var readings: [Reading]
    fileprivate let firstEntry: Int
    fileprivate var markerDate: Date?

    fileprivate init(_ source: ObservationSource, date: Date, prior: Reading, firstEntry: Int) {
        self.source = source
        self.date = date
        self.firstEntry = firstEntry
        if source == .problem {
            markerDate = date
            readings = [prior, Reading(.marker)]
        } else {
            readings = [prior, Reading(.change), Reading(.followUp)]
        }
    }

    fileprivate mutating func receive(_ stage: Stage, snapshot: DiagnosticSnapshot, started: Date, finished: Date) {
        guard let index = readings.firstIndex(where: { $0.stage == stage && !$0.outsideWindow && $0.snapshot == nil })
        else { return }
        let trigger = stage == .marker ? markerDate ?? date : date
        // Discard work queued by an earlier change and reads already in flight at the signal.
        let delay = started.timeIntervalSince(trigger)
        guard delay >= (stage == .followUp ? 9 : 0), finished >= started else { return }
        let recent = finished.timeIntervalSince(trigger) <= 45
        readings[index] = Reading(stage, seconds: finished.timeIntervalSince(date), snapshot: recent ? snapshot : nil)
        // A marker can arrive before the automatic follow-up. Keep actual observations in time order.
        if stage == .marker, let follow = readings.firstIndex(where: { $0.stage == .followUp }),
           readings[follow].seconds == nil {
            readings.swapAt(index, follow)
        }
    }

    public var summary: String {
        guard let prior = readings.first?.snapshot, prior.known else {
            return "No reliable reading before this event."
        }
        let after = readings.dropFirst().filter { $0.snapshot?.known == true }
        guard !after.isEmpty else { return "No reliable reading after this event." }
        if let change = after.first(where: { $0.snapshot?.identity != prior.identity }), let next = change.snapshot {
            var result = "\(change.stage.rawValue) · Default category changed from \(prior.identity.rawValue) to \(next.identity.rawValue)."
            if prior.matchesValid > 0 && next.matchesValid > 0 {
                result += " A preferred ticket was valid in both readings."
            }
            return result
        }
        if after.contains(where: { $0.snapshot?.matchesValid != prior.matchesValid }) {
            return "The number of valid preferred tickets changed."
        }
        return "The observed default category stayed the same. Accounts within a category can differ."
    }

    public var nextStep: String {
        let captured = readings.dropFirst().filter { $0.snapshot != nil }
        if let prior = readings.first?.snapshot, prior.known,
           let change = captured.first(where: { $0.snapshot?.known == true && $0.snapshot?.identity != prior.identity }),
           let snapshot = change.snapshot {
            return snapshot.finding.guidance
        }
        return captured.last?.snapshot?.finding.guidance ??
            "Capture a reference before reproducing the issue, then mark the problem and compare again."
    }
}

/// All state belongs to one read-only session. A marker within two minutes of a transition
/// adds a fourth observation. Further markers start independent comparisons.
struct IncidentRecorder: Sendable {
    private(set) var incidents: [TicketIncident] = []
    private var latest: (date: Date, snapshot: DiagnosticSnapshot)?
    private var environment: UUID?
    private var marker: UUID?

    mutating func begin(_ source: ObservationSource, at date: Date, nextEntry: Int) {
        guard [.network, .vpn, .wake, .unlock].contains(source) else { return }
        marker = nil
        environment = start(source, at: date, nextEntry: nextEntry)
    }

    mutating func mark(at date: Date, nextEntry: Int) {
        if let i = incidents.lastIndex(where: { $0.id == environment }),
           incidents[i].firstEntry > nextEntry - DiagnosticTimeline.capacity,
           incidents[i].markerDate == nil, (0...120).contains(date.timeIntervalSince(incidents[i].date)) {
            incidents[i].markerDate = date
            incidents[i].readings.append(.init(.marker))
            marker = incidents[i].id
        } else {
            marker = start(.problem, at: date, nextEntry: nextEntry)
        }
    }

    private mutating func start(_ source: ObservationSource, at date: Date, nextEntry: Int) -> UUID {
        var prior = TicketIncident.Reading(.before)
        if let latest {
            let age = date.timeIntervalSince(latest.date)
            prior = .init(.before, seconds: -age, snapshot: (0...45).contains(age) ? latest.snapshot : nil)
        }
        let incident = TicketIncident(source, date: date, prior: prior, firstEntry: nextEntry)
        incidents.append(incident)
        if incidents.count > 12 { incidents.removeFirst() }
        return incident.id
    }

    mutating func read(_ snapshot: DiagnosticSnapshot, source: ObservationSource, started: Date, finished: Date) {
        latest = finished >= started ? (finished, snapshot) : nil
        if source == .check, let i = incidents.lastIndex(where: { $0.id == marker }) {
            incidents[i].receive(.marker, snapshot: snapshot, started: started, finished: finished)
        } else if let i = incidents.lastIndex(where: { $0.id == environment }),
                  source == incidents[i].source || source == .followUp {
            let stage: TicketIncident.Stage = source == .followUp ? .followUp : .change
            incidents[i].receive(stage, snapshot: snapshot, started: started, finished: finished)
        }
    }

    mutating func suspend() {
        environment = nil
        marker = nil
    }

    mutating func trim(before firstID: Int) {
        if let first = incidents.first, first.firstEntry < firstID {
            incidents.removeAll { $0.firstEntry < firstID }
        }
    }
}
