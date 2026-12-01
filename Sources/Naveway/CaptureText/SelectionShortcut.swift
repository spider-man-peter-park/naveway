import Carbon
import Foundation

@MainActor
final class SelectionShortcut {
    private let signature: OSType
    init(signature: OSType = 0x4E415645) { self.signature = signature }
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var activeID: UInt32?
    private var nextID: UInt32 = 1
    private var activeConfiguration: TranslationShortcutConfiguration?
    private var action: (() -> Void)?

    enum RegistrationError: LocalizedError {
        case invalid
        case unavailable(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalid: "Include Control, Option or Command in the shortcut."
            case .unavailable: "macOS could not assign this shortcut. Choose a different combination."
            }
        }
    }

    func install(action: @escaping () -> Void) -> Bool {
        do {
            try apply(activeConfiguration ?? .standard, action: action)
            return hotKey != nil
        } catch {
            return false
        }
    }

    func apply(_ configuration: TranslationShortcutConfiguration, action: @escaping () -> Void) throws {
        guard configuration.isValid else { throw RegistrationError.invalid }
        if configuration == activeConfiguration {
            self.action = action
            return
        }
        if !configuration.enabled {
            if let hotKey {
                let status = UnregisterEventHotKey(hotKey)
                guard status == noErr else { throw RegistrationError.unavailable(status) }
            }
            hotKey = nil
            activeID = nil
            activeConfiguration = configuration
            self.action = nil
            return
        }

        let target = GetApplicationEventTarget()
        if handler == nil {
            try installHandler(target)
        }
        let replacementID = nextID
        nextID &+= 1
        let key = EventHotKeyID(signature: signature, id: replacementID)
        var replacement: EventHotKeyRef?
        let status = RegisterEventHotKey(configuration.key.rawValue, carbonFlags(configuration.modifiers),
                                         key, target, UInt32(kEventHotKeyExclusive), &replacement)
        guard status == noErr, let replacement else { throw RegistrationError.unavailable(status) }
        if let hotKey {
            let unregister = UnregisterEventHotKey(hotKey)
            if unregister != noErr {
                UnregisterEventHotKey(replacement)
                throw RegistrationError.unavailable(unregister)
            }
        }
        hotKey = replacement
        activeID = replacementID
        activeConfiguration = configuration
        self.action = action
    }

    private func installHandler(_ target: EventTargetRef?) throws {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout.size(ofValue: identifier), nil, &identifier)
            guard result == noErr else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<SelectionShortcut>.fromOpaque(pointer).takeUnretainedValue()
            return MainActor.assumeIsolated {
                shortcut.handle(identifier)
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw RegistrationError.unavailable(status) }
    }

    private func handle(_ identifier: EventHotKeyID) -> OSStatus {
        guard identifier.signature == signature, identifier.id == activeID else { return OSStatus(eventNotHandledErr) }
        action?()
        return noErr
    }

    private func carbonFlags(_ modifiers: TranslationShortcutConfiguration.Modifiers) -> UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if modifiers.contains(.option) { flags |= UInt32(optionKey) }
        if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        return flags
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
