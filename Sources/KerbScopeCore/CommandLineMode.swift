import Foundation

public enum CommandLineMode: Equatable {
    case menu, readOnly, policy, diagnose(String?), ensure(String), help, invalid

    public init(arguments: [String]) {
        func validRealm(_ value: String) -> Bool {
            !value.isEmpty && !value.hasPrefix("-") && value.rangeOfCharacter(from:
                CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil
        }
        switch arguments {
        case []: self = .menu
        case ["--read-only"]: self = .readOnly
        case ["--policy"]: self = .policy
        case ["--diagnose"]: self = .diagnose(nil)
        case ["--help"], ["-h"]: self = .help
        default:
            guard arguments.count == 2, validRealm(arguments[1]) else { self = .invalid; return }
            switch arguments[0] {
            case "--ensure": self = .ensure(arguments[1])
            case "--diagnose": self = .diagnose(arguments[1])
            default: self = .invalid
            }
        }
    }

    public static let usage = """
    KerbScope [--read-only | --policy | --diagnose [REALM] | --ensure REALM | --help]
      --read-only        Start the menu app with switching paused until explicitly resumed.
      --policy           Print managed settings as JSON without account, app or realm names.
      --diagnose         Print a redacted snapshot and exit. Optionally compare with REALM.
      --ensure           Set or verify a valid default for REALM and exit.
    """

    /// This path has no writer dependency, menu startup, launch agent or timer.
    public static func diagnose(preferred: String?, redacted: Bool = ManagedPolicy.current.requiresRedactedExport,
                                list: () throws -> [Credential] = Kerberos.list)
        -> (report: String, success: Bool) {
        var timeline = DiagnosticTimeline()
        let settings = TicketSession(preferred: preferred, readOnly: true)
        do {
            let tickets = try list()
            guard Credential.isConsistentSnapshot(tickets) else { throw KerberosError.invalidSnapshot }
            timeline.record(.cli, tickets: tickets, previous: nil, session: settings, at: Date())
            return (timeline.supportReport(redacted: redacted), true)
        } catch {
            timeline.record(.cli, tickets: nil, previous: nil, session: settings, at: Date(),
                            inconsistent: error as? KerberosError == .invalidSnapshot)
            return (timeline.supportReport(redacted: redacted), false)
        }
    }
}
