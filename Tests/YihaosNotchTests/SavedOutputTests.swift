import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Which saved files Stop and Undo may move to the Bin.
struct SavedOutputTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SavedOutput-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func write(_ name: String, _ text: String = "x") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aFileSavedOverItStays() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try write("out.jpg")
        let record = try #require(SavedOutput.record(url))
        #expect(record.removable() == [url])
        // Another file under the same name, as an app saving over it makes.
        try FileManager.default.removeItem(at: url)
        _ = try write("out.jpg", "mine")
        #expect(record.removable().isEmpty)
        // Gone: nothing to do.
        try FileManager.default.removeItem(at: url)
        #expect(record.removable().isEmpty)
    }

    @Test func aFolderGivesUpOnlyWhatItMade() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let batch = folder.appendingPathComponent("Converted to JPEG")
        let first = try write("Converted to JPEG/a.jpg")
        let second = try write("Converted to JPEG/sheets/b.csv")
        let record = try #require(SavedOutput.record(batch))
        // Untouched (Finder's view settings don't count): the whole folder.
        _ = try write("Converted to JPEG/.DS_Store")
        #expect(record.removable() == [batch])

        // Something of the user's put in it: only what was made, never the folder.
        _ = try write("Converted to JPEG/notes.txt", "mine")
        #expect(Set(record.removable()) == [first, batch.appendingPathComponent("sheets")])
        // And one of the files replaced as well.
        try FileManager.default.removeItem(at: first)
        _ = try write("Converted to JPEG/a.jpg", "mine")
        #expect(record.removable() == [batch.appendingPathComponent("sheets")])
        _ = try write("Converted to JPEG/sheets/c.csv", "mine")
        #expect(record.removable() == [second])
    }

    /// A folder that can't be listed (its permissions changed, say): what's in it is
    /// unknown, so it and everything in it stay.
    @Test func aFolderThatCantBeListedStays() throws {
        let batch = folder.appendingPathComponent("Converted to JPEG")
        let sheets = batch.appendingPathComponent("sheets")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: batch.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sheets.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = try write("Converted to JPEG/a.jpg")
        _ = try write("Converted to JPEG/sheets/b.csv")
        let record = try #require(SavedOutput.record(batch))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: batch.path)
        #expect(record.removable().isEmpty)

        // Only the inner folder: the rest can still go, never that folder.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: batch.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: sheets.path)
        #expect(record.removable() == [first])
        // Unlistable when it was saved: not claimed at all.
        let later = try #require(SavedOutput.record(batch))
        #expect(later.contents?["sheets"] == nil)
        #expect(later.removable() == [first])
    }

    @Test func stopLeavesAFileReplacedDuringTheBatch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let inputs = try (1...3).map { index in
            let url = folder.appendingPathComponent("in\(index).png")
            try writePNG(url)
            return url
        }
        let outcome = await Task {
            await ConvertService.run(inputs, to: .jpeg, combining: false, options: .init(),
                                     destination: .folder, folder: out.path) { done, fraction in
                // After the first lands: someone saves over it, then Stop is pressed.
                guard done == 1, fraction == 0 else { return }
                let landed = out.appendingPathComponent("in1.jpg")
                try? FileManager.default.removeItem(at: landed)
                try? Data("mine".utf8).write(to: landed)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value
        #expect(outcome.cancelled)
        #expect(outcome.saved.map(\.url.lastPathComponent) == ["in1.jpg"])
        #expect(outcome.saved.flatMap { $0.removable() }.isEmpty)
    }
}
