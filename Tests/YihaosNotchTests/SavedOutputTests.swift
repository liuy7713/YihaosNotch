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
        // As long as it was, right after.
        try Data("y".utf8).write(to: later)
        // What isn't in the file itself doesn't count, such as a tag.
        #expect(setxattr(tagged.path, "com.apple.metadata:kMDItemFinderComment", "x", 1, 0, 0) == 0)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tagged.path)
        #expect(record.removable() == [tagged])
        // Still the file that was made, to drag out of the result.
        #expect(!record.differences().hasOthers)
    }

    /// As quick as can be, and as long as it was: a file by itself, and one deep in a folder,
    /// which then stays with everything it's in.
    @Test func aQuickEditOfTheSameLengthStays() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for round in 0..<20 {
            let file = try write("\(round)/a.csv", "1111"), pages = folder.appendingPathComponent("\(round)/Pages")
            let one = try write("\(round)/Pages/1.png", "1111"), deep = try write("\(round)/Pages/deep/2.png", "1111")
            let other = try write("\(round)/Pages/deep/3.png", "1111")
            let record = try #require(SavedOutput.record(file)), all = try #require(SavedOutput.record(pages))
            #expect(record.removable() == [file] && all.removable() == [pages])
            for edited in [file, deep] {
                let handle = try FileHandle(forWritingTo: edited)
                try handle.write(contentsOf: Data("2222".utf8))
                try handle.close()
            }
            #expect(record.removable().isEmpty)
            #expect(Set(all.removable()) == [one, other])
        }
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

    /// The same on disks where a file can't be moved to a name only if that's free, with another
    /// app that makes its own there by the name it wants, as fast as it can.
    @Test(arguments: [ENOTSUP, EOPNOTSUPP, EXDEV]) func nothingIsReplacedWhereItCantBeMoved(problem: Int32) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = 8
        for round in 0..<30 {
            let into = folder.appendingPathComponent("out\(round)")
            try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            let made = try (0..<count).map { index in
                // Half of them folders.
                index % 2 == 0 ? try write("\(round)-\(index)/a.jpg", "\(index)")
                    : try write("\(round)-\(index)/a.jpg/deep/1.png", "\(index)").deletingLastPathComponent().deletingLastPathComponent()
            }
            let places = Mutex<[Int: ConvertService.Placed]>([:]), theirs = Mutex<[URL]>([])
            DispatchQueue.concurrentPerform(iterations: count * 2) { index in
                guard index < count else {
                    let url = into.appendingPathComponent(index % 2 == 0 ? "a.jpg" : "a \(index - count + 1).jpg")
                    let file = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                    guard file >= 0 else { return }
                    _ = "theirs".withCString { Darwin.write(file, $0, 6) }
                    close(file)
                    theirs.withLock { $0.append(url) }
                    return
                }
                let place = try? ConvertService.land(made[index], into: into, mover: { _, _ in problem })
                places.withLock { $0[index] = place }
            }
            let landed = places.withLock { $0 }, others = theirs.withLock { $0 }
            #expect(landed.count == count && Set(landed.values.map(\.url.path) + others.map(\.path)).count == count + others.count)
            for (index, place) in landed {
                let file = index % 2 == 0 ? place.url : place.url.appendingPathComponent("deep/1.png")
                #expect(try String(contentsOf: file, encoding: .utf8) == "\(index)")
                #expect(!FileManager.default.fileExists(atPath: made[index].path))
                #expect(try #require(place.record).removable().map(\.path) == [place.url.path])
            }
            for url in others { #expect(try String(contentsOf: url, encoding: .utf8) == "theirs") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: into.path).count == count + others.count)
        }
    }

    /// Everything there is in a folder, asked of the system itself.
    private func listed(_ folder: URL) throws -> [String: String] {
        let listing = try #require(opendir(folder.path))
        defer { closedir(listing) }
        var found: [String: String] = [:]
        while let entry = readdir(listing) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }
            guard name != ".", name != ".." else { continue }
            let url = folder.appendingPathComponent(name)
            if ConvertCatalog.isFolder(url) {
                for (inside, text) in try listed(url) { found["\(name)/\(inside)"] = text }
            } else {
                found[name] = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            }
        }
        return found
    }

    /// Six real conversions, saved as one folder. FileManager leaves "._bill.html" out of its lists.
    @Test(arguments: [0, ENOTSUP, EOPNOTSUPP, EXDEV]) func aBatchIsSavedWhole(problem: Int32) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["one", "two", "three", "four", "five", "._bill"]
        let inputs = try names.map { try write("in/\($0).md", "# Page \($0)") }
        let out = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let outcome = await ConvertService.run(inputs, to: .html, combining: false, options: .init(), destination: .folder,
                                               folder: out.path, placer: { made, _, _, folder in
            let folder = URL(fileURLWithPath: folder)
            return problem == 0 ? try ConvertService.land(made, into: folder)
                : try ConvertService.land(made, into: folder, mover: { _, _ in problem })
        }, progress: { _, _ in })
        #expect(outcome.converted == 6 && outcome.failures.isEmpty)
        let saved = try listed(try #require(outcome.made.first))
        #expect(Set(saved.keys) == Set(names.map { "\($0).html" }))
        for name in names { #expect(saved["\(name).html"]?.contains("Page \(name)") == true) }
        // And all of it can go to the Bin again.
        #expect(outcome.saved.flatMap { $0.removable() }.map(\.path) == outcome.made.map(\.path))
    }

    private static let marks = Data([0, 5, 0x16, 7, 0, 2, 0, 0])

    @Test(arguments: [ENOTSUP, EOPNOTSUPP, EXDEV]) func whatOnlyLooksLikeMarksIsCopied(problem: Int32) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = folder.appendingPathComponent("work/Pages"), into = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        for name in ["1.html", "deep/2.html", "deep/._bill.html", "deep/._2.html", "deep/er/._3.html"] {
            _ = try write("work/Pages/\(name)", "text of \(name)")
        }
        // macOS's own, beside the file it's of.
        try Self.marks.write(to: made.appendingPathComponent("._1.html"))
        var expected = try listed(made)
        #expect(expected.count == 6)
        expected["._1.html"] = nil
        let placed = try ConvertService.land(made, into: into, mover: { _, _ in problem })
        #expect(try listed(placed.url) == expected)
        #expect(!FileManager.default.fileExists(atPath: made.path))
        #expect(try #require(placed.record).removable() == [placed.url])
    }

    /// Something in it can't be read: it's saved to the other place, whole, or not at all.
    @Test(arguments: [true, false]) func whatCantBeCopiedWholeIsntSaid(hasOtherPlace: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try write("in/a.md"), out = folder.appendingPathComponent("out"), other = folder.appendingPathComponent("other")
        for place in [out, other] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        let outcome = await ConvertService.run([input], to: .html, combining: false, options: .init(), destination: .folder,
                                               folder: out.path, converter: { _, _, _, scratch, _ in
            let made = scratch.appendingPathComponent("Pages"), deep = made.appendingPathComponent("deep")
            try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            for url in [made.appendingPathComponent("1.html"), deep.appendingPathComponent("2.html")] { try Data("x".utf8).write(to: url) }
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: deep.path)
            return (made, nil)
        }, placer: { made, _, _, folder in
            do {
                return try ConvertService.land(made, into: URL(fileURLWithPath: folder), mover: { _, _ in ENOTSUP })
            } catch {
                // Or it couldn't be deleted afterwards either.
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: made.appendingPathComponent("deep").path)
                guard hasOtherPlace else { throw error }
                // As Downloads is, on the Mac's own disk.
                var placed = try ConvertService.land(made, into: other)
                placed.note = "elsewhere"
                return placed
            }
        }, progress: { _, _ in })
        #expect(try listed(out).isEmpty && FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        if hasOtherPlace {
            #expect(outcome.converted == 1 && outcome.notes == ["elsewhere"] && outcome.failures.isEmpty)
            #expect(try listed(other).keys.sorted() == ["Pages/1.html", "Pages/deep/2.html"])
        } else {
            #expect(outcome.converted == 0 && outcome.made.isEmpty && outcome.failedInputs == [input] && outcome.failures.count == 1)
        }
    }

    /// Something in the copy changes before it's looked at for the last time: what was made is
    /// kept for the other place, or it's said that it failed, and what was changed stays.
    @Test(arguments: ["1.html", "._bill.html", "deep/2.html", "deep/er/3.html"], Change.allCases)
    func aCopyThatChangedMeanwhileIsntWhole(name: String, change: Change) async throws {
        for hasOtherPlace in [true, false] {
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = try write("in/a.md"), out = folder.appendingPathComponent("out"), other = folder.appendingPathComponent("other")
            for place in [out, other] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
            let names = ["1.html", "._bill.html", "deep/2.html", "deep/er/3.html"]
            let outcome = await ConvertService.run([input], to: .html, combining: false, options: .init(), destination: .folder,
                                                   folder: out.path, converter: { _, _, _, scratch, _ in
                let made = scratch.appendingPathComponent("Pages")
                try FileManager.default.createDirectory(at: made.appendingPathComponent("deep/er"), withIntermediateDirectories: true)
                for name in names { try Data("text".utf8).write(to: made.appendingPathComponent(name)) }
                return (made, nil)
            }, placer: { made, _, _, folder in
                do {
                    return try ConvertService.land(made, into: URL(fileURLWithPath: folder), mover: { _, _ in ENOTSUP }, copied: {
                        try change.make(to: $0.appendingPathComponent(name))
                    })
                } catch where hasOtherPlace {
                    var placed = try ConvertService.land(made, into: other)
                    placed.note = "elsewhere"
                    return placed
                }
            }, progress: { _, _ in })
            // Theirs is left as they had it, and nothing else.
            #expect(try listed(out) == (change.text.map { ["Pages/\(name)": $0] } ?? [:]))
            if hasOtherPlace {
                #expect(outcome.converted == 1 && outcome.notes == ["elsewhere"] && outcome.failures.isEmpty)
                #expect(outcome.made.map(\.path) == [other.appendingPathComponent("Pages").path])
                #expect(try listed(other) == Dictionary(uniqueKeysWithValues: names.map { ("Pages/\($0)", "text") }))
            } else {
                #expect(outcome.converted == 0 && outcome.made.isEmpty && outcome.saved.isEmpty)
                #expect(outcome.failedInputs == [input] && outcome.failures.count == 1)
            }
        }
    }

    enum Change: CaseIterable {
        case shortened, extended, emptied, replaced, removed

        /// What's there afterwards; nil if nothing is.
        var text: String? {
            switch self {
            case .shortened: "t"
            case .extended: "text and more"
            case .emptied: ""
            case .replaced: "mine"
            case .removed: nil
            }
        }

        func make(to url: URL) throws {
            if self == .replaced || self == .removed { try FileManager.default.removeItem(at: url) }
            guard let text else { return }
            if self == .replaced { return try Data(text.utf8).write(to: url) }
            // In place: it stays the same file.
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: 0)
            try file.write(contentsOf: Data(text.utf8))
        }
    }

    /// The same for a file by itself.
    @Test(arguments: Change.allCases) func aFileThatChangedMeanwhileIsntWhole(change: Change) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try write("work/a.html", "text"), out = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        #expect(throws: POSIXError(.EIO)) {
            try ConvertService.land(made, into: out, mover: { _, _ in ENOTSUP }, copied: { try change.make(to: $0) })
        }
        #expect(try listed(out) == (change.text.map { ["a.html": $0] } ?? [:]))
        #expect(try String(contentsOf: made, encoding: .utf8) == "text")
    }

    enum Swap: CaseIterable { case none, empty, withOneOfOurs }

    /// Somebody puts a folder of their own in the place of one that was copied, and the copy is given
    /// up, once it's finished or half-way: theirs stays, the very same one, with what they have in it.
    /// Left as it was, all of the copy goes.
    @Test(arguments: [ENOTSUP, EOPNOTSUPP, EXDEV], ["", "deep", "deep/er"])
    func anotherFolderInItsPlaceStays(problem: Int32, name: String) throws {
        for isFinished in [true, false] {
            for kind in Swap.allCases {
                defer { try? FileManager.default.removeItem(at: folder) }
                let names = ["1.html", "deep/2.html", "deep/er/3.html"]
                for name in names { _ = try write("work/Pages/\(name)", "text") }
                let made = folder.appendingPathComponent("work/Pages"), out = folder.appendingPathComponent("out")
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                let copy = out.appendingPathComponent("Pages"), aside = folder.appendingPathComponent("aside")
                let place = name.isEmpty ? copy : copy.appendingPathComponent(name)
                var theirs: SavedOutput.Identity?, inTheirs: [String: String] = [:], movedAway: [String: String] = [:]
                func swap() throws {
                    guard kind != .none else { return }
                    try FileManager.default.moveItem(at: place, to: aside)
                    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
                    if kind == .withOneOfOurs {
                        let one = try #require(FileManager.default.contentsOfDirectory(atPath: aside.path).sorted().first)
                        try FileManager.default.moveItem(at: aside.appendingPathComponent(one), to: place.appendingPathComponent(one))
                    }
                    theirs = try #require(SavedOutput.record(place)).identity
                    (inTheirs, movedAway) = (try listed(place), try listed(aside))
                }
                #expect(throws: POSIXError(.EIO)) {
                    if isFinished {
                        _ = try ConvertService.land(made, into: out, mover: { _, _ in problem }, copied: { _ in
                            try swap()
                            // Lacks one, so that it's given up either way.
                            if kind == .none { try FileManager.default.removeItem(at: copy.appendingPathComponent("1.html")) }
                        })
                    } else {
                        // "deep" is complete by then, and the folder it's in isn't.
                        _ = try ExclusiveCopy.make(made, at: copy, inside: {
                            guard $0.lastPathComponent == "deep" else { return }
                            try swap()
                            throw POSIXError(.EIO)
                        })
                    }
                }
                #expect(SavedOutput.record(place)?.identity == theirs)
                if kind == .none {
                    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
                } else {
                    #expect(try listed(place) == inTheirs && listed(aside) == movedAway)
                    #expect(inTheirs.isEmpty == (kind == .empty))
                }
                #expect(Set(try listed(made).keys) == Set(names))
            }
        }
    }

    /// What a copy lacks, at any depth, is seen.
    @Test func aCopyThatLacksSomethingIsntWhole() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["1.html", "._bill.html", "deep/2.html", "deep/._3.html"]
        for place in ["made", "copy"] { for name in names { _ = try write("\(place)/\(name)", "text") } }
        let made = folder.appendingPathComponent("made"), copy = folder.appendingPathComponent("copy")
        #expect(SavedOutput.record(copy)?.isWhole(of: made) == true)
        for name in names {
            try FileManager.default.removeItem(at: copy.appendingPathComponent(name))
            #expect(SavedOutput.record(copy)?.isWhole(of: made) == false)
            _ = try write("copy/\(name)", "tex")
            #expect(SavedOutput.record(copy)?.isWhole(of: made) == false)
            _ = try write("copy/\(name)", "text")
            #expect(SavedOutput.record(copy)?.isWhole(of: made) == true)
        }
        // More than was made is no harm: somebody else's.
        _ = try write("copy/mine.html")
        #expect(SavedOutput.record(copy)?.isWhole(of: made) == true)
    }

    /// What goes wrong otherwise isn't a reason to try another way, and what was made stays.
    @Test func otherProblemsArePassedOn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try write("work/a.jpg"), into = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        for problem in [EACCES, EROFS, ENOSPC, EIO] {
            #expect(throws: POSIXError(POSIXErrorCode(rawValue: problem)!)) {
                try ConvertService.land(made, into: into, mover: { _, _ in problem })
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: into.path).isEmpty)
        // A folder that can't be copied whole leaves nothing behind.
        let pages = folder.appendingPathComponent("work/Pages")
        _ = try write("work/Pages/1.png")
        let locked = try write("work/Pages/deep/2.png")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(throws: POSIXError(.EACCES)) { try ConvertService.land(pages, into: into, mover: { _, _ in ENOTSUP }) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: into.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: made.path) && FileManager.default.fileExists(atPath: locked.path))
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

    /// One file, written into right after it was moved to its place.
    @Test(arguments: ["2222", "22222222"]) func whatWasWrittenAsItLandedStays(text: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let placed = try ConvertService.save(try write("work/a.csv", "1111"), into: folder)
        let handle = try FileHandle(forWritingTo: placed.url)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        var outcome = ConvertService.Outcome()
        outcome.made = [placed.url]
        outcome.landed(placed.url, from: placed.record)
        #expect(outcome.saved.count == 1 && outcome.saved.flatMap { $0.removable() }.isEmpty)
        // Still the one that was made, so it can be dragged from the result.
        let output = ConvertOutput(outcome, target: .csv)
        #expect(await ConvertOutput.look(at: output) == .init())
    }

    enum Swapped: String, CaseIterable { case nothing, edited, editedDeep, file = "Pages/1.png", child = "Pages/deep/er/3.png", inner = "Pages/deep", whole = "Pages" }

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
        case .edited, .editedDeep:
            // As long as it was.
            let writing = try FileHandle(forWritingTo: pages.appendingPathComponent(swapped == .edited ? "1.png" : "deep/er/3.png"))
            try writing.write(contentsOf: Data("y".utf8))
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
        case .nothing:
            #expect(output.available == [pages] && removable == [pages.path])
        // Still the app's own to drag, but not to put in the Bin, nor the folder it's in.
        case .edited:
            #expect(output.available == [pages] && removable == paths("2.png", "deep"))
        case .editedDeep:
            #expect(output.available == [pages] && removable == paths("1.png", "2.png", "deep/a.png", "deep/er/4.png"))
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
