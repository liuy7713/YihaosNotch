import AppKit
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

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

    private func hdiutil(_ arguments: String...) throws {
        let tool = Process()
        tool.executableURL = URL(filePath: "/usr/bin/hdiutil")
        tool.arguments = arguments + ["-quiet"]
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0, "hdiutil \(arguments[0])")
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
                let free = try #require(disk.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity)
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
