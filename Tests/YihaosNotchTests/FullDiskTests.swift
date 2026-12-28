import AppKit
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

private func hdiutil(_ arguments: String...) throws {
    let tool = Process()
    tool.executableURL = URL(filePath: "/usr/bin/hdiutil")
    tool.arguments = arguments + ["-quiet"]
    try tool.run()
    tool.waitUntilExit()
    try #require(tool.terminationStatus == 0, "hdiutil \(arguments[0])")
}

/// Saving to another disk, where what was made arrives as a copy: a small disk image, never
/// one of the Mac's.
struct OtherDiskTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "other-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// What's made for the test, in the temporary folder.
    private func made() throws -> (file: URL, pages: URL) {
        let work = folder.appending(path: "work"), pages = work.appending(path: "Pages")
        try FileManager.default.createDirectory(at: pages.appending(path: "deep"), withIntermediateDirectories: true)
        for name in ["a.jpg", "Pages/1.png", "Pages/deep/2.png", "Pages/deep/3.png"] {
            try Data(count: 5000).write(to: work.appending(path: name))
        }
        return (work.appending(path: "a.jpg"), pages)
    }

    private func landed(_ placed: ConvertService.Placed) async -> (output: ConvertOutput, removable: Set<String>) {
        var outcome = ConvertService.Outcome()
        outcome.made = [placed.url]
        outcome.converted = 1
        outcome.landed(placed.url, from: placed.record)
        var output = ConvertOutput(outcome, target: .png)
        output.changes = await ConvertOutput.look(at: output)
        return (output, Set(outcome.saved.flatMap { $0.removable() }.map(\.path)))
    }

    @Test(arguments: ["APFS", "ExFAT"]) func aCopyIsKnownForTheAppsOwn(format: String) async throws {
        let image = folder.appending(path: "other.dmg"), disk = folder.appending(path: "disk")
        try hdiutil("create", "-size", "24m", "-fs", format, "-volname", "Other", image.path)
        try hdiutil("attach", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, image.path)
        defer {
            if (try? hdiutil("detach", disk.path)) == nil { try? hdiutil("detach", disk.path, "-force") }
            try? FileManager.default.removeItem(at: folder)
        }
        // On the disk itself, and in a folder there.
        let into = disk.appending(path: "Saved")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        for place in [disk, into] {
            let (file, pages) = try made()
            for one in [file, pages] {
                let placed = try ConvertService.save(one, into: place)
                #expect(placed.url.lastPathComponent == one.lastPathComponent)
                #expect(!FileManager.default.fileExists(atPath: one.path))
                let (output, removable) = await landed(placed)
                #expect(output.available == [placed.url] && output.changes == .init())
                #expect(removable == [placed.url.path])
            }
        }
        // Nothing of the copying is left.
        let room = disk.appending(path: ".TemporaryItems/folders.\(getuid())/TemporaryItems")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: room.path)) ?? [] == [])

        // Another file in its place before it's noted, made at the same moment.
        let (file, pages) = try made()
        let single = try ConvertService.save(file, into: into)
        #expect(single.url.lastPathComponent == "a 2.jpg")
        try swapForAnother(single.url, nanoseconds: 0)
        var found = await landed(single)
        #expect(found.output.available.isEmpty && found.output.toShow == [single.url] && found.removable.isEmpty)
        let many = try ConvertService.save(pages, into: into)
        try swapForAnother(many.url.appending(path: "deep/2.png"), nanoseconds: 0)
        found = await landed(many)
        #expect(found.output.available.isEmpty)
        #expect(found.removable == [many.url.path + "/1.png", many.url.path + "/deep/3.png"])

        // Moved without having been noted there: nothing ties the copy to what was made.
        let (loose, _) = try made()
        let record = SavedOutput.record(loose)
        found = await landed(.init(url: try ConvertService.moveUnique(loose, into: into), record: record))
        #expect(found.output.available.isEmpty && found.removable.isEmpty)

        // No room for it: it's still there to be saved elsewhere, and nothing of it is on the disk.
        let (_, big) = try made()
        try Data(repeating: 7, count: 40_000_000).write(to: big.appending(path: "big.png"))
        let before = try FileManager.default.contentsOfDirectory(atPath: into.path)
        #expect(throws: (any Error).self) { try ConvertService.save(big, into: into) }
        #expect(FileManager.default.fileExists(atPath: big.appending(path: "big.png").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: into.path) == before)
    }
}

/// What macOS writes for us, on a disk that really fills up: a small disk image of its own,
/// never the Mac's. macOS says these were written, whatever is missing.
/// What's left of them stays in the temporary folder, which goes with the conversion.
struct FullDiskTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "full-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// Colours at random, which don't get smaller however they're packed.
    private func noise(_ side: Int) throws -> CGImage {
        var seed: UInt32 = .random(in: 1 ... .max)
        let pixels = [UInt32](unsafeUninitializedCapacity: side * side) { buffer, count in
            for i in 0..<(side * side) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                buffer[i] = seed >> 8
            }
            count = side * side
        }
        let provider = try #require(CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData))
        return try #require(CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func size(of url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    }

    @Test func nothingDamagedIsSaved() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appending(path: "pages.pdf"), photo = folder.appending(path: "photo.png")
        let text = folder.appending(path: "words.txt")
        let document = PDFDocument()
        for number in 0..<3 {
            document.insert(try #require(PDFPage(image: NSImage(cgImage: noise(700), size: NSSize(width: 300, height: 300)))), at: number)
        }
        try #require(document.write(to: pdf))
        let to = try #require(CGImageDestinationCreateWithURL(photo as CFURL, UTType.png.identifier as CFString, 1, nil))
        try CGImageDestinationAddImage(to, noise(1200), nil)
        try #require(CGImageDestinationFinalize(to))
        try (0..<4_000).map { "\($0) \(UUID().uuidString)" }.joined(separator: "\n").write(to: text, atomically: true, encoding: .utf8)

        func convert(_ input: URL, _ target: ConvertTarget) -> (URL) async throws -> URL {
            { into in
                let options = Converters.Options(stripLocation: true, useWord: false)
                return try await Converters.convert(input, to: target, options: options, into: into) { _ in }.url
            }
        }
        func combine(_ inputs: [URL]) -> (URL) async throws -> URL {
            { into in
                let out = into.appending(path: "together.pdf")
                try await Converters.combinedPDF(inputs, out: out, stripLocation: true)
                return out
            }
        }
        let jobs = [("some pages", { into in
            let out = into.appending(path: "some.pdf")
            try await Converters.somePages([3, 1], of: pdf, out: out)
            return out
        }), ("a copy to take them from", { try await FileSnapshot.take(pdf, in: $0).url }), ("a smaller PDF", convert(pdf, .smallerPDF)),
                    ("a PDF and a photo together", combine([pdf, photo])), ("photos together", combine([photo, photo])),
                    ("HEIC", convert(photo, .heic)), ("text to PDF", convert(text, .pdf))]

        let image = folder.appending(path: "small.dmg"), disk = folder.appending(path: "disk")
        try hdiutil("create", "-size", "24m", "-fs", "HFS+", "-volname", "Small", image.path)
        try hdiutil("attach", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, image.path)
        defer {
            if (try? hdiutil("detach", disk.path)) == nil { try? hdiutil("detach", disk.path, "-force") }
        }
        for (name, job) in jobs {
            let roomy = folder.appending(path: "roomy \(name)")
            try FileManager.default.createDirectory(at: roomy, withIntermediateDirectories: true)
            let whole = try await size(of: job(roomy))
            for part in [0.3, 0.6, 0.9] {
                // New names each time: PDFKit remembers what was at a path before.
                let into = disk.appending(path: "\(name) \(part)"), rest = disk.appending(path: "rest")
                try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
                // From a new URL each time: one keeps the figure it gave until the main run loop turns.
                let free = try #require(URL(filePath: disk.path).resourceValues(forKeys: [.volumeAvailableCapacityKey])
                    .volumeAvailableCapacity)
                let taken = free - Int(Double(whole) * part)
                try #require(taken > 0, "\(name) needs a bigger disk")
                try Data(count: taken).write(to: rest)
                await #expect(throws: ConvertError.self, "\(name), with room for \(part) of it") { _ = try await job(into) }
                try FileManager.default.removeItem(at: rest)
                try FileManager.default.removeItem(at: into)
            }
        }
    }
}
