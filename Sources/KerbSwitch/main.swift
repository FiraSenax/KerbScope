import AppKit
import KerbSwitchCore
import ServiceManagement

// CLI mode: `KerbSwitch --ensure <REALM>` switches once and exits (handy for scripts).
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--ensure"), i + 1 < args.count {
    do {
        if let c = try Kerberos.ensureDefault(realm: args[i + 1]) {
            print("Default set to \(c.principal)")
        } else {
            print("Nothing to do")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
