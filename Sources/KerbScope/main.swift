import AppKit
import KerbScopeCore

private func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let mode = CommandLineMode(arguments: Array(CommandLine.arguments.dropFirst()))
switch mode {
case .invalid: fail(CommandLineMode.usage, code: 64)
case .help: print(CommandLineMode.usage)
case .policy:
    let policy = ManagedPolicy.current
    do { print(try policy.summaryJSON()) }
    catch { fail("Could not encode managed settings.") }
    exit(policy.invalid.isEmpty ? 0 : 1)
case .diagnose(let realm):
    let policy = ManagedPolicy.current
    guard policy.allowsExport else { fail("Managed settings prevent diagnostic exports.") }
    let result = CommandLineMode.diagnose(preferred: realm ?? policy.preferredRealm,
                                          redacted: policy.requiresRedactedExport)
    guard ManagedPolicy.current == policy else { fail("Managed settings changed. Run diagnostics again.") }
    print(result.report)
    exit(result.success ? 0 : 1)
case .ensure(let realm):
    guard ManagedPolicy.current.permitsSelection(in: realm) else { fail("Managed settings prevent this change.") }
    guard !UserDefaults.standard.bool(forKey: AppDelegate.readOnlyKey) else {
        fail("Read-only diagnostics are active. Resume switching in the menu first.")
    }
    do {
        let changed = try Kerberos.ensureDefault(realm: realm)
        print(changed == nil ? "Default already verified." : "Default changed and verified.")
    } catch { fail((error as? KerberosError)?.localizedDescription ?? "Default could not be verified.") }
case .menu, .readOnly:
    MainActor.assumeIsolated {
        let id = Bundle.main.bundleIdentifier ?? "io.github.kerbswitch"
        let current = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
            $0.processIdentifier != current && !$0.isTerminated
        }) {
            fail("KerbScope is running. Use Start Read-Only Diagnostics in its menu.")
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(startReadOnly: mode == .readOnly)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
