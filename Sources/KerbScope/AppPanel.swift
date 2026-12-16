import AppKit
import SwiftUI

/// A reusable, content-sized window for this menu bar app.
@MainActor
final class AppPanel: NSWindow {
    convenience init<Content: View>(title: String, content: Content) {
        let host = NSHostingController(rootView: content)
        self.init(contentViewController: host)
        styleMask = [.titled, .closable]
        self.title = title
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace]
        setContentSize(host.view.fittingSize)
        center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    // An accessory app has no main menu to provide the standard Close shortcut.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
