import Foundation

/// A structural allowlist for the timeline and support report. No input strings, cache
/// identifiers, application names, absolute timestamps or command output are exported.
public struct DiagnosticSnapshot: Equatable, Sendable {
    public enum Identity: String, Sendable {
        case none = "No default", cloud = "Entra", preferred = "Preferred", other = "Other", unknown = "Unknown"
    }
    public enum Lifetime: String, Sendable {
        case expired = "expired", soon = "expires within 10 min", valid = "valid", unavailable = "unknown"
    }
    public enum Finding: String, Sendable {
        case unreadable = "Ticket state unavailable"
        case inconsistent = "Incomplete or inconsistent ticket data"
        case empty = "No tickets available"
        case unset = "No default selected"
        case noPreference = "No preferred realm configured"
        case missing = "Preferred ticket missing"
        case expired = "Preferred tickets expired"
        case expiredDefault = "Default ticket expired"
        case multiple = "Multiple valid matches"
        case mismatch = "Different default selected"
        case ready = "Preferred ticket active"

        public var guidance: String {
            switch self {
            case .unreadable, .inconsistent:
                return "Check Ticket Viewer and refresh before changing the default."
            case .empty, .missing:
                return "Check sign-in and network access. Switching cannot create a missing ticket."
            case .expired, .expiredDefault:
                return "Check renewal and the expiry time in Ticket Viewer."
            case .unset:
                return "Check which account the application requires before selecting a default."
            case .multiple:
                return "Confirm the exact account locally. A realm alone may refer to several accounts."
            case .noPreference:
                return "Compare the default with the realm required by your application."
            case .mismatch:
                return "Compare the default before and after the client starts. Other apps may use it too."
            case .ready:
                return "Check the account and sign-in inside the client. A running session may retain an earlier identity."
            }
        }
    }

    public private(set) var identity: Identity = .unknown
    public private(set) var lifetime: Lifetime = .unavailable
    public private(set) var finding: Finding = .unreadable
    public private(set) var cloud = 0
    public private(set) var cloudValid = 0
    public private(set) var other = 0
    public private(set) var otherValid = 0
    public private(set) var matches: Int?
    public private(set) var matchesValid = 0
    public var known: Bool { finding != .unreadable && finding != .inconsistent }

    public init(tickets: [Credential]?, preferred: String?, at date: Date, inconsistent: Bool = false) {
        if inconsistent { finding = .inconsistent; return }
        guard let tickets else { return }
        guard Credential.isConsistentSnapshot(tickets) else { finding = .inconsistent; return }
        let realm = preferred?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !realm.isEmpty { matches = 0 }
        identity = .none
        for ticket in tickets {
            let entra = ticket.realm.caseInsensitiveCompare("KERBEROS.MICROSOFTONLINE.COM") == .orderedSame
            let target = ticket.realm.caseInsensitiveCompare(realm) == .orderedSame
            let valid = ticket.isValid(at: date)
            if entra {
                cloud += 1
                if valid { cloudValid += 1 }
            } else {
                other += 1
                if valid { otherValid += 1 }
            }
            if target {
                matches? += 1
                if valid { matchesValid += 1 }
            }
            if ticket.isDefault {
                identity = entra ? .cloud : (target ? .preferred : .other)
                lifetime = !valid ? .expired : ((ticket.expires?.timeIntervalSince(date) ?? 0) <= 600 ? .soon : .valid)
            }
        }
        if tickets.isEmpty { finding = .empty }
        else if identity == .none { finding = .unset }
        else if matches == 0 { finding = .missing }
        else if matches != nil && matchesValid == 0 { finding = .expired }
        else if lifetime == .expired { finding = .expiredDefault }
        else if matches == nil { finding = .noPreference }
        else if matchesValid > 1 { finding = .multiple }
        else if tickets.contains(where: { $0.isDefault && $0.realm.caseInsensitiveCompare(realm) == .orderedSame }) {
            finding = .ready
        } else { finding = .mismatch }
    }

    public var headline: String {
        if !known || identity == .none { return finding.rawValue }
        return "\(identity.rawValue) · \(lifetime.rawValue)"
    }

    public var summary: String {
        guard known else { return finding.rawValue }
        let preferred = matches.map { "\(matchesValid)/\($0)" } ?? "unset"
        return "Default \(identity.rawValue) (\(lifetime.rawValue)) | Entra \(cloudValid)/\(cloud) | Other \(otherValid)/\(other) | Preferred \(preferred) | \(finding.rawValue)"
    }
}

public enum ObservationSource: String, Sendable {
    case start = "App started", poll = "Periodic check", wake = "Wake", unlock = "Session active"
    case followUp = "Follow-up", network = "Network change", vpn = "VPN configuration change"
    case diagnostics = "Read-only mode", resume = "Switching resumed", check = "Manual check"
    case launch = "Application check", blocked = "Launch blocked", opened = "Application opened"
    case clientStart = "Client started", clientEnd = "Client exited"
    case select = "Manual selection", temporary = "Temporary selection", ended = "Return requested"
    case preference = "Settings changed", automatic = "Automatic switch", verified = "Switch confirmed"
    case failed = "Switch unconfirmed", cli = "Read-only snapshot"
}

public struct DiagnosticTimeline: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: Int
        public let date: Date
        public let source: ObservationSource
        public let snapshot: DiagnosticSnapshot
        public let change: Change?
        public let running: Int?
        public let readOnly: Bool
        public let automatic: Bool
        public let temporary: Bool
    }

    public enum Change: String, Sendable {
        case identity = "Default changed", renewal = "Expiry changed", lost = "Default cleared"
    }

    public static let capacity = 80
    public private(set) var entries: [Entry] = []
    private var sequence = 0

    public init() {}

    /// Compare short-lived live snapshots. Only the kind of change is retained.
    public mutating func record(_ source: ObservationSource, tickets: [Credential]?, previous: [Credential]?,
                                session: TicketSession, at date: Date, running: Int? = nil,
                                inconsistent: Bool = false) {
        let snapshot = DiagnosticSnapshot(tickets: tickets, preferred: session.preferred,
                                          at: date, inconsistent: inconsistent)
        let old = previous?.first(where: \.isDefault)
        let new = tickets?.first(where: \.isDefault)
        var change: Change?
        if snapshot.known, previous != nil {
            if old?.cacheName != new?.cacheName || old?.rawPrincipal != new?.rawPrincipal {
                change = new == nil ? .lost : .identity
            } else if old?.expires != new?.expires {
                change = .renewal
            }
        }
        if source == .poll, change == nil, let last = entries.last, last.snapshot == snapshot,
           last.running == running, last.readOnly == session.readOnly, last.automatic == session.automatic,
           last.temporary == (session.temporary != nil) { return }
        append(source, snapshot: snapshot, change: change, session: session, at: date, running: running)
    }

    /// Opening a client is an event, not a new ticket measurement.
    public mutating func noteClient(_ source: ObservationSource, session: TicketSession, at date: Date, running: Int) {
        guard source == .opened || source == .blocked else { return }
        let snapshot = entries.last?.snapshot ?? DiagnosticSnapshot(tickets: nil, preferred: session.preferred, at: date)
        append(source, snapshot: snapshot, change: nil, session: session, at: date, running: running)
    }

    private mutating func append(_ source: ObservationSource, snapshot: DiagnosticSnapshot, change: Change?,
                                 session: TicketSession, at date: Date, running: Int?) {
        sequence += 1
        entries.append(Entry(id: sequence, date: date, source: source, snapshot: snapshot, change: change,
                             running: running, readOnly: session.readOnly, automatic: session.automatic,
                             temporary: session.temporary != nil))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    public var supportReport: String {
        var lines = ["KerbSwitch | Local Kerberos diagnostics", "Counts are valid/total. Times are relative to the first sample.",
                     "Other includes all non-Entra realms. Client sign-in and service tickets are unverified."]
        guard let first = entries.first else { return (lines + ["No observations."]).joined(separator: "\n") }
        for item in entries {
            let elapsed = max(0, Int(item.date.timeIntervalSince(first.date)))
            var tags = [item.source.rawValue]
            if let change = item.change { tags.append(change.rawValue) }
            if item.readOnly { tags.append("read-only") }
            if item.automatic { tags.append("auto configured") }
            if item.temporary { tags.append("temporary configured") }
            if let count = item.running { tags.append("running clients \(count)") }
            lines.append("+\(elapsed)s | \(tags.joined(separator: " / ")) | \(item.snapshot.summary)")
        }
        if let latest = entries.last { lines.append(latest.snapshot.finding.guidance) }
        return lines.joined(separator: "\n")
    }
}
