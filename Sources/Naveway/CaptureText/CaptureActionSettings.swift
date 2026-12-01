import AppKit
import SwiftUI

struct CaptureActionSettings: View {
    let current: PostCapturePlan
    let save: (PostCapturePlan) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft = PostCapturePlan()
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("After Capture").font(.title2.bold())
            Text("Enabled actions run from top to bottom after a screenshot or completed live scroll.")
                .foregroundStyle(.secondary)
            if draft.steps.isEmpty { Text("Preview only").font(.headline) }
            ForEach(Array(draft.steps.enumerated()), id: \.element) { index, action in
                HStack {
                    Text("\(index + 1). \(action.title)")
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
                    Button(step.title) { draft.steps.append(step) }
                }
            }.fixedSize().disabled(draft.steps.count == PostCaptureStep.allCases.count)
            if draft.steps.contains(.save) {
                Button("Choose save folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false; panel.canCreateDirectories = true
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { draft.folder = try CaptureSaveFolder(url); error = nil } catch { self.error = error.localizedDescription }
                }
                Text(draft.folder?.displayPath ?? "Choose a destination before applying.").font(.caption).textSelection(.enabled)
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            HStack {
                Button("Reset to Preview") { draft = PostCapturePlan() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do { try save(draft); dismiss() } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(draft.steps.contains(.save) && draft.folder == nil)
            }
        }.padding(22).frame(width: 450).onAppear { draft = current }
    }
}
