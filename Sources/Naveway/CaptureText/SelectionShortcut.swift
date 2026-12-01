import Carbon
import Foundation

@MainActor
final class SelectionShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?

    func install(action: @escaping () -> Void) -> Bool {
        self.action = action
        if hotKey != nil { return true }
        let target = GetApplicationEventTarget()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(target, { _, event, pointer in
                guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout.size(ofValue: identifier), nil, &identifier)
                guard result == noErr, identifier.signature == 0x4E415645, identifier.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                let shortcut = Unmanaged<SelectionShortcut>.fromOpaque(pointer).takeUnretainedValue()
                MainActor.assumeIsolated { shortcut.action?() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        let key = EventHotKeyID(signature: 0x4E415645, id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(optionKey | shiftKey), key, target, 0, &hotKey)
        return status == noErr
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
