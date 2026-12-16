import Carbon

/// Register a single key combination with the Window Server. No keyboard event monitor.
@MainActor
final class ProblemShortcut {
    private static let key = EventHotKeyID(signature: 0x4B534350, id: 1) // KSCP
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let mark: () -> Void

    init(mark: @escaping () -> Void) { self.mark = mark }

    func enable() -> Bool {
        if reference != nil { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                var id = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard result == noErr, id.signature == ProblemShortcut.key.signature,
                      id.id == ProblemShortcut.key.id else {
                    return OSStatus(eventNotHandledErr)
                }
                Unmanaged<ProblemShortcut>.fromOpaque(context).takeUnretainedValue().mark()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        let flags = UInt32(controlKey | optionKey | cmdKey)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_M), flags, Self.key, GetApplicationEventTarget(),
                                  0, &reference) == noErr else {
            disable()
            return false
        }
        return true
    }

    func disable() {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
        reference = nil
        handler = nil
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
