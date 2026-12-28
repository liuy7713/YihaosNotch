import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Synchronization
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

    /// Some apps save into the file that's there, which stays the same file.
    @Test func aFileWrittenIntoStays() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FileManager.default, batch = folder.appendingPathComponent("Converted to CSV")
        let longer = try write("Converted to CSV/a.csv"), later = try write("Converted to CSV/b.csv")
        let tagged = try write("Converted to CSV/c.csv")
        let record = try #require(SavedOutput.record(batch))
        try Data("mine".utf8).write(to: longer)
        // As long as it was, a minute on.
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: later.path)
        // What isn't in the file itself doesn't count, such as a tag.
        #expect(setxattr(tagged.path, "com.apple.metadata:kMDItemFinderComment", "x", 1, 0, 0) == 0)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tagged.path)
        #expect(record.removable() == [tagged])
        // Still the file that was made, to drag out of the result.
        #expect(!record.differences().hasOthers)
    }

    /// Two conversions, one of them stopped, or another app: whoever comes second at the same
    /// moment gets the next name, and nothing is replaced.
    @Test func aNameTakenAtTheSameMomentIsntReplaced() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = 8
        for round in 0..<40 {
            let into = folder.appendingPathComponent("out\(round)")
            try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            let made = try (0..<count).map { try write("\(round)-\($0)/a.jpg", "\($0)") }
            let places = Mutex<[Int: URL]>([:])
            DispatchQueue.concurrentPerform(iterations: count) { index in
                let place = try? ConvertService.moveUnique(made[index], into: into)
                places.withLock { $0[index] = place }
            }
            let landed = places.withLock { $0 }
            #expect(Set(landed.values).count == count)
            for (index, place) in landed { #expect(try String(contentsOf: place, encoding: .utf8) == "\(index)") }
        }
        // A link to nothing has the name too, though there's no file to be found there.
        let links = folder.appendingPathComponent("links"), last = try write("last/a.jpg")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: links.appendingPathComponent("a.jpg"),
                                                   withDestinationURL: folder.appendingPathComponent("nowhere"))
        #expect(try ConvertService.moveUnique(last, into: links).lastPathComponent == "a 2.jpg")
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

    @Test func aFoldersDifferencesAreFoundAtAnyDepth() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = folder.appendingPathComponent("Pages")
        for name in ["1.png", "2.png", "deep/er/3.png", "deep/er/4.png"] { _ = try write("Pages/\(name)") }
        let record = try #require(SavedOutput.record(pages))
        #expect(record.differences() == .init())
        // What macOS leaves there by itself isn't anyone's.
        _ = try write("Pages/deep/.DS_Store")
        try Data([0, 5, 0x16, 7, 0, 2]).write(to: pages.appendingPathComponent("._1.png"))
        #expect(record.differences() == .init())
        // Edited where it is, it's still the one that was made.
        let handle = try FileHandle(forWritingTo: pages.appendingPathComponent("1.png"))
        try handle.write(contentsOf: Data("edited".utf8))
        try handle.close()
        #expect(record.differences() == .init())

        _ = try write("Pages/deep/er/notes.txt")
        #expect(record.differences() == .init(added: ["deep/er/notes.txt"]) && record.differences().hasOthers)
        try FileManager.default.removeItem(at: pages.appendingPathComponent("deep/er/4.png"))
        try FileManager.default.removeItem(at: pages.appendingPathComponent("2.png"))
        try await Task.sleep(for: .milliseconds(20))
        _ = try write("Pages/2.png", "mine")
        #expect(record.differences() == .init(missing: ["deep/er/4.png"], added: ["deep/er/notes.txt"], replaced: ["2.png"]))
        // Only gone ones: what's left is all its own.
        #expect(!SavedOutput.Differences(missing: ["a"]).hasOthers)
    }

    /// A file or a whole folder made at the same moment as the one it takes the place of, however
    /// deep: the folder isn't handed over, and Undo leaves the other one alone.
    @Test(arguments: [0, 100_000]) func whatWasMadeAtTheSameMomentIsAnother(nanoseconds: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = folder.appendingPathComponent("Pages"), deep = pages.appendingPathComponent("deep")
        let inner = deep.appendingPathComponent("er/3.png")
        for name in ["1.png", "deep/2.png", "deep/er/3.png"] { _ = try write("Pages/\(name)") }
        var outcome = ConvertService.Outcome()
        outcome.landed(pages, from: SavedOutput.record(pages))
        outcome.made = [pages]
        outcome.converted = 3
        outcome.batch = true
        let output = ConvertOutput(outcome, target: .png), record = try #require(outcome.saved.first)
        #expect(await ConvertOutput.look(at: output) == .init())

        let other = try write("other.png", "mine")
        try makeAsOld(other, as: inner, nanoseconds: nanoseconds)
        #expect(rename(other.path, inner.path) == 0)
        var looked = output
        looked.changes = await ConvertOutput.look(at: output)
        #expect(looked.changes == .init(inside: [pages: .init(replaced: ["deep/er/3.png"])]))
        #expect(looked.available.isEmpty && looked.there == [pages])
        #expect(Set(record.removable()) == [pages.appendingPathComponent("1.png"), deep.appendingPathComponent("2.png")])

        // The folder it was in, for one with the same names.
        let aside = folder.appendingPathComponent("aside")
        _ = try write("new/2.png", "mine")
        let new = folder.appendingPathComponent("new")
        try makeAsOld(new, as: deep, nanoseconds: nanoseconds)
        #expect(rename(deep.path, aside.path) == 0 && rename(new.path, deep.path) == 0)
        looked.changes = await ConvertOutput.look(at: output)
        #expect(looked.changes == .init(inside: [pages: .init(replaced: ["deep"])]))
        #expect(looked.available.isEmpty)

        // And the one that was saved.
        let whole = folder.appendingPathComponent("whole")
        try FileManager.default.createDirectory(at: whole, withIntermediateDirectories: true)
        try makeAsOld(whole, as: pages, nanoseconds: nanoseconds)
        #expect(rename(pages.path, folder.appendingPathComponent("gone").path) == 0 && rename(whole.path, pages.path) == 0)
        #expect(await ConvertOutput.look(at: output) == .init(replaced: [pages]))
    }

    /// Names that look like macOS's own aren't enough.
    @Test func filesNamedLikeMacOSsOwnCount() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = folder.appendingPathComponent("Pages")
        _ = try write("Pages/1.png")
        let record = try #require(SavedOutput.record(pages))
        _ = try write("Pages/._1.png", "a secret")
        _ = try write("Pages/._other")
        _ = try write("Pages/.DS_Store/inside.txt")
        #expect(record.differences().added == ["._1.png", "._other", ".DS_Store"])
        #expect(record.removable() == [pages.appendingPathComponent("1.png")])
    }

    @Test func aFolderThatCantBeLookedIntoIsUnknown() throws {
        let pages = folder.appendingPathComponent("Pages"), deep = pages.appendingPathComponent("deep")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deep.path)
            try? FileManager.default.removeItem(at: folder)
        }
        _ = try write("Pages/deep/1.png")
        let record = try #require(SavedOutput.record(pages))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: deep.path)
        #expect(record.differences() == .init(isUnknown: true) && record.differences().hasOthers)
        // It couldn't be when it was saved: then it isn't known to be its own.
        #expect(SavedOutput.record(pages)?.differences().added == ["deep"])
    }

    /// Something can be put in a folder as soon as it's where it was saved, before that's noted.
    @Test func onlyWhatWasMadeIsClaimed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try write("work/Pages/1.png")
        _ = try write("work/Pages/deep/2.png")
        let made = folder.appendingPathComponent("work/Pages"), pages = folder.appendingPathComponent("Pages")
        let before = try #require(SavedOutput.record(made))
        try FileManager.default.moveItem(at: made, to: pages)
        _ = try write("Pages/deep/mine.png")
        var outcome = ConvertService.Outcome()
        outcome.landed(pages, from: before)
        let record = try #require(outcome.saved.first)
        #expect(outcome.known[pages] != nil && record.differences() == .init(added: ["deep/mine.png"]))
        #expect(!record.removable().contains(pages) && !record.removable().contains(pages.appendingPathComponent("deep")))
        // Another folder altogether by then: nothing of it is.
        try FileManager.default.removeItem(at: pages)
        _ = try write("Pages/1.png")
        var other = ConvertService.Outcome()
        other.landed(pages, from: before)
        #expect(other.saved.isEmpty && other.known.isEmpty)
    }

    enum Swapped: String, CaseIterable { case nothing, edited, file = "Pages/1.png", child = "Pages/deep/er/3.png", inner = "Pages/deep", whole = "Pages" }

    /// The same for one made at the same moment, which its date doesn't tell apart: put there
    /// between saving and noting what was saved, it's never the app's own.
    @Test(arguments: Swapped.allCases, [0, 100_000, 20_000_000])
    func whatTookItsPlaceAsItLandedIsntClaimed(_ swapped: Swapped, nanoseconds: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["1.png", "2.png", "deep/a.png", "deep/er/3.png", "deep/er/4.png"] { _ = try write("work/Pages/\(name)") }
        let placed = try ConvertService.save(folder.appendingPathComponent("work/Pages"), into: folder)
        let pages = placed.url
        #expect(pages == folder.appendingPathComponent("Pages", isDirectory: true) || pages.path == folder.path + "/Pages")
        switch swapped {
        case .nothing: break
        case .edited:
            let writing = try FileHandle(forWritingTo: pages.appendingPathComponent("1.png"))
            try writing.write(contentsOf: Data("edited".utf8))
            try writing.close()
        default: try swapForAnother(folder.appendingPathComponent(swapped.rawValue), nanoseconds: nanoseconds)
        }
        var outcome = ConvertService.Outcome()
        outcome.made = [pages]
        outcome.converted = 5
        outcome.landed(pages, from: placed.record)
        var output = ConvertOutput(outcome, target: .png)
        output.changes = await ConvertOutput.look(at: output)
        func paths(_ names: String...) -> Set<String> { Set(names.map { pages.path + "/" + $0 }) }
        let removable = Set(outcome.saved.flatMap { $0.removable() }.map(\.path))
        switch swapped {
        case .nothing, .edited:
            #expect(output.available == [pages] && removable == [pages.path])
        case .file:
            #expect(output.available.isEmpty && output.changes.inside[pages]?.added == ["1.png"])
            #expect(removable == paths("2.png", "deep"))
        case .child:
            #expect(output.available.isEmpty && output.changes.inside[pages]?.added == ["deep/er/3.png"])
            #expect(removable == paths("1.png", "2.png", "deep/a.png", "deep/er/4.png"))
        case .inner:
            #expect(output.available.isEmpty && output.changes.inside[pages]?.added == ["deep"])
            #expect(removable == paths("1.png", "2.png"))
        case .whole:
            #expect(outcome.known.isEmpty && outcome.saved.isEmpty)
            #expect(output.available.isEmpty && output.toShow == [pages])
            #expect(output.changesText == "Pages may have been replaced as it was saved, so it can't be dragged from here.")
        }
    }

    /// Without knowing what was made, or where it's come from another disk, nothing is claimed.
    @Test func whatCantBeToldIsntClaimed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try write("a.jpg"), made = try #require(SavedOutput.record(file))
        var outcome = ConvertService.Outcome()
        outcome.landed(file, from: nil)
        #expect(outcome.known.isEmpty && outcome.saved.isEmpty)
        let id = made.identity
        let elsewhere = SavedOutput(url: file, identity: .init(device: id.device + 1, inode: id.inode, born: id.born,
                                                               bornNanoseconds: id.bornNanoseconds, isFolder: false),
                                    writing: made.writing, contents: nil)
        outcome.landed(file, from: elsewhere)
        #expect(outcome.known.isEmpty && outcome.saved.isEmpty && made.only(elsewhere) == nil)
        outcome.landed(file, from: made)
        #expect(outcome.known.count == 1 && outcome.saved == [made])
        // Gone by then.
        try FileManager.default.removeItem(at: file)
        var gone = ConvertService.Outcome()
        gone.landed(file, from: made)
        #expect(gone.known.isEmpty && gone.saved.isEmpty)
        // A folder that can't be listed where it is now: it's the one, with nothing in it claimed.
        _ = try write("work/Pages/1.png")
        let pages = try ConvertService.save(folder.appendingPathComponent("work/Pages"), into: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: pages.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pages.url.path) }
        var locked = ConvertService.Outcome()
        locked.landed(pages.url, from: pages.record)
        #expect(locked.known[pages.url] != nil && locked.saved.isEmpty)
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
