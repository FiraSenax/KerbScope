import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct KerberosTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ticket(_ cache: String, _ principal: String = "alice@WORK.EXAMPLE",
                        active: Bool = false, expired: Bool = false) -> Credential {
        Credential(rawPrincipal: principal, cacheName: cache, isDefault: active, isExpired: expired,
                   expires: now.addingTimeInterval(3600))
    }

    @Test func ensureDistinguishesUnavailableFromAlreadyVerified() throws {
        let other = ticket("other", "alice@OTHER.EXAMPLE", active: true)
        let active = ticket("work", active: true)
        let a = ticket("a"), b = ticket("b")
        func check(_ list: [Credential], realm: String = "work.example") throws -> Credential? {
            try Kerberos.ensureDefault(realm: realm, list: { list },
                                       setDefault: { _ in Issue.record("Unexpected write") }, now: { now })
        }
        #expect(try check([active]) == nil)
        #expect(throws: KerberosError.invalidRealm) { try check([active], realm: "  ") }
        #expect(throws: KerberosError.noTickets) { try check([]) }
        #expect(throws: KerberosError.preferredMissing) { try check([other]) }
        #expect(throws: KerberosError.preferredExpired) { try check([ticket("old", expired: true)]) }
        #expect(throws: KerberosError.ambiguousRealm) { try check([other, a, b]) }
        #expect(throws: KerberosError.invalidSnapshot) { try check([other, active]) }
    }

    @Test func ensureRechecksCacheAndAccountAfterWrite() throws {
        let target = ticket("work")
        let active = ticket("work", active: true)
        func check(_ result: [Credential]) throws -> Credential? {
            var writes = 0
            defer { #expect(writes == 1) }
            return try Kerberos.ensureDefault(realm: "WORK.EXAMPLE", list: { writes == 0 ? [target] : result },
                                               setDefault: { value in
                                                   #expect(value == target)
                                                   writes += 1
                                               }, now: { now })
        }
        #expect(try check([active]) == target)
        for result in [[], [target], [ticket("other", active: true)],
                       [ticket("work", "bob@WORK.EXAMPLE", active: true)], [active, ticket("extra", active: true)],
                       [ticket("work", active: true, expired: true)]] {
            #expect(throws: KerberosError.notConfirmed) { try check(result) }
        }
    }
}

/// Exercise the command runner with fixed local fixtures, without reading or
/// changing the user's Kerberos caches.
@Suite struct KerberosCommandTests {
    private func fixture(_ path: String, _ args: [String] = []) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        return p
    }

    @Test func readsOutputAndSeparatesEmptyListFromFailure() throws {
        #expect(try KerberosCommand.list.run(fixture("/usr/bin/printf", ["[]"])) == "[]")
        #expect(try KerberosCommand.list.run(fixture("/usr/bin/false")) == "")
        #expect(throws: KerberosError.switchFailed) {
            try KerberosCommand.select("mock").run(fixture("/usr/bin/false"))
        }
        #expect(throws: KerberosError.readFailed) {
            try KerberosCommand.list.run(fixture("/usr/bin/awk", [#"BEGIN { print "PRIVATE_MARKER" > "/dev/stderr"; exit 1 }"#]))
        }
        #expect(!KerberosError.readFailed.localizedDescription.contains("PRIVATE_MARKER"))
    }

    @Test func boundsEachOutputAndDrainsBothWhileRunning() {
        let largeError = #"BEGIN { for (i=0;i<20000;i++) print "example" > "/dev/stderr"; print "[]" }"#
        #expect(throws: KerberosError.readFailed) {
            try KerberosCommand.list.run(fixture("/usr/bin/awk", [largeError]))
        }
        #expect(throws: KerberosError.outputTooLarge) {
            try KerberosCommand.list.run(fixture("/usr/bin/awk", [largeError]), byteLimit: 1024)
        }
        #expect(throws: KerberosError.outputTooLarge) {
            try KerberosCommand.list.run(fixture("/usr/bin/printf", ["12345"]), byteLimit: 4)
        }
    }

    @Test func stalledProcessTimesOut() {
        #expect(throws: KerberosError.timedOut) {
            try KerberosCommand.list.run(fixture("/bin/sleep", ["2"]), timeout: 0.1)
        }
    }

    @Test func cancelledSettingsCheckStopsWaitingForItsProcess() async throws {
        let process = fixture("/bin/sleep", ["5"])
        let task = Task.detached {
            try KerberosCommand.configuredRealms.run(process, timeout: 2, cancellable: true)
        }
        defer { task.cancel() }
        for _ in 0..<100 where !process.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        try #require(process.isRunning)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
