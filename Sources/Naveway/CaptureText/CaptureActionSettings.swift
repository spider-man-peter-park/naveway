import AppKit
import SwiftUI

struct CaptureActionSettings: View {
    let current: PostCapturePlan
    let save: (PostCapturePlan) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptureSaveFolder.manualKey) private var manualFolderData = Data()
    @ViewState private var draft = PostCapturePlan()
    @ViewState private var error: String?
    @ViewState private var editingSaveSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("After Capture").font(.title2.bold())
            Text("Enabled actions run from top to bottom after a screenshot or completed live scroll.")
                .foregroundStyle(.secondary)
            if draft.steps.isEmpty { Text("Preview only").font(.headline) }
            ForEach(Array(draft.steps.enumerated()), id: \.element) { index, action in
                HStack {
                    Text("\(index + 1). \(Text(LocalizedStringKey(action.title)))")
                    Spacer()
                    Button("Move up", systemImage: "chevron.up") { draft.steps.swapAt(index, index - 1) }
                        .labelStyle(.iconOnly).disabled(index == 0)
                    Button("Move down", systemImage: "chevron.down") { draft.steps.swapAt(index, index + 1) }
                        .labelStyle(.iconOnly).disabled(index == draft.steps.count - 1)
                    Button("Remove", systemImage: "minus.circle") { draft.steps.remove(at: index) }
                        .labelStyle(.iconOnly)
                }
            }
            Menu("Add action") {
                ForEach(PostCaptureStep.allCases.filter { !draft.steps.contains($0) }) { step in
                    Button(LocalizedStringKey(step.title)) { draft.steps.append(step) }
                }
            }.fixedSize().disabled(draft.steps.count == PostCaptureStep.allCases.count)
            if draft.steps.contains(.copyJPEG) {
                GroupBox("Copy JPEG") {
                    CaptureJPEGControls(options: Binding(
                        get: { draft.jpegCopy ?? CaptureJPEGOptions() },
                        set: { draft.jpegCopy = $0 }
                    ))
                }
            }
            if draft.steps.contains(.save) {
                Button("Choose Automatic Save Folder…") {
                    do {
                        if let folder = try CaptureSaveFolder.chooseFolder(startingAt: draft.folder) {
                            draft.folder = folder
                            error = nil
                        }
                    } catch { self.error = error.localizedDescription }
                }
                if let folder = draft.folder {
                    CaptureSaveFolderLocation(folder: folder)
                } else {
                    Text("Choose a destination before applying.").font(.caption)
                }
                if let automatic = draft.automaticSaveFolder, let manual = CaptureSaveFolder.load(manualFolderData) {
                    CaptureSameSaveFolderNotice(automatic: automatic, manual: manual)
                }
                Button("Save Settings…") { editingSaveSettings = true }
            }
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            HStack {
                Button("Reset to Preview") { draft = PostCapturePlan() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do { try save(draft); dismiss() } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(draft.steps.contains(.save) && draft.folder == nil)
            }
        }.padding(22).frame(width: 450).onAppear { draft = current }
            .navewaySheet(isPresented: $editingSaveSettings) { CaptureSaveSettings(automaticFolder: draft.automaticSaveFolder) }
    }
}

struct CaptureSaveSettings: View {
    let automaticFolder: CaptureSaveFolder?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptureFilenameTemplate.key) private var template = ""
    @AppStorage(CaptureSaveFolder.manualKey) private var manualFolderData = Data()
    @ViewState private var draft = ""
    @ViewState private var manualFolder: CaptureSaveFolder?
    @ViewState private var error: String?
    @ViewState private var exampleDate = Date.now
    @ViewState private var exampleID = UUID()

    private var preview: String? {
        if draft.trimmingCharacters(in: .whitespaces).isEmpty { return "Naveway Capture.png" }
        return CaptureFilenameTemplate.filename(draft, format: .png, date: exampleDate, identifier: exampleID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Screenshot Save Settings").font(.title2.bold())
            GroupBox("Manual Save Folder") {
                VStack(alignment: .leading, spacing: 6) {
                    if let manualFolder {
                        CaptureSaveFolderLocation(folder: manualFolder)
                    } else {
                        Text("Save Panel Default").font(.caption)
                    }
                    HStack {
                        Button("Choose Manual Save Folder…") {
                            do {
                                if let folder = try CaptureSaveFolder.chooseFolder(startingAt: manualFolder) {
                                    manualFolder = folder
                                    error = nil
                                }
                            } catch { self.error = error.localizedDescription }
                        }
                        if manualFolder != nil {
                            Button("Use Save Panel Default") { manualFolder = nil; error = nil }
                        }
                    }
                    if let automaticFolder, let manualFolder {
                        CaptureSameSaveFolderNotice(automatic: automaticFolder, manual: manualFolder)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            TextField("Filename template", text: $draft, prompt: Text("Naveway Capture"))
            Text("Use {date}, {time}, or {id} for manual and automatic saves. Naveway adds the file extension.")
                .foregroundStyle(.secondary)
            if let preview {
                Text("Preview: \(preview)").textSelection(.enabled)
            } else {
                Text("Use a valid filename and only the supported placeholders.").foregroundStyle(.secondary)
            }
            Text("Quick Save uses the manual folder. Quick and automatic saves add a number if the filename is taken.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            HStack {
                Button("Restore Default") { draft = "" }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction).disabled(preview == nil)
            }
        }
        .padding(22).frame(width: 450)
        .onAppear {
            draft = template
            manualFolder = CaptureSaveFolder.load(manualFolderData)
        }
    }

    private func apply() {
        guard preview != nil else { return }
        do {
            manualFolderData = try manualFolder.map { try JSONEncoder().encode($0) } ?? Data()
            template = draft.trimmingCharacters(in: .whitespaces)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct CaptureSaveFolderLocation: View {
    private struct Lookup {
        let folder: CaptureSaveFolder
        let path: String?
    }

    let folder: CaptureSaveFolder
    @ViewState private var lookup: Lookup?

    var body: some View {
        let current = lookup.flatMap { $0.folder == folder ? $0 : nil }
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: current?.path ?? folder.displayPath).textSelection(.enabled)
            if let current, current.path == nil {
                Text("Choose the save folder again.").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .task(id: folder) {
            let resolved = await Task.detached(priority: .utility) { [folder] in try? folder.resolve() }.value
            if !Task.isCancelled { lookup = Lookup(folder: folder, path: resolved?.path) }
        }
    }
}

private struct CaptureSameSaveFolderNotice: View {
    private struct Folders: Equatable, Sendable {
        let automatic: CaptureSaveFolder
        let manual: CaptureSaveFolder
    }

    let automatic: CaptureSaveFolder
    let manual: CaptureSaveFolder
    @ViewState private var matchingFolders: Folders?

    var body: some View {
        let folders = Folders(automatic: automatic, manual: manual)
        VStack(alignment: .leading, spacing: 0) {
            if matchingFolders == folders {
                Label("Automatic and manual saves use the same folder.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: folders) {
            let matches = await Task.detached(priority: .utility) {
                guard let automatic = try? folders.automatic.resolve(), let manual = try? folders.manual.resolve() else {
                    return false
                }
                return CaptureSaveFolder.sameDirectory(automatic, manual)
            }.value
            guard !Task.isCancelled else { return }
            matchingFolders = matches ? folders : nil
        }
    }
}

extension CaptureSaveFolder {
    @MainActor
    static func chooseFolder(startingAt current: Self?, savingCurrentCapture: Bool = false) throws -> Self? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if savingCurrentCapture {
            let preferences = NavewayPreferences.shared
            panel.prompt = preferences.text("Save Here")
            panel.message = preferences.text("Save this screenshot here and use the folder for future automatic saves.")
        }
        if let current, let directory = try? current.resolve() { panel.directoryURL = directory }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try Self(url)
    }
}

struct CaptureSelectionSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(RegionSelectionOutline.patternKey) private var pattern = RegionSelectionOutline.Pattern.solid
    @AppStorage(RegionSelectionOutline.colorKey) private var rgb = RegionSelectionOutline.defaultColor
    @AppStorage(CaptureRegionSettings.hintsKey) private var showsHints = true
    @ViewState private var draft: String?

    private var outline: RegionSelectionOutline { .init(pattern: pattern, rgb: rgb) }
    private var invalid: Bool { draft.map { RegionSelectionOutline.parseHex($0) == nil } ?? false }

    private var color: Binding<Color> {
        Binding(get: { Color(nsColor: outline.color) }, set: { newColor in
            if let sample = MeasurementPixels.Sample(color: NSColor(newColor)) {
                draft = nil
                rgb = sample.packedRGB
            }
        })
    }

    private var hex: Binding<String> {
        Binding(get: { draft ?? outline.hex }, set: { text in
            draft = text
            if let value = RegionSelectionOutline.parseHex(text) { rgb = value }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Outline Style", selection: $pattern) {
                ForEach(RegionSelectionOutline.Pattern.allCases) { option in
                    Text(LocalizedStringKey(option.rawValue)).tag(option)
                }
            }.pickerStyle(.segmented)
            HStack {
                ColorPicker("Outline Color", selection: color, supportsOpacity: false)
                Spacer()
                TextField("Hex Color", text: hex)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 100)
                    .onSubmit { if !invalid { draft = nil } }
                    .onExitCommand { draft = nil }
            }
            if invalid {
                Text("Enter six hex digits, such as #165CA8.").font(.caption).foregroundStyle(.red)
            }
            SelectionOutlinePreview(outline: outline)
                .frame(height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Preview")
                .accessibilityValue(Text(LocalizedStringKey(pattern.rawValue)) + Text(verbatim: " " + outline.hex))
            Toggle("Show Capture Hints", isOn: $showsHints)
                .help("Show instructions when selecting a region or windows. Warnings and measurements always stay visible.")
            HStack {
                Button("Restore Default Outline") {
                    draft = nil
                    pattern = .solid
                    rgb = RegionSelectionOutline.defaultColor
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(invalid)
            }
        }
        .padding(22)
        .frame(width: 390)
    }
}

private struct SelectionOutlinePreview: NSViewRepresentable {
    let outline: RegionSelectionOutline

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.outline = outline
        view.needsDisplay = true
    }

    final class Surface: NSView {
        var outline = RegionSelectionOutline()

        override func draw(_ dirtyRect: NSRect) {
            NSColor(white: 0.91, alpha: 1).setFill()
            bounds.fill()
            NSColor(white: 0.18, alpha: 1).setFill()
            NSRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height).fill()
            outline.draw(in: bounds.insetBy(dx: 22, dy: 18))
        }
    }
}
