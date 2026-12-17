import Darwin
import Foundation

/// A frozen, reviewable snapshot. Only the allowlisted presentation fields below are encodable.
/// Keep Date, Credential, optional probe outcomes and client names outside the document.
public struct SupportBundle: Sendable {
    private struct Document: Encodable {
        let schemaVersion = 1
        let summary: String
        let nextStep: String
        let observations: [String]
        let incidents: [Incident]
        let limits = "Incident offsets are seconds from each event. Timing cannot establish cause or the identity used by a client."
    }

    private struct Incident: Encodable {
        let event: String
        let summary: String
        let nextStep: String
        let readings: [Reading]
    }

    private struct Reading: Encodable {
        let stage: String
        let offsetSeconds: Int?
        let observation: String
    }

    public let summary: String
    public let preview: String

    public init(timeline: DiagnosticTimeline) throws {
        let entries = timeline.entries
        let first = entries.lastIndex { !$0.readOnly }.map { $0 + 1 } ?? entries.startIndex
        let session = entries[first...]
        let latest = session.last(where: \.isMeasurement)?.snapshot
        let incidents = timeline.incidents.map { incident in
            Incident(event: incident.source.rawValue, summary: incident.summary, nextStep: incident.nextStep,
                     readings: incident.readings.map {
                         Reading(stage: $0.stage.rawValue, offsetSeconds: $0.seconds, observation: $0.description)
                     })
        }
        summary = incidents.last?.summary ?? latest?.finding.rawValue ?? "No read-only ticket samples."
        let next = incidents.last?.nextStep ?? latest?.finding.guidance ?? "Capture a ticket sample and mark the problem."
        let document = Document(summary: summary, nextStep: next, observations: DiagnosticTimeline.reportLines(session),
                                incidents: incidents)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        preview = String(decoding: try encoder.encode(document), as: UTF8.self) + "\n"
    }

    /// Publish only a complete file. RENAME_EXCL refuses existing names, including symlinks,
    /// even if another process creates one after the user picks a destination.
    public func save(to destination: URL) throws {
        guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".KerbScope-\(UUID()).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data(preview.utf8))
            try file.close()
            guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw CocoaError(errno == EEXIST ? .fileWriteFileExists : .fileWriteUnknown)
            }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
