import AppKit
import CoreGraphics
import Foundation

enum ScreenCapture {
    enum Mode: String, CaseIterable, Identifiable {
        case region = "Region"
        case window = "Window"
        case screen = "Display"

        var id: Self { self }

        var arguments: [String] {
            switch self {
            case .region: ["-i", "-s"]
            case .window: ["-i", "-w"]
            case .screen: []
            }
        }
    }

    /// A nil result means the user finished the selection without taking a screenshot.
    static func capture(_ mode: Mode, displayID: CGDirectDisplayID? = nil) async throws -> Data? {
        if mode == .screen {
            return try await captureDisplay(displayID ?? CGMainDisplayID())
        }
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        let destination = directory.appendingPathComponent("capture.png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = mode.arguments + ["-x", "-t", "png", destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        return try captureResult(at: destination, status: status, mode: mode, hasAccess: CGPreflightScreenCaptureAccess)
    }

    @MainActor
    private static func captureDisplay(_ id: CGDirectDisplayID) async throws -> Data {
        guard let target = CaptureDisplay.connected().first(where: { $0.id == id }) else { throw DisplayCaptureError.removed }
        let source = try await PinnedDisplayCapture(display: target)
        let image = try await source.image(in: target.fullRect)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw DisplayCaptureError.noImage
        }
        return png
    }

    static func captureResult(at destination: URL, status: Int32, mode: Mode, hasAccess: () -> Bool) throws -> Data? {
        if FileManager.default.fileExists(atPath: destination.path) {
            let image = try Data(contentsOf: destination)
            if !image.isEmpty { return image }
        }
        if status != 0 && !hasAccess() {
            throw CaptureError.permission
        }
        if mode == .screen { throw CaptureError.noImage(status) }
        return nil
    }

    private enum CaptureError: LocalizedError {
        case permission
        case noImage(Int32)

        var errorDescription: String? {
            switch self {
            case .permission:
                "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            case .noImage(let status):
                "The display capture produced no image (exit status \(status))."
            }
        }
    }
}
