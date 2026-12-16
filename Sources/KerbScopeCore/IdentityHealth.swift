import Foundation

/// One local assessment. Only categories, counts and probe outcomes cross this boundary.
/// Reading the assessment or its guidance never performs a check or changes a ticket.
public struct IdentityHealth: Sendable {
    public enum Severity: String, Sendable { case good, warning, issue, unknown }

    public struct Row: Sendable {
        public enum Kind: Sendable { case kerberos, sso, dns, clock, clients }
        public let kind: Kind
        public let title: String
        public let detail: String
        public let severity: Severity
        public let advice: String

        fileprivate init(_ kind: Kind, _ severity: Severity, _ detail: String, _ advice: String) {
            self.kind = kind
            self.severity = severity
            self.detail = detail
            self.advice = advice
            switch kind {
            case .kerberos: title = "Kerberos"
            case .sso: title = "Platform SSO"
            case .dns: title = "KDC discovery"
            case .clock: title = "Clock estimate"
            case .clients: title = "Running clients"
            }
        }
    }

    public enum Symptom: String, CaseIterable, Sendable {
        case signIn = "Sign-in fails"
        case wrongAccount = "Wrong account"
        case afterWake = "After wake"
        case network = "VPN or network change"
        case sap = "SAP GUI or SLC"
        case browser = "Browser sign-in"
        case platformSSO = "Platform SSO"
    }

    public let severity: Severity
    public let summary: String
    public let rows: [Row]
    private let snapshot: DiagnosticSnapshot
    private let hasClients: Bool

    public init(snapshot: DiagnosticSnapshot, sso: PlatformSSOStatus.Health?, dns: DNSResult?,
                clock: ClockResult?, running: Int) {
        self.snapshot = snapshot
        hasClients = running > 0
        let tickets = Self.ticketRow(snapshot)
        let platform = Self.platformRow(sso)
        let discovery = Self.dnsRow(dns)
        let time = Self.clockRow(clock)
        let clients = Row(.clients, .unknown, "\(max(0, running)) recognized",
                          hasClients ? "Check each app for an existing session that may still use an earlier account."
                          : "An unrecognized client may still be running. Verify sign-in in the affected app.")
        rows = [tickets, platform, discovery, time, clients]

        // Optional probes need no green check. Missing Platform SSO can be expected.
        // Running process counts never establish the health of an application session.
        var checked = [tickets]
        if sso != nil && sso != .unconfigured { checked.append(platform) }
        if dns != nil { checked.append(discovery) }
        if clock != nil { checked.append(time) }
        if let focus = checked.first(where: { $0.severity == .issue })
            ?? checked.first(where: { $0.severity == .warning })
            ?? checked.first(where: { $0.severity == .unknown }) {
            severity = focus.severity
            summary = "\(focus.title) · \(focus.detail)"
        } else {
            severity = .good
            summary = "Preferred ticket active. App sign-in remains unverified."
        }
    }

    /// Compare only observable fields. Two accounts can share the same category and lifetime.
    public func differences(from baseline: IdentityHealth) -> [String] {
        var changes: [String] = []
        func compare(_ label: String, _ old: String, _ new: String) {
            if old != new { changes.append("\(label) · \(old) → \(new)") }
        }
        let old = baseline.snapshot
        compare("Ticket check", old.finding.rawValue, snapshot.finding.rawValue)
        compare("Default category", old.identity.rawValue, snapshot.identity.rawValue)
        compare("Default lifetime", old.lifetime.rawValue, snapshot.lifetime.rawValue)
        func counts(_ value: DiagnosticSnapshot, _ valid: Int, _ total: Int?) -> String {
            guard value.known else { return "unknown" }
            return total.map { "\(valid) of \($0) valid" } ?? "unset"
        }
        compare("Entra", counts(old, old.cloudValid, old.cloud), counts(snapshot, snapshot.cloudValid, snapshot.cloud))
        compare("Other realms", counts(old, old.otherValid, old.other),
                counts(snapshot, snapshot.otherValid, snapshot.other))
        compare("Preferred realm", counts(old, old.matchesValid, old.matches),
                counts(snapshot, snapshot.matchesValid, snapshot.matches))
        for row in rows where row.kind != .kerberos {
            guard let prior = baseline.rows.first(where: { $0.kind == row.kind }) else { continue }
            // Rounded clock readings may look identical across a threshold.
            if prior.detail == row.detail {
                compare(row.title, prior.severity.rawValue, row.severity.rawValue)
            } else {
                compare(row.title, prior.detail, row.detail)
            }
        }
        return changes
    }

    public func steps(for symptom: Symptom) -> [String] {
        let first: String
        let last: String
        switch symptom {
        case .signIn:
            first = "Capture the state before sign-in. Confirm which realm and sign-in method the service expects."
            last = "Capture again after the attempt. Compare the default and expiry with the result inside the app."
        case .wrongAccount:
            first = "Compare the exact account in Ticket Viewer with the one shown in the affected app."
            last = "Check the timeline for a default change. Two accounts can share the same realm and category."
        case .afterWake:
            first = "Find Wake in the timeline and compare the last sample before sleep with the first after wake."
            last = "Once the network settles, capture again. Check for a renewed ticket or a different default."
        case .network:
            first = "Compare the saved reference with a capture after the VPN or network change. Timing alone cannot identify the cause."
            last = "Repeat discovery on the intended network if allowed. Compare SRV counts and test sign-in in the app."
        case .sap:
            first = "Check the SAP system’s sign-in method. If it uses SNC, confirm the expected identity with your SAP team."
            last = "Compare the identity in Secure Login Client (SLC) with the SAP GUI session and check the SNC result."
        case .browser:
            first = "Check the browser profile and the account shown on the site. An existing web session can persist."
            last = "Confirm which sign-in method the site uses and whether your organization enables it in this browser."
        case .platformSSO:
            first = "Compare the device and user registration in System Settings → Users & Groups."
            last = "Compare the SSO session dates and Kerberos import results with ticket expiry in Ticket Viewer."
        }
        var steps = [first]
        for row in rows {
            let concern = row.severity == .warning || row.severity == .issue
            let include: Bool
            switch row.kind {
            case .kerberos: include = true
            case .sso: include = concern || symptom == .platformSSO || symptom == .browser
            case .dns: include = concern || symptom == .network || symptom == .afterWake
            case .clock: include = concern || symptom == .afterWake
            case .clients: include = hasClients && symptom != .network && symptom != .platformSSO
            }
            if include { steps.append("\(row.title) · \(row.detail). \(row.advice)") }
        }
        steps.append(last)
        return steps
    }
}

private extension IdentityHealth {
    static func ticketRow(_ value: DiagnosticSnapshot) -> Row {
        let finding = value.finding
        let severity: Severity
        switch finding {
        case .unreadable, .inconsistent: severity = .unknown
        case .empty, .unset, .missing, .expired, .expiredDefault: severity = .issue
        case .multiple, .mismatch: severity = .warning
        case .noPreference: severity = .unknown
        case .ready: severity = .good
        }
        guard value.known, value.identity != .none else {
            return Row(.kerberos, severity, finding.rawValue, finding.guidance)
        }
        let detail = finding == .ready ? "\(value.identity.rawValue) default · \(value.lifetime.rawValue)"
            : "\(value.headline) · \(finding.rawValue)"
        if value.lifetime == .soon && (severity == .good || severity == .unknown) {
            return Row(.kerberos, .warning, detail, "Check renewal in Ticket Viewer and capture again before expiry.")
        }
        return Row(.kerberos, severity, detail, finding.guidance)
    }

    static func platformRow(_ result: PlatformSSOStatus.Health?) -> Row {
        switch result {
        case nil:
            return Row(.sso, .unknown, "Not checked", "Check the local Platform SSO status if your organization uses it.")
        case .current:
            return Row(.sso, .good, "SSO session reported current",
                       "Check Kerberos imports separately. The client may use a different session.")
        case .attention:
            return Row(.sso, .warning, "Needs attention",
                       "Review registration, session expiry and Kerberos import results in Platform SSO Status.")
        case .unconfigured:
            return Row(.sso, .unknown, "No configuration reported",
                       "Confirm whether this account is expected to use Platform SSO.")
        case .unknown:
            return Row(.sso, .unknown, "Status unclear", "Compare the report with Users & Groups in System Settings.")
        case .unavailable:
            return Row(.sso, .unknown, "Status unavailable", "Refresh Platform SSO Status and check Users & Groups.")
        }
    }

    static func dnsRow(_ result: DNSResult?) -> Row {
        switch result {
        case nil:
            return Row(.dns, .unknown, "Not checked", "If allowed, check DNS for the preferred realm on the intended network.")
        case let .found(udp, tcp) where udp >= 0 && tcp >= 0 && (udp > 0 || tcp > 0):
            return Row(.dns, .good, "SRV records · UDP \(udp) · TCP \(tcp)",
                       "DNS advertised a service. KDC reachability remains untested.")
        case .missing:
            return Row(.dns, .warning, "No UDP or TCP SRV records returned",
                       "Check VPN and DNS settings. Your organization may configure KDCs another way.")
        case .partial:
            return Row(.dns, .warning, "Some SRV records found · lookup incomplete",
                       "Repeat the check after the network settles. KDC reachability remains untested.")
        case .invalid:
            return Row(.dns, .unknown, "Realm unsuitable for DNS",
                       "Check whether the preferred realm uses a multi-label DNS name.")
        case .unavailable, .found:
            return Row(.dns, .unknown, "Lookup inconclusive", "Check the active network and try discovery again.")
        }
    }

    static func clockRow(_ result: ClockResult?) -> Row {
        guard let result else {
            return Row(.clock, .unknown, "Not checked", "If allowed, compare the Mac clock with Apple’s HTTPS date.")
        }
        guard case let .offset(seconds, uncertainty) = result, uncertainty >= 0,
              (abs(seconds) + uncertainty).isFinite else {
            return Row(.clock, .unknown, "Estimate unavailable", "Check Date & Time in System Settings.")
        }
        let low = abs(seconds) - uncertainty
        let high = abs(seconds) + uncertainty
        let estimate = String(format: "Mac offset %+.1f ± %.1f s vs. Apple", seconds, uncertainty)
        // Five minutes is a common Kerberos tolerance. The HTTPS date is an
        // independent reference, with no visibility into a KDC's clock or policy.
        if low >= 300 {
            return Row(.clock, .issue, estimate, "The estimated gap is at least five minutes. Verify the KDC clock and policy with IT.")
        }
        if high >= 300 {
            return Row(.clock, .warning, estimate, "The estimate spans five minutes. Check against an approved time source.")
        }
        if high >= 60 {
            return Row(.clock, .warning, estimate,
                       "KerbScope flags a possible one-minute gap for review. Check your realm’s actual tolerance with IT.")
        }
        return Row(.clock, .good, estimate, "The estimated gap is under a minute. The KDC clock and policy are unknown.")
    }
}
