import AppKit
import SwiftUI

struct TranslationShortcutSettings: View {
    @ObservedObject var center: GlobalShortcutCenter
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected: NavewayShortcutAction
    @ViewState private var draft = TranslationShortcutConfiguration.standard
    @ViewState private var recording = false
    @ViewState private var note: String?

    init(center: GlobalShortcutCenter, action: NavewayShortcutAction = .selection) {
        self.center = center
        _selected = ViewState(initialValue: action)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Global Shortcuts").font(.title2.bold())
            Picker("Action", selection: $selected) {
                ForEach(NavewayShortcutAction.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
            }
            if center.active.contains(selected), let current = center.bindings[selected]?.label {
                Text("Active shortcut: \(current)").monospacedDigit()
            } else { Text("No active shortcut").foregroundStyle(.secondary) }
            Toggle("Enable global shortcut", isOn: $draft.enabled)
            if draft.enabled {
                HStack {
                    Button(LocalizedStringKey(recording ? "Cancel recording" : "Record shortcut…")) {
                        if recording { stopRecording() } else { startRecording() }
                    }
                    if recording {
                        ShortcutKeyRecorder(onKey: recordKey)
                            .frame(width: 1, height: 1)
                        Text("Press a shortcut, or Escape to cancel.").font(.callout)
                    } else { (draft.label.map { Text(verbatim: $0) } ?? Text("Choose modifiers")).font(.headline) }
                }
                HStack {
                    Picker("Key", selection: $draft.key) {
                        ForEach(TranslationShortcutConfiguration.Key.allCases) { Text($0.label).tag($0) }
                    }.frame(width: 115)
                    Toggle("Control", isOn: modifier(.control))
                    Toggle("Option", isOn: modifier(.option))
                    Toggle("Shift", isOn: modifier(.shift))
                    Toggle("Command", isOn: modifier(.command))
                }.toggleStyle(.checkbox)
            }
            if selected == .silentField || selected == .silentSelection {
                Text("Replaces text in the focused app using installed Apple translation languages. Requires Accessibility access and macOS 26 or later.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if selected.recordingMode != nil {
                Text("Opens the recorder with this source selected. Review the target and audio before clicking Record.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if selected == .copyWindowText {
                Text("Copies the selected window’s text with Apple Vision without opening Quick OCR.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if selected == .clearScreenTextCollection {
                Text("Clears only the last OCR collection still on the clipboard. Other copied content is preserved.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if draft.enabled, let permission = selected.requiredPermission {
                NavewayPermissionNotice(permission: permission)
            }
            if let note {
                Text(LocalizedStringKey(note)).textSelection(.enabled)
            } else if let conflict = center.errors[selected] as? GlobalShortcutCenter.Conflict {
                Text("This shortcut is assigned to \(Text(LocalizedStringKey(conflict.action.title))). Choose a different combination.")
                    .foregroundStyle(.secondary)
            } else if let issue = center.errors[selected] {
                Text(LocalizedStringKey(issue.localizedDescription)).foregroundStyle(.secondary)
            }
            HStack {
                Button("Restore Default") {
                    stopRecording()
                    draft = selected.defaultBinding
                    save()
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action: save).disabled(!draft.isValid || recording)
            }
        }
        .padding(22).frame(width: 540)
        .onAppear { load() }
        .onChange(of: selected) { _, _ in load() }
        .onChange(of: draft.enabled) { _, value in if !value { stopRecording() } }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true; note = nil
        center.recordingChord = { value in recorded(value) }
    }

    private func recorded(_ value: TranslationShortcutConfiguration) {
        draft = value; stopRecording(); note = nil
    }

    private func recordKey(_ event: NSEvent) {
        if event.keyCode == 53 { stopRecording(); return }
        guard let key = TranslationShortcutConfiguration.Key(rawValue: UInt32(event.keyCode)) else {
            note = "Choose a letter, digit or F1–F12."
            return
        }
        let modifiers = TranslationShortcutConfiguration.Modifiers(eventFlags: event.modifierFlags)
        guard modifiers.isValid else { note = "Include Control, Option or Command."; return }
        recorded(.init(enabled: true, key: key, modifiers: modifiers))
    }

    private func stopRecording() { recording = false; center.recordingChord = nil }
    private func load() { stopRecording(); draft = center.bindings[selected] ?? selected.defaultBinding; note = nil }

    private func modifier(_ flag: TranslationShortcutConfiguration.Modifiers) -> Binding<Bool> {
        Binding(get: { draft.modifiers.contains(flag) }, set: {
            if $0 { draft.modifiers.insert(flag) } else { draft.modifiers.remove(flag) }
        })
    }

    private func save() {
        do {
            try center.apply(draft, to: selected)
            note = draft.enabled ? "Shortcut applied." : "Shortcut disabled."
        } catch { note = nil }
    }
}

struct ShortcutKeyRecorder: NSViewRepresentable {
    let onKey: (NSEvent) -> Void
    var onRegisteredShortcut: (() -> Void)? = nil

    final class KeyView: NSView {
        var receive: ((NSEvent) -> Void)?
        var onRegisteredShortcut: (() -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.makeFirstResponder(self) }
        override func keyDown(with event: NSEvent) { receive?(event) }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            receive?(event)
            return true
        }
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) {
        view.receive = onKey
        view.onRegisteredShortcut = onRegisteredShortcut
    }
}

extension TranslationShortcutConfiguration.Modifiers {
    init(eventFlags: NSEvent.ModifierFlags) {
        self = []
        if eventFlags.contains(.control) { insert(.control) }
        if eventFlags.contains(.option) { insert(.option) }
        if eventFlags.contains(.shift) { insert(.shift) }
        if eventFlags.contains(.command) { insert(.command) }
    }
}
