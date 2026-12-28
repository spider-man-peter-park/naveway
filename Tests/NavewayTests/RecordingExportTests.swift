import AppKit
import Foundation
import Testing
@testable import Naveway

struct RecordingExportTests {
    private let files = FileManager.default

    private func withDraft(_ ext: String = "mp4",
                           body: (RecordingDrafts, RecordingDrafts.Entry, URL) throws -> Void) throws {
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root.appending(path: "drafts"),
                                     filename: ext == "m4a" ? "Naveway Audio.m4a" : "Naveway Recording.mp4")
        let file = try drafts.create(format: VideoRecordingFormat(rawValue: ext))
        try Data([1, 2, 3]).write(to: file)
        let folder = root.appending(path: "destination", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try body(drafts, #require(drafts.entries().first), folder.appending(path: "测试 #1." + ext))
        let remaining = try files.contentsOfDirectory(atPath: folder.path)
        #expect(!remaining.contains { $0.hasPrefix(".naveway-") })
    }

    @Test func changesToAnApprovedRecordingDestinationPreserveTheDraftAndOtherFile() throws {
        for ext in ["mov", "mp4", "m4a"] {
            for change in ["create", "edit", "replace", "delete", "redirect"] {
                try withDraft(ext) { drafts, entry, output in
                    if change != "create" { try Data([4, 5, 6]).write(to: output) }
                    let selected = try drafts.destinationForSave(output)
                    let updated = Data([7, 8, 9])
                    switch change {
                    case "delete": try files.removeItem(at: output)
                    case "replace": try updated.write(to: output, options: .atomic)
                    case "redirect":
                        try files.removeItem(at: output)
                        try files.createSymbolicLink(at: output, withDestinationURL: entry.id)
                    default: try updated.write(to: output)
                    }
                    #expect(throws: CaptureExport.Failure.destinationChanged) {
                        try drafts.export(entry, to: selected)
                    }
                    #expect(entry.isCurrent && drafts.entries() == [entry])
                    #expect(try Data(contentsOf: entry.id) == Data([1, 2, 3]))
                    switch change {
                    case "delete": #expect(!files.fileExists(atPath: output.path))
                    case "redirect": #expect(try files.destinationOfSymbolicLink(atPath: output.path) == entry.id.path)
                    default: #expect(try Data(contentsOf: output) == updated)
                    }
                }
            }
        }
    }

    @Test func savingMultipleBlocksKeepsTheFinalPartialBlock() throws {
        try withDraft("mov") { drafts, original, output in
            var movie = Data(repeating: 0x01, count: 1024 * 1024)
            movie.append(Data(repeating: 0x02, count: 1024 * 1024))
            movie.append(contentsOf: [0x80, 0xff, 0x00])
            try movie.write(to: original.id)
            let entry = try #require(drafts.entries().first)
            let saved = try drafts.export(entry, to: drafts.destinationForSave(output))
            #expect(saved.outcome == .saved && saved.file.isCurrent && drafts.entries().isEmpty)
            #expect(try Data(contentsOf: output) == movie)
        }
    }

    @Test func replacingTheChosenFolderCannotRedirectARecording() throws {
        try withDraft { drafts, entry, output in
            let selected = try drafts.destinationForSave(output)
            let folder = output.deletingLastPathComponent()
            try files.moveItem(at: folder, to: folder.deletingLastPathComponent().appending(path: "original"))
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            #expect(throws: CaptureExport.Failure.destinationChanged) {
                try drafts.export(entry, to: selected)
            }
            #expect(entry.isCurrent && !files.fileExists(atPath: output.path))
        }
    }

    @Test func aSecondSaveToTheSameReviewedLocationCannotRemoveAnotherDraft() throws {
        try withDraft { drafts, first, output in
            let second = try drafts.create(format: .mov)
            try Data([7, 7]).write(to: second)
            let other = try #require(drafts.entries().first { $0.id == second })
            try Data([0]).write(to: output)
            let selected = try drafts.destinationForSave(output)
            let result = try drafts.export(first, to: selected)
            #expect(throws: CaptureExport.Failure.destinationChanged) {
                try drafts.export(other, to: selected)
            }
            #expect(result.file.isCurrent && other.isCurrent && drafts.entries() == [other])
            #expect(try Data(contentsOf: output) == Data([1, 2, 3]))
        }
    }

    @Test func restoringTheTimestampCannotHideAChangeToTheSelectedRecording() throws {
        try withDraft("m4a") { drafts, _, output in
            let file = try #require(drafts.first())
            let time = Date(timeIntervalSince1970: 1700000000)
            try files.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
            let chosen = try #require(drafts.entries().first)
            try Data([9, 9, 9]).write(to: file)
            try files.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
            #expect(!chosen.isCurrent)
            #expect(throws: RecordingDrafts.Changed.self) {
                try drafts.save(chosen, to: output)
            }
            #expect(!files.fileExists(atPath: output.path))
            #expect(try Data(contentsOf: file) == Data([9, 9, 9]))
        }
    }

    @MainActor @Test func cancellingBeforeCopyDoesNotTouchTheDestinationOrPasteboard() async throws {
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root.appending(path: "drafts"))
        try Data([1]).write(to: drafts.create())
        let output = root.appending(path: "existing.mp4")
        try Data([2]).write(to: output)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)
        let revision = board.changeCount
        let original = try #require(drafts.entries().first)
        let export = RecordingExport()
        let work = Task { @MainActor in
            try await export.save(original, from: drafts, to: output, copyTo: board)
        }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(!export.isSaving && !export.cancelling && original.isCurrent)
        #expect(try Data(contentsOf: output) == Data([2]))
        #expect(board.changeCount == revision && board.string(forType: .string) == "keep")
        let saved = try await export.save(original, from: drafts, to: output, copyTo: board)
        #expect(saved.recording.file.isCurrent && saved.recording.feedback == .copied)
        #expect(!original.isCurrent && !export.isSaving)
    }

    @MainActor @Test func automaticCopyRespectsANewerClipboardAndManualCopyStillWorks() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try withDraft("mov") { drafts, entry, output in
            let result = try drafts.export(entry, to: drafts.destinationForSave(output))
            let saved = SavedRecording(result.file)
            let revision = board.changeCount
            board.clearContents()
            board.setString("new copy", forType: .string)
            let current = board.changeCount
            saved.copy(to: board, ifUnchanged: revision)
            #expect(board.changeCount == current && board.string(forType: .string) == "new copy")
            #expect(saved.feedback == .clipboardChanged)
            saved.copy(to: board)
            #expect(saved.feedback == .copied)
            #expect(board.string(forType: .fileURL) == result.file.url.absoluteString)
        }
    }
}
