import AppKit
import SwiftUI

struct TranslationShortcutSettings: View {
    @ObservedObject var center: GlobalShortcutCenter
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected = NavewayShortcutAction.selection
    @ViewState private var draft = TranslationShortcutConfiguration.standard
    @ViewState private var recording = false
    @ViewState private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Global Shortcuts").font(.title2.bold())
            Picker("Action", selection: $selected) {
                ForEach(NavewayShortcutAction.allCases) { Text($0.title).tag($0) }
            }
            if center.active.contains(selected), let current = center.bindings[selected]?.label {
                Text("Active shortcut: \(current)").monospacedDigit()
            } else { Text("No active shortcut").foregroundStyle(.secondary) }
            Toggle("Enable global shortcut", isOn: $draft.enabled)
            if draft.enabled {
                HStack {
                    Button(recording ? "Cancel recording" : "Record shortcut…") {
                        if recording { stopRecording() } else { startRecording() }
                    }
                    if recording {
                        ShortcutRecorder(onKey: recorded, onCancel: stopRecording) { note = $0 }
                            .frame(width: 1, height: 1)
                        Text("Press a shortcut, or Escape to cancel.").font(.callout)
                    } else { Text(draft.label ?? "Choose modifiers").font(.headline) }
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
            if let note { Text(note).textSelection(.enabled) }
            else if let issue = center.errors[selected] { Text(issue).foregroundStyle(.secondary) }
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
        } catch { note = error.localizedDescription }
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let onKey: (TranslationShortcutConfiguration) -> Void
    let onCancel: () -> Void
    let onError: (String) -> Void

    final class KeyView: NSView {
        var receive: ((NSEvent) -> Void)?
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
        view.receive = { event in
            if event.keyCode == 53 { onCancel(); return }
            guard let key = TranslationShortcutConfiguration.Key(rawValue: UInt32(event.keyCode)) else {
                onError("Choose a letter, digit or F1–F12."); return
            }
            var modifiers: TranslationShortcutConfiguration.Modifiers = []
            if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
            if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
            if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
            guard modifiers.isValid else { onError("Include Control, Option or Command."); return }
            onKey(.init(enabled: true, key: key, modifiers: modifiers))
        }
    }
}
