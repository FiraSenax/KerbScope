import Darwin
import Foundation

enum KerberosCommand {
    case list, select(String), platformState, flags(String), renew(String)
    case configuredRealms, sharedSettings(String)

    func run() throws -> String {
        let process = Process()
        switch self {
        case .list:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/klist")
            process.arguments = ["--list-all", "--json"]
        case .select(let cache):
            process.executableURL = URL(fileURLWithPath: "/usr/bin/kswitch")
            process.arguments = ["--cache=\(cache)"]
        case .flags(let cache):
            guard TicketRenewal.supports(cache) else { throw failure }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/klist")
            process.arguments = ["--json", "-f", "--cache=\(cache)"]
        case .renew(let cache):
            guard TicketRenewal.supports(cache) else { throw failure }
            // Renewal only, bound to one macOS cache. Never fall back to an initial sign-in.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/kinit")
            process.arguments = ["--renew", "--no-change-default", "--cache=\(cache)"]
            return try run(process, timeout: 15, byteLimit: 16_384)
        case .platformState:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/app-sso")
            process.arguments = ["platform", "-s"]
            return try run(process, byteLimit: 256 * 1024)
        case .configuredRealms:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/app-sso")
            process.arguments = ["kerberos", "-l", "-j"]
            return try run(process, timeout: 1.5, byteLimit: 16 * 1024, cancellable: true)
        case .sharedSettings(let realm):
            guard EnvironmentChecks.validRealm(realm) else { throw failure }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/app-sso")
            process.arguments = ["kerberos", "-t", realm, "-j"]
            return try run(process, timeout: 1.5, byteLimit: 64 * 1024, cancellable: true)
        }
        return try run(process)
    }

    private var failure: KerberosError {
        switch self {
        case .list, .platformState, .flags, .configuredRealms, .sharedSettings: return .readFailed
        case .renew: return .renewalFailed
        case .select: return .switchFailed
        }
    }

    /// Poll both pipes under one deadline, including the wait after EOF. Never
    /// retain stderr or let a full pipe block the other stream.
    func run(_ process: Process, timeout: TimeInterval = 5, byteLimit: Int = 1_048_576,
             cancellable: Bool = false) throws -> String {
        if cancellable { try Task.checkCancellation() }
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        let deadline = DispatchTime.now() + timeout
        do { try process.run() } catch { throw failure }
        defer {
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
        }

        var streams = [output, errors].map {
            pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        var buffer = [UInt8](repeating: 0, count: 8192)
        var stdout = Data()
        var bytes = 0
        while streams.contains(where: { $0.fd >= 0 }) {
            if cancellable { try Task.checkCancellation() }
            let now = DispatchTime.now()
            guard now < deadline else { throw KerberosError.timedOut }
            let remaining = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
            let interval = cancellable ? min(remaining, 100) : remaining
            let ready = poll(&streams, 2, Int32(max(interval, 1)))
            if ready < 0 {
                if errno == EINTR { continue }
                throw failure
            }
            for i in streams.indices where streams[i].revents != 0 {
                let count = read(streams[i].fd, &buffer, buffer.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw failure
                }
                if count == 0 {
                    streams[i].fd = -1
                    continue
                }
                bytes += count
                guard bytes <= byteLimit else { throw KerberosError.outputTooLarge }
                if i == 0 { stdout.append(contentsOf: buffer.prefix(count)) }
            }
        }
        while finished.wait(timeout: cancellable ? min(deadline, .now() + .milliseconds(100)) : deadline) != .success {
            if cancellable { try Task.checkCancellation() }
            guard DispatchTime.now() < deadline else { throw KerberosError.timedOut }
        }
        guard process.terminationReason == .exit, let text = String(data: stdout, encoding: .utf8) else {
            throw failure
        }
        // Heimdal may exit 1 with no output when there are no tickets. An
        // error on stderr or an incomplete list is never evidence of that.
        if case .list = self, process.terminationStatus == 1, bytes == 0 { return "" }
        guard process.terminationStatus == 0, bytes == stdout.count else { throw failure }
        return text
    }
}
