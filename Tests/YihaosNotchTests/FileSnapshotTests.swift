import Foundation
import PDFKit
import Synchronization
import Testing
@testable import YihaosNotch

/// Copies that stay one version of a file, whatever happens to the file.
final class FileSnapshotTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FileSnapshotTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ name: String = "a file.pdf") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func staysWhatItWas() async throws {
        let file = try write("first"), copy = try await FileSnapshot.take(file, in: folder)
        #expect(copy.url.lastPathComponent == "a file.pdf" && copy.url != file)
        #expect(await copy.revision.isCurrent(file))
        _ = try write("other")
        #expect(try String(contentsOf: copy.url, encoding: .utf8) == "first")
        #expect(await !copy.revision.isCurrent(file))
        #expect(await copy.revision.isCurrent(copy.url))
        _ = try write("first")
        #expect(await copy.revision.isCurrent(file))
        copy.remove()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a file.pdf"])
    }

    /// One that a lock or its permissions keep from being changed, and one behind a link, can
    /// be copied, and the copy taken away again.
    @Test func copiesWhatCannotBeChanged() async throws {
        let locked = try write("locked", "locked.pdf"), read = try write("read", "read.pdf"), link = folder.appendingPathComponent("link.pdf")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: read.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: locked)
        for (file, words) in [(locked, "locked"), (read, "read"), (link, "locked")] {
            let copy = try await FileSnapshot.take(file, in: folder)
            #expect(try String(contentsOf: copy.url, encoding: .utf8) == words)
            copy.remove()
        }
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["locked.pdf", "read.pdf", "link.pdf"])
        await #expect(throws: ConvertError.unreadable("gone.pdf")) { try await FileSnapshot.take(folder.appendingPathComponent("gone.pdf"), in: folder) }
        await #expect(throws: ConvertError.unreadable(folder.lastPathComponent)) { try await FileSnapshot.take(folder, in: folder) }
    }

    /// From another disk the bytes are copied and looked at in one go.
    @Test func copiesTheVeryBytesItLooksAt() throws {
        let file = folder.appendingPathComponent("large"), copy = folder.appendingPathComponent("copy")
        try Data((0..<3_000_001).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: file)
        let digest = try FileRevision.digest(of: file, writingTo: copy)
        #expect(try digest == FileRevision.digest(of: copy) && Data(contentsOf: copy) == Data(contentsOf: file))
        // Never over something else, nor on and on with a file that grows.
        #expect(throws: (any Error).self) { try FileRevision.digest(of: file, writingTo: copy) }
        #expect(throws: (any Error).self) { try FileRevision.digest(of: file, upTo: 3_000_000, writingTo: folder.appendingPathComponent("more")) }
    }

    /// Another version just while the pages are taken out, and the right one before and after:
    /// where every look at the file itself says it's the one they were chosen in.
    @Test func pagesAreNeverOfAVersionInBetween() async throws {
        func pages(_ word: String) throws -> Data {
            let pdf = PDFDocument()
            for number in 1...3 { pdf.insert(try SomePagesTests.page("\(word) \(number)"), at: number - 1) }
            return try #require(pdf.dataRepresentation())
        }
        let file = folder.appendingPathComponent("Lease.pdf"), right = try pages("Right"), wrong = try pages("Wrong")
        try right.write(to: file)
        let chosen = try #require(await FileRevision.of(file))
        // Wrong while it's copied: refused, though it's the right one again at the last look.
        await #expect(throws: ConvertError.changed("Lease.pdf")) {
            try await Converters.somePages([3, 1], of: file, as: chosen, out: self.folder.appendingPathComponent("one.pdf")) { file, parent in
                try wrong.write(to: file)
                defer { try? right.write(to: file) }
                return try await FileSnapshot.take(file, in: parent)
            }
        }
        #expect(await chosen.isCurrent(file))
        // Wrong from then on, and right at the last look: the pages are of the right one.
        let out = folder.appendingPathComponent("two.pdf")
        _ = try await Converters.somePages([3, 1], of: file, as: chosen, out: out) { file, parent in
            let copy = try await FileSnapshot.take(file, in: parent)
            try wrong.write(to: file)
            #expect(try Data(contentsOf: copy.url) == right)
            try right.write(to: file)
            return copy
        }
        let made = try #require(PDFDocument(url: out))
        #expect((0..<made.pageCount).map { made.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) } == ["Right 3", "Right 1"])
        // Wrong at the last look as well: nothing's made of what's out of date.
        await #expect(throws: ConvertError.changed("Lease.pdf")) {
            try await Converters.somePages([1], of: file, as: chosen, out: self.folder.appendingPathComponent("three.pdf")) { file, parent in
                let copy = try await FileSnapshot.take(file, in: parent)
                try wrong.write(to: file)
                return copy
            }
        }
    }

    /// The file is written over in place again and again, as fast as it goes, while pages are
    /// taken out of it and shown. Whatever comes of it is of the version that was meant, or
    /// nothing is.
    @Test func neverMixesVersions() async throws {
        let file = folder.appendingPathComponent("changing.pdf")
        func pages(_ word: String) throws -> Data {
            let pdf = PDFDocument()
            for number in 1...4 { pdf.insert(try SomePagesTests.page("\(word) \(number)"), at: number - 1) }
            return try #require(pdf.dataRepresentation())
        }
        // As long as each other, so that their size doesn't tell.
        var one = try pages("Meant"), other = try pages("Wrong")
        let length = max(one.count, other.count)
        one += Data(repeating: 10, count: length - one.count)
        other += Data(repeating: 10, count: length - other.count)
        try one.write(to: file)
        let meant = try #require(await FileRevision.of(file)), handle = try FileHandle(forUpdating: file), over = Mutex(false)
        let versions = [other, one]
        let writer = Thread {
            while !over.withLock({ $0 }) {
                for version in versions {
                    try? handle.seek(toOffset: 0)
                    try? handle.write(contentsOf: version)
                    usleep(.random(in: 0...3_000))
                }
            }
        }
        writer.start()
        defer { over.withLock { $0 = true } }
        var made = 0, shown = 0
        for number in 0..<150 {
            let into = folder.appendingPathComponent("\(number)")
            try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            do {
                let options = Converters.Options(pages: try PageSelection("3, 1", last: 4), pagesFrom: meant)
                let out = try await Converters.convert(file, to: .somePages, options: options, into: into) { _ in }.url
                let pdf = try #require(PDFDocument(url: out))
                #expect((0..<pdf.pageCount).map { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) } == ["Meant 3", "Meant 1"])
                #expect(try FileManager.default.contentsOfDirectory(atPath: into.path).count == 1)
                made += 1
            } catch let error as ConvertError {
                #expect(error == .changed("changing.pdf"))
                #expect(try !FileManager.default.contentsOfDirectory(atPath: into.path).contains { $0.hasPrefix(".") })
            }
            if let contents = await AskService.contents(of: file), contents.revision.digest == meant.digest {
                #expect(contents.data == one)
                shown += 1
            }
        }
        #expect(made > 0 && shown > 0, "\(made), \(shown)")
        print("made \(made), shown \(shown) of 150")
    }
}
