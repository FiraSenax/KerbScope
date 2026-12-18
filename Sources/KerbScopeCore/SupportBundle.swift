import Darwin
import Foundation

extension ManagedPolicy {
    /// A preview prepared before management tightened the export rules must be reviewed again.
    public func permitsDiagnosticExport(redacted: Bool) -> Bool {
        allowsExport && (!requiresRedactedExport || redacted)
    }
}

/// A frozen, reviewable snapshot. Only the allowlisted presentation fields below are encodable.
/// Keep Date, Credential, network probe outcomes and user-supplied names outside the document.
public struct SupportBundle: Sendable {
    private struct Document: Encodable, Sendable {
        let schemaVersion: Int
        let summary: String
        let nextStep: String
        let observations: [String]
        let incidents: [Incident]
        let limits: String
        var validation: ValidationReport?
    }

    private struct Incident: Encodable, Sendable {
        let event: String
        let summary: String
        let nextStep: String
        let readings: [Reading]
    }

    private struct Reading: Encodable, Sendable {
        let stage: String
        let offsetSeconds: Int?
        let observation: String
    }

    public let summary: String
    public let validationSummary: String?
    private var document: Document
    public private(set) var preview: String
    public let redacted: Bool

    /// An explicit opt-in produces a second preview from the same frozen observations.
    public func including(software: SoftwareSnapshot? = nil, sharedSettings: SharedKerberosSettings? = nil,
                          policy: ManagedPolicy = .current) throws -> Self {
        guard !redacted, document.validation != nil, policy.permitsDiagnosticExport(redacted: false) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        var result = self
        result.document.validation?.software = software
        result.document.validation?.sharedKerberosSettings = sharedSettings
        result.preview = try Self.encode(result.document)
        return result
    }

    public init(timeline: DiagnosticTimeline, redacted: Bool = ManagedPolicy.current.requiresRedactedExport) throws {
        try self.init(timeline: timeline, redacted: redacted, validation: nil)
    }

    /// Schema 2 is a separate, explicit export. Summary-only management rules prohibit it.
    public static func validation(timeline: DiagnosticTimeline, status: PlatformSSOStatus,
                                  review: PasswordReview?, startedAt: Date, build: String? = nil,
                                  policy: ManagedPolicy = .current) throws -> Self {
        guard policy.permitsDiagnosticExport(redacted: false) else { throw CocoaError(.fileWriteNoPermission) }
        let report = ValidationReport(status: status, review: review, startedAt: startedAt, build: build)
        return try Self(timeline: timeline, redacted: false, validation: report)
    }

    private init(timeline: DiagnosticTimeline, redacted: Bool, validation: ValidationReport?) throws {
        self.redacted = redacted
        validationSummary = validation.map { report in
            let source = report.current.tickets?.defaultSource ?? "No mapping reported"
            let reset = report.passwordReset?.comparison ?? "No active marker"
            return "SSO · \(report.health)    Default · \(source)    Password reset · \(reset)"
        }
        let latest = timeline.readOnlySummary
        let incidents: [Incident] = redacted ? [] : timeline.incidents.map { incident in
            Incident(event: incident.source.rawValue, summary: incident.summary, nextStep: incident.nextStep,
                     readings: incident.readings.map {
                         Reading(stage: $0.stage.rawValue, offsetSeconds: $0.seconds, observation: $0.description)
                     })
        }
        summary = incidents.last?.summary ?? latest.finding
        var limits = redacted ? "Summary only. Management excludes activity details."
            : "Incident offsets are seconds from each event. Timing cannot establish cause or the identity used by a client."
        if validation != nil {
            limits += " Validation uses a separate local SSO check. A marker cannot confirm a reset or sign-in."
        }
        document = Document(
            schemaVersion: validation == nil ? 1 : 2,
            summary: summary, nextStep: incidents.last?.nextStep ?? latest.guidance,
            observations: redacted ? [] : DiagnosticTimeline.reportLines(timeline.readOnlySession),
            incidents: incidents,
            limits: limits, validation: validation
        )
        preview = try Self.encode(document)
    }

    private static func encode(_ document: Document) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(document), as: UTF8.self) + "\n"
    }

    /// Publish only a complete file. RENAME_EXCL refuses existing names, including symlinks,
    /// even if another process creates one after the user picks a destination.
    public func save(to destination: URL) throws {
        try save(to: destination, policy: { .current })
    }

    func save(to destination: URL, policy: () -> ManagedPolicy) throws {
        guard policy().permitsDiagnosticExport(redacted: redacted) else { throw CocoaError(.fileWriteNoPermission) }
        guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".KerbScope-\(UUID()).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data(preview.utf8))
            try file.close()
            guard policy().permitsDiagnosticExport(redacted: redacted) else { throw CocoaError(.fileWriteNoPermission) }
            guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw CocoaError(errno == EEXIST ? .fileWriteFileExists : .fileWriteUnknown)
            }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
