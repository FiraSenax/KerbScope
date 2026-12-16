import AppKit
import KerbSwitchCore

private func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let mode = CommandLineMode(arguments: Array(CommandLine.arguments.dropFirst()))
switch mode {
case .invalid: fail(CommandLineMode.usage, code: 64)
case .help: print(CommandLineMode.usage)
case .diagnose(let realm):
    let result = CommandLineMode.diagnose(preferred: realm)
    print(result.report)
    exit(result.success ? 0 : 1)
case .ensure(let realm):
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
            fail("KerbSwitch is running. Use Start Read-Only Diagnostics in its menu.")
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(startReadOnly: mode == .readOnly)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
