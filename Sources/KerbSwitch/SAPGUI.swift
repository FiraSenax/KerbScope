import AppKit
import UniformTypeIdentifiers

/// Only open a local app the user explicitly selected. SAP GUI installations
/// can have different names and versioned directories on the same Mac.
@MainActor
struct SAPGUI {
    let defaults: UserDefaults
    private let appKey = "sapGUIApplication"

    var selected: URL? {
        guard let url = defaults.url(forKey: appKey), Self.isGUI(at: url) else { return nil }
        return url
    }

    @discardableResult
    func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose SAP GUI for Java"
        panel.message = "Select the SAPGUI application you use to sign in. KerbSwitch will remember your choice."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let clients = URL(fileURLWithPath: "/Applications/SAP Clients", isDirectory: true)
        panel.directoryURL = selected?.deletingLastPathComponent()
            ?? (FileManager.default.fileExists(atPath: clients.path) ? clients : clients.deletingLastPathComponent())
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard Self.isGUI(at: url) else {
            let alert = NSAlert()
            alert.messageText = "Choose the SAP GUI application"
            alert.informativeText = "Look for SAPGUI followed by the version number, usually in Applications → SAP Clients."
            alert.runModal()
            return nil
        }
        defaults.set(url, forKey: appKey)
        return url
    }

    private static func isGUI(at url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url), let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return false }
        return bundle.bundleIdentifier == "com.sap.platin" ||
            [url.deletingPathExtension().lastPathComponent, bundle.infoDictionary?["CFBundleName"] as? String]
                .compactMap { $0 }.contains(where: isGUIName)
    }

    static func isGUIName(_ name: String) -> Bool {
        name.range(of: #"^sap\s*gui(?:\s+for\s+java)?(?:\s*\d+(?:\.\d+)*(?:\s*(?:rev|patch|pl)\s*\d+)?)?$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isLoginClientName(_ name: String) -> Bool {
        name.range(of: #"^(?:sap\s*)?secure\s*login\s*client(?:\s+\d.*)?$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A running process is a reason to warn, not evidence of its cached identity.
    static func confirmIfRunning(_ destination: URL) -> Bool {
        let guiID = Bundle(url: destination)?.bundleIdentifier
        var gui = false, client = false
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            let names = [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent,
                         app.executableURL?.lastPathComponent].compactMap { $0 }
            if app.bundleURL == destination || (guiID != nil && guiID == app.bundleIdentifier)
                || names.contains(where: isGUIName) { gui = true }
            if names.contains(where: isLoginClientName)
                || app.bundleIdentifier?.lowercased() == "com.sap.secureloginclient" { client = true }
        }
        guard gui || client else { return true }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = client ? "SAP Secure Login Client is already running" : "SAP GUI is already running"
        alert.informativeText = """
            SAP may still be using an earlier Kerberos ticket. If you have changed tickets, save your work, quit SAP GUI and SAP Secure Login Client, then open SAP GUI from KerbSwitch again.
            """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Continue")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
