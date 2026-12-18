import Foundation

/// Shared by the reset comparison and the optional JSON export. Only fixed categories
/// and counts belong here. Keep diagnostic input, display fields and dates out.
struct ValidationReading: Encodable, Sendable {
    struct Source: Encodable, Sendable {
        let ssoImport, localCache: String
        let reason: String?

        init(_ value: PlatformTicketMapping.Status) {
            ssoImport = value.result.rawValue
            localCache = value.cache.rawValue
            reason = value.reason?.rawValue
        }
    }

    struct Tickets: Encodable, Sendable {
        let cloud, onPrem: Source
        let defaultSource: String
        let defaultReason: String?
        let unmappedCount: Int?
        let unclassifiedImports: Int

        init(_ mapping: PlatformTicketMapping) {
            cloud = Source(mapping.cloud)
            onPrem = Source(mapping.onPrem)
            defaultSource = mapping.defaultSource.rawValue
            defaultReason = mapping.defaultReason?.rawValue
            unmappedCount = mapping.unmappedCount
            unclassifiedImports = mapping.unclassifiedImports
        }
    }

    let registration, session: String
    let tickets: Tickets?

    init(_ status: PlatformSSOStatus) {
        registration = status.registrationConfirmed ? "Confirmed" :
            (status.registration == false ? "Incomplete" : "Unconfirmed")
        session = status.lifetime.rawValue
        tickets = status.ticketMapping.map(Tickets.init)
    }
}

struct ValidationReport: Encodable, Sendable {
    struct Reset: Encodable, Sendable {
        let marker, lastLogin, tokenReceived, comparison: String
        let before: ValidationReading?

        init(_ review: PasswordReview, result: PasswordReview.Comparison) {
            marker = review.signal == nil ? "User marked" : "Unverified signal"
            lastLogin = result.login.rawValue
            tokenReceived = result.receipt.rawValue
            // Never encode guidance, free-form change text or the raw notification name.
            switch result.evidence {
            case .compared(let reading):
                comparison = "Compared"
                before = reading
                return
            case .noBaseline: comparison = "No earlier reading"
            case .noAccount: comparison = "No account identifier"
            case .differentScope: comparison = "Account or extension changed or unavailable"
            case .stale: comparison = "Reading predates marker"
            }
            before = nil
        }
    }

    let appVersion: String?
    let health: String
    let current: ValidationReading
    let kerberosConfiguration: KerberosConfiguration?
    let passwordReset: Reset?
    var software: SoftwareSnapshot?
    var sharedKerberosSettings: SharedKerberosSettings?

    init(status: PlatformSSOStatus, review: PasswordReview?, startedAt: Date, build: String?) {
        appVersion = build.flatMap(UpdatePolicy.releaseVersion(forBuild:))
        switch status.health {
        case .current: health = "Current"
        case .attention: health = "Needs attention"
        case .unconfigured: health = "No configuration reported"
        case .unknown: health = "Unknown"
        case .unavailable: health = "Unavailable"
        }
        current = ValidationReading(status)
        kerberosConfiguration = status.kerberosConfiguration
        passwordReset = review.map { Reset($0, result: $0.compare(status, startedAt: startedAt)) }
    }
}
