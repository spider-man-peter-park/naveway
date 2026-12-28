import AppKit
import SwiftUI

struct OCRServicesRequest: Identifiable {
    let id = UUID()
    let selectedID: String
}

struct OCRPreferencesPane: View {
    @Binding var services: OCRServicesRequest?

    var body: some View {
        Form {
            Section("OCR service") {
                Button("Manage OCR Services…") { services = OCRServicesRequest(selectedID: "") }
                Text("Quick OCR starts with Apple Vision on this Mac. Only a service you select receives images for recognition.")
                    .font(.caption).foregroundStyle(.secondary)
                OCRServiceOptions()
                Text("Naveway uses line positions from the service to reconstruct paragraphs. Without positions, it keeps the original line breaks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Apple Vision") { OCRVisionOptions() }
            Section("Quick OCR") { QuickOCROptions(showsScreenOptions: false) }
            Section("Screen Text Options") {
                ScreenTextCopyOptions()
                Text("Each copy adds a new line. Copying something else starts a new collection. Turning this off keeps the clipboard.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navewaySettingsForm()
        .navewaySheet(item: $services) { request in
            VStack(spacing: 0) {
                HStack {
                    Text("OCR Services").font(.headline)
                    Spacer()
                    Button("Done") { services = nil }.keyboardShortcut(.cancelAction)
                }.padding(12)
                Divider()
                BobPluginsWorkspace(scope: .ocr, selectedID: request.selectedID)
            }
            .frame(minWidth: 660, minHeight: 435)
        }
    }
}

struct OCRVisionOptions: View {
    private var settings = OCRProcessingPreferences()

    var body: some View {
        Picker("Recognition Mode", selection: settings.$mode) {
            ForEach(ImageTextRecognition.Mode.allCases) { option in Text(LocalizedStringKey(option.rawValue)).tag(option) }
        }
        Toggle("Reconstruct Paragraphs", isOn: settings.$paragraphs)
    }
}

struct OCRServiceOptions: View {
    private var settings = OCRProcessingPreferences()

    var body: some View {
        Picker("Service Text Layout", selection: Binding<BobOCRLayout.TextStyle>(get: {
            .init(provider: settings.providerParagraphs, local: settings.localParagraphs)
        }, set: { choice in
            settings.providerParagraphs = choice == .provider
            settings.localParagraphs = choice == .local
        })) {
            ForEach(BobOCRLayout.TextStyle.allCases, id: \.self) { choice in
                Text(LocalizedStringKey(choice.rawValue)).tag(choice)
            }
        }
    }
}

struct QuickOCROptions: View {
    @AppStorage(QuickOCRConfiguration.appendKey) private var append = false
    @AppStorage(QuickOCRConfiguration.autoCopyKey) private var autoCopy = false
    @AppStorage(SpeechPlayback.automaticKey) private var autoRead = false
    var showsScreenOptions = true

    var body: some View {
        Toggle("Append OCR", isOn: $append)
        Toggle("Automatically Copy OCR Results", isOn: $autoCopy)
        Toggle("Automatically Read OCR Text", isOn: $autoRead)
        if showsScreenOptions { ScreenTextCopyOptions() }
    }
}

struct ScreenTextCopyOptions: View {
    @ObservedObject var copy: ScreenTextCopy = .shared
    var board: NSPasteboard = .general
    @AppStorage(ScreenTextCopy.accumulateKey) private var accumulate = false
    @AppStorage(ScreenTextCopy.preserveLinesKey) private var preserveLines = true
    @AppStorage(ScreenTextCopy.showsProgressKey) private var showsProgress = ScreenTextCopy.showsProgressByDefault

    var body: some View {
        Toggle("Preserve Line Breaks", isOn: $preserveLines)
        Toggle("Show Progress When Copying Screen Text", isOn: $showsProgress)
        Toggle("Accumulate Screen and Window Text", isOn: Binding(get: { accumulate }, set: { enabled in
            copy.resetCollection()
            accumulate = enabled
        }))
        .disabled(copy.isRecognizing)
        if accumulate, let current = copy.collection(on: board) {
            Button("Clear Collected OCR Text (\(current.count))", role: .destructive) {
                copy.clear(current, on: board)
            }
            .disabled(copy.isRecognizing)
        }
    }
}
