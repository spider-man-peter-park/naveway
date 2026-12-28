import AppKit
import UniformTypeIdentifiers

/// Cross-process checks use fresh pasteboards with names private to a single run.
@MainActor
enum CapturePasteCheck {
    static let argument = "--capture-check-paste"

    private struct Boards {
        let text: NSPasteboard
        let images: [NSPasteboard]

        init(_ id: UUID) {
            func board(_ kind: String) -> NSPasteboard {
                NSPasteboard(name: .init("Naveway.CaptureCheck.\(id.uuidString).\(kind)"))
            }
            text = board("text")
            images = CaptureResolution.allCases.map { board($0.rawValue) }
        }

        func release() {
            text.releaseGlobally()
            images.forEach { $0.releaseGlobally() }
        }
    }

    static func matches(_ text: String) -> Bool {
        text.filter { !$0.isWhitespace }.uppercased() == "NAVEWAY2026"
    }

    static func run(combined: Data, label: Data, scale: CGFloat) async throws -> [String: Any] {
        let id = UUID()
        let boards = Boards(id)
        defer { boards.release() }
        for (resolution, board) in zip(CaptureResolution.allCases, boards.images) {
            _ = try await CaptureExport.copyJPEG(options: .init(resolution: resolution), to: board) { combined }
        }

        let copy = ScreenTextCopy()
        let output = try await copy.copy(label, to: boards.text, allowsProgress: false)
        guard matches(output.combined), let executable = Bundle.main.executableURL else {
            throw CaptureExport.Failure.unreadable
        }

        let receiver = Process()
        receiver.executableURL = executable
        receiver.arguments = [argument, id.uuidString, String(Double(scale))]
        receiver.standardOutput = FileHandle.nullDevice
        try receiver.run()
        defer { if receiver.isRunning { receiver.terminate() } }
        for _ in 0..<150 where receiver.isRunning { try await Task.sleep(for: .milliseconds(30)) }
        guard !receiver.isRunning, receiver.terminationStatus == 0 else { throw CaptureExport.Failure.clipboardWrite }
        return ["jpegPastes": boards.images.count, "ocrPaste": true, "privateBoards": true,
                "attachmentSizesMatch": true, "sourceScale": scale]
    }

    static func receive(_ arguments: [String]) -> Bool {
        guard arguments.count == 3, arguments.first == argument, let id = UUID(uuidString: arguments[1]),
              let scale = Double(arguments[2]), [1.0, 2.0].contains(scale) else { return false }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let boards = Boards(id)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        editor.isRichText = false
        guard editor.readSelection(from: boards.text, type: .string), matches(editor.string) else { return false }

        for (resolution, board) in zip(CaptureResolution.allCases, boards.images) {
            let rasterScale = switch resolution {
            case .original: scale
            case .points: 1.0
            case .half: scale / 2
            }
            let size = CaptureCheckPanel.extent.size
            let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
            let view = NSTextView(frame: editor.frame)
            view.isRichText = true
            view.importsGraphics = true
            guard let bytes = board.data(forType: jpeg), let bitmap = NSBitmapImageRep(data: bytes),
                  bitmap.pixelsWide == Int(size.width * rasterScale), bitmap.pixelsHigh == Int(size.height * rasterScale),
                  view.readSelection(from: board), view.attributedString().length > 0,
                  let attachment = view.attributedString().attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
                  let bounds = attachment.attachmentCell?.cellSize() else { return false }
            let pointScale = resolution == .original ? 1.0 : rasterScale
            guard abs(bounds.width - size.width * pointScale) < 1, abs(bounds.height - size.height * pointScale) < 1 else {
                return false
            }
        }
        return true
    }
}
