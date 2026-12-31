import AppKit
import AVFoundation
import Foundation
import ImageIO
import os
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

private extension TIFFPages {
    /// What reading a file comes to, going by every page in it.
    static func check(_ data: Data) throws -> Verdict { try read(data)?.verdict() ?? .unknown }
    static func check(_ url: URL) throws -> Verdict { try check((try? Data(contentsOf: url)) ?? Data()) }
}

/// Real conversions on small files made on the spot.
struct ConversionTests {
    private let own = OwnFolder("ConvertTests")
    private var folder: URL { own.url }

    /// A 60×40 PNG, transparent on the right half, rotated by its orientation tag.
    private func makePNG(_ name: String, orientation: Int = 1) throws -> URL {
        let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func pixelSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    @Test func imageToJPEGTurnsUprightAndFillsTransparency() async throws {
        let input = try makePNG("turned.png", orientation: 6)
        let out = try await Converters.convert(input, to: .jpeg, options: .init(), into: folder) { _ in }.url
        #expect(out.lastPathComponent == "turned.jpg")
        #expect(pixelSize(out) == CGSize(width: 40, height: 60))
        let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data as Data?)
        // Where it was transparent is now white, not black.
        #expect(data.prefix(3).allSatisfy { $0 > 200 } || data.suffix(4).prefix(3).allSatisfy { $0 > 200 })
    }

    /// One swapped while the others were converting isn't what was dropped.
    @Test func anOriginalReplacedInItsTurnIsntConverted() async throws {
        let destination = folder.appendingPathComponent("turns", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let files = [try makePNG("turn1.png"), try makePNG("turn2.png")]
        let known = await HeldCheck.run(files, known: [:]).found
        try FileManager.default.removeItem(at: files[1])
        try await Task.sleep(for: .milliseconds(20))
        _ = try makePNG("turn2.png")
        let outcome = await ConvertService.run(files, known: known, to: .jpeg, combining: false, options: .init(),
                                               destination: .folder, folder: destination.path) { _, _ in }
        #expect(outcome.made.map(\.lastPathComponent) == ["turn1.jpg"])
        #expect(outcome.failures == [.replaced("turn2.png")] && outcome.failedInputs == [files[1]])
    }

    /// Half a second of silence.
    private func makeSound(_ url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: true,
        ])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 22_050))
        buffer.frameLength = 22_050
        try file.write(from: buffer)
    }

    /// Converts a sound from a folder of its own, where `meanwhile` happens once it's all been
    /// read but hasn't been saved. The names of what was saved, and what came of it.
    private func convertSound(known isKnown: Bool = true, link: Bool = false,
                              meanwhile: @escaping @Sendable (_ sound: URL) -> Void) async throws
        -> (saved: [String], outcome: ConvertService.Outcome) {
        let place = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = place.appendingPathComponent("source", isDirectory: true)
        let out = place.appendingPathComponent("out", isDirectory: true)
        for one in [source, out] { try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true) }
        let sound = source.appendingPathComponent("sound.aiff")
        try makeSound(sound)
        var input = sound
        if link {
            input = place.appendingPathComponent("link.aiff")
            try FileManager.default.createSymbolicLink(at: input, withDestinationURL: sound)
        }
        // All of this can take less than a millisecond, and files made that close together count
        // as one that was saved again.
        try await Task.sleep(for: .milliseconds(20))
        let known = isKnown ? await HeldCheck.run([input], known: [:]).found : [:]
        let outcome = await ConvertService.run([input], known: known, to: .wav, combining: false, options: .init(),
                                               destination: .folder, folder: out.path) { done, fraction in
            if done == 0, fraction == 1 { meanwhile(sound) }
        }
        return (try FileManager.default.contentsOfDirectory(atPath: out.path), outcome)
    }

    /// What was read as a disk went away can be blank, so it isn't saved as if all was well.
    @Test func anOriginalThatGoesMeanwhileIsntSaved() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (saved, outcome) = try await convertSound { try? FileManager.default.removeItem(at: $0) }
        #expect(saved.isEmpty && outcome.made.isEmpty && outcome.converted == 0)
        #expect(outcome.failures == [.gone("sound.aiff")])
        #expect(outcome.failedInputs.map(\.lastPathComponent) == ["sound.aiff"])

        // Behind a link too.
        let linked = try await convertSound(link: true) { try? FileManager.default.removeItem(at: $0) }
        #expect(linked.saved.isEmpty && linked.outcome.failures == [.gone("link.aiff")])
    }

    @Test func anOriginalThatCantBeReachedMeanwhileIsntSaved() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (saved, outcome) = try await convertSound { sound in
            // Its folder can't be looked into, as a disk that doesn't answer.
            try? FileManager.default.setAttributes([.posixPermissions: 0o000],
                                                   ofItemAtPath: sound.deletingLastPathComponent().path)
        }
        #expect(saved.isEmpty && outcome.failures == [.unreachable("sound.aiff")])
        let source = try #require(outcome.failedInputs.first).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
    }

    @Test func anOriginalReplacedMeanwhileIsntSaved() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (saved, outcome) = try await convertSound { sound in
            try? FileManager.default.removeItem(at: sound)
            try? Data("another".utf8).write(to: sound)
        }
        #expect(saved.isEmpty && outcome.failures == [.replaced("sound.aiff")])
    }

    /// Edited, away for a moment as some apps save it, or never known: still converted.
    @Test func anOriginalThatsStillThereIsSaved() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let edited = try await convertSound { sound in
            guard let handle = try? FileHandle(forWritingTo: sound) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("more".utf8))
            try? handle.close()
        }
        #expect(edited.saved == ["sound.wav"] && edited.outcome.failures.isEmpty)

        let away = try await convertSound { sound in
            let aside = sound.deletingLastPathComponent().appendingPathComponent("aside")
            try? FileManager.default.moveItem(at: sound, to: aside)
            Thread.detachNewThread {
                usleep(50_000)
                try? FileManager.default.moveItem(at: aside, to: sound)
            }
        }
        #expect(away.saved == ["sound.wav"] && away.outcome.failures.isEmpty)

        let unknown = try await convertSound(known: false) { try? FileManager.default.removeItem(at: $0) }
        #expect(unknown.saved == ["sound.wav"] && unknown.outcome.failures.isEmpty)
    }

    /// Several into one: all of it or nothing, and it says which.
    @Test func aMergeWaitsForNoneThatHasGone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appendingPathComponent("merged", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let files = [try makePNG("first.png"), try makePNG("second.png")]
        let known = await HeldCheck.run(files, known: [:]).found
        try FileManager.default.removeItem(at: files[1])
        let outcome = await ConvertService.run(files, known: known, to: .pdf, combining: true, options: .init(),
                                               destination: .folder, folder: out.path) { _, _ in }
        #expect(outcome.failures == [.gone("second.png")] && outcome.failedInputs == files)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func bigBatchesGoInOneFolder() async throws {
        let destination = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        func convert(_ count: Int, prefix: String) async throws -> ConvertService.Outcome {
            let files = try (1...count).map { try makePNG("\(prefix)\($0).png") }
            return await ConvertService.run(files, to: .jpeg, combining: false, options: .init(),
                                            destination: .folder, folder: destination.path) { _, _ in }
        }
        let few = try await convert(ConvertService.looseLimit, prefix: "few")
        #expect(few.converted == ConvertService.looseLimit)
        #expect(few.made.count == ConvertService.looseLimit)
        #expect(few.made.allSatisfy { $0.pathExtension == "jpg" && $0.deletingLastPathComponent().path == destination.path })

        let many = try await convert(ConvertService.looseLimit + 1, prefix: "many")
        #expect(many.converted == ConvertService.looseLimit + 1)
        let saved = try #require(many.made.first)
        #expect(many.made.count == 1)
        #expect(saved.lastPathComponent == "Converted to JPEG")
        let inside = try FileManager.default.contentsOfDirectory(atPath: saved.path)
        #expect(inside.count == ConvertService.looseLimit + 1)
        #expect(inside.allSatisfy { $0.hasPrefix("many") && $0.hasSuffix(".jpg") })

        // A second batch doesn't merge into the first.
        let again = try await convert(ConvertService.looseLimit + 1, prefix: "again")
        #expect(again.made.first?.lastPathComponent == "Converted to JPEG 2")
        #expect(again.batch)
        #expect(!few.batch)
    }

    @Test func imagesAndPDFsBecomeOnePDF() async throws {
        let first = try makePNG("one.png")
        let second = try makePNG("two.png")
        let combined = folder.appendingPathComponent("both.pdf")
        try await Converters.combinedPDF([first, second], out: combined, stripLocation: true)
        #expect(PDFDocument(url: combined)?.pageCount == 2)
        let again = folder.appendingPathComponent("three.pdf")
        try await Converters.combinedPDF([combined, first], out: again, stripLocation: true)
        #expect(PDFDocument(url: again)?.pageCount == 3)
    }

    /// PDFKit hands out a page only if it can; one that's missing must never just be
    /// left out of a merge.
    private final class PDFMissingAPage: PDFDocument {
        override func page(at index: Int) -> PDFPage? { index == 1 ? nil : super.page(at: index) }
    }

    private final class UncopyablePage: PDFPage {
        override func copy(with zone: NSZone? = nil) -> Any { NSNull() }
    }

    @Test func aPageThatCantBeHadFailsTheMerge() async throws {
        let png = try makePNG("page.png")
        let pdf = folder.appendingPathComponent("three.pdf")
        try await Converters.combinedPDF([png, png, png], out: pdf, stripLocation: true)
        func pages(_ document: PDFDocument, _ name: String) throws -> Int {
            var count = 0
            try Converters.eachPage(of: document, named: name) { _, _ in count += 1 }
            return count
        }
        #expect(try pages(#require(PDFDocument(url: pdf)), "three.pdf") == 3)
        let missing = try #require(PDFMissingAPage(url: pdf))
        #expect(throws: ConvertError.badPage("three.pdf", number: 2)) {
            try pages(missing, "three.pdf")
        }
        let uncopyable = PDFDocument()
        uncopyable.insert(UncopyablePage(), at: 0)
        #expect(throws: ConvertError.badPage("x.pdf", number: 1)) {
            try pages(uncopyable, "x.pdf")
        }
        #expect(throws: ConvertError.noPages("empty.pdf")) {
            try pages(PDFDocument(), "empty.pdf")
        }
    }

    /// A PDF file that says it has no pages, or three with one that isn't in the file.
    @Test(arguments: ["<< /Type /Pages /Kids [] /Count 0 >>", "<< /Type /Pages /Kids [3 0 R 9 0 R 3 0 R] /Count 3 >>"])
    func aDamagedPDFNeverMergesShort(pages: String) async throws {
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", pages,
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>"]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = text.utf8.count
        text += "xref\n0 4\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d 00000 n \n", offset) }
        text += "trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        let damaged = folder.appendingPathComponent("damaged.pdf")
        try Data(text.utf8).write(to: damaged)
        let out = folder.appendingPathComponent("merged.pdf")
        let photo = try makePNG("one.png")
        await #expect(throws: ConvertError.self) {
            try await Converters.combinedPDF([photo, damaged], out: out, stripLocation: true)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        // Nor do its pages become pictures with a blank one among them.
        await #expect(throws: ConvertError.self) {
            _ = try await Converters.pdfPages(damaged, to: .png, folder: out.deletingLastPathComponent(), base: "d") { _ in }
        }
        // Nor is it made smaller with a blank page in it.
        await #expect(throws: pages.contains("/Count 0") ? ConvertError.unreadable("damaged.pdf") : .missingPage("damaged.pdf")) {
            try await Converters.smallerPDF(damaged, out: out)
        }
        // Nor is its text, or what Ask reads, given without saying a page is missing.
        let reason = pages.contains("/Count 0") ? ConvertError.unreadable("damaged.pdf") : .missingPage("damaged.pdf")
        let words = folder.appendingPathComponent("damaged.txt")
        await #expect(throws: reason) { try await TextReading.pdf(damaged, out: words) { _ in } }
        await #expect(throws: reason) { _ = try await TextReading.pages(of: damaged) { _ in } }
        // Nor asked about in part: the missing page may be the one that's meant.
        await #expect(throws: reason) { _ = try await AskReading.text(of: damaged) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: words.path))
    }

    private static let pageColors: [(red: CGFloat, green: CGFloat, blue: CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1)]

    /// A TIFF with a page of each of `pageColors` in turn, lying on its side if asked:
    /// 60×40 as it's stored, upright 40×60.
    private func makeScan(_ name: String, pages: Int, sideways: Bool = false) throws -> URL {
        let tiff = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(tiff as CFURL, UTType.tiff.identifier as CFString, pages, nil))
        for index in 0..<pages {
            let color = Self.pageColors[index % 3]
            let context = try #require(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
            let properties: [CFString: Any] = [
                kCGImagePropertyOrientation: sideways ? 6 : 1,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5],
            ]
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return tiff
    }

    /// Which of `pageColors` the middle of each page is.
    private func colors(of pdf: URL) throws -> [Int?] {
        let document = try #require(PDFDocument(url: pdf))
        return try (0..<document.pageCount).map { index in
            let page = try #require(document.page(at: index))
            let bounds = page.bounds(for: .mediaBox)
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -bounds.midX, y: -bounds.midY)
            page.draw(with: .mediaBox, to: context)
            let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            let seen = [pixel[0], pixel[1], pixel[2]]
            return Self.pageColors.firstIndex { color in
                zip(seen, [color.red, color.green, color.blue]).allSatisfy { abs(CGFloat($0) / 255 - $1) < 0.15 }
            }
        }
    }

    @Test(arguments: [false, true])
    func everyPageOfAScannedTIFFIsMergedInOrder(sideways: Bool) async throws {
        let scan = try makeScan("scan.tiff", pages: 3, sideways: sideways)
        let out = folder.appendingPathComponent("scan.pdf")
        // The last one is a PNG, red like the scan's first page.
        try await Converters.combinedPDF([scan, try makePNG("page.png")], out: out, stripLocation: true)
        #expect(try colors(of: out).prefix(3) == [0, 1, 2])
        let document = try #require(PDFDocument(url: out))
        #expect(document.pageCount == 4)
        let size = try #require(document.page(at: 1)).bounds(for: .mediaBox).size
        #expect((size.height > size.width) == sideways)
        #expect(max(size.width, size.height) == 842)
    }

    /// Where each page's picture is said to be in a TIFF: for pointing one elsewhere.
    /// (ImageIO writes these as single 16- or 32-bit numbers beside their tag.)
    private func pointPage(_ page: Int, of tiff: URL, tag: Int, to value: Int) throws {
        var data = try Data(contentsOf: tiff)
        let little = data[0] == 0x49
        func number(_ offset: Int, _ bytes: Int) -> Int {
            (0..<bytes).reduce(0) { $0 << 8 | Int(data[offset + (little ? bytes - 1 - $1 : $1)]) }
        }
        var directory = number(4, 4)
        for _ in 1..<page { directory = number(directory + 2 + number(directory, 2) * 12, 4) }
        let entries = (0..<number(directory, 2)).map { directory + 2 + $0 * 12 }
        let entry = try #require(entries.first { number($0, 2) == tag })
        try #require(number(entry + 4, 4) == 1)
        let bytes = number(entry + 2, 2) == 3 ? 2 : 4
        for index in 0..<bytes { data[entry + 8 + (little ? index : bytes - 1 - index)] = UInt8(value >> (8 * index) & 0xFF) }
        try data.write(to: tiff)
    }

    @Test func aScanCannotLoopBackToAnEarlierPage() throws {
        var scan = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0])
        #expect(try TIFFPages.check(scan) == .damaged(page: 2))
        // One page with no picture said to be in it.
        scan[10] = 0
        #expect(try TIFFPages.check(scan) == .unknown)
    }

    /// ImageIO gives a black page for a picture that isn't in the file.
    @Test func aDamagedMiddlePageOfAScanFailsTheMerge() async throws {
        let out = folder.appendingPathComponent("out.pdf")
        for (tag, value) in [(273, 0xFFF0), (279, 0xFFF0), (279, 0)] {
            let scan = try makeScan("scan.tiff", pages: 3)
            #expect(try TIFFPages.check(scan) == .intact(pages: 3))
            try pointPage(2, of: scan, tag: tag, to: value)
            await #expect(throws: ConvertError.badPage("scan.tiff", number: 2)) {
                try await Converters.combinedPDF([scan], out: out, stripLocation: true)
            }
            await #expect(throws: ConvertError.badPage("scan.tiff", number: 2)) {
                try await TextReading.photo(scan, out: out) { _ in }
            }
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
        // Cut short while it was copied.
        let scan = try makeScan("scan.tiff", pages: 3)
        let whole = try Data(contentsOf: scan)
        for length in [whole.count / 4, whole.count / 2] {
            guard case .damaged = try TIFFPages.check(whole.prefix(length)) else {
                Issue.record("\(length) of \(whole.count) bytes passed")
                continue
            }
        }
        // Not TIFFs, or not there to be read: it doesn't say they're fine.
        #expect(try TIFFPages.check(Data()) == .unknown)
        #expect(try TIFFPages.check(Data(repeating: 0x49, count: 64)) == .unknown)
        #expect(try TIFFPages.check(folder.appendingPathComponent("never.tiff")) == .unknown)
    }

    /// A TIFF laid out by hand, as other programs may write them: 16×16 pages of
    /// `pageColors`, each in four strips, with `offsets` of them said where and `lengths`
    /// how long they are. `fields` are added to, or take the place of, the usual ones, and
    /// so are each page's own in `pages`.
    private func handmadeTIFF(littleEndian: Bool = true, big: Bool = false, offsets strips: Int = 4, lengths: Int = 4,
                              length: Int? = nil, fields everywhere: [Int: Int?] = [:],
                              pages: [[Int: Int?]] = [[:], [:], [:]]) -> Data {
        var data = Data()
        let word = big ? 8 : 4
        func bytes(_ value: Int, _ count: Int) -> [UInt8] {
            (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (littleEndian ? $0 : count - 1 - $0))) }
        }
        data += littleEndian ? [0x49, 0x49] : [0x4D, 0x4D]
        data += big ? bytes(43, 2) + bytes(8, 2) + bytes(0, 2) : bytes(42, 2)
        var link = data.count
        data += bytes(0, word)
        for (number, own) in pages.enumerated() {
            let color = Self.pageColors[number % 3], fields = everywhere.merging(own) { $1 }
            let picture = data.count, strip = 16 * 4 * 3
            for _ in 0..<(16 * 16) { data += [UInt8(color.red * 255), UInt8(color.green * 255), UInt8(color.blue * 255)] }
            let depths = data.count
            data += bytes(8, 2) + bytes(8, 2) + bytes(8, 2)
            let offsets = data.count
            for index in 0..<strips { data += bytes(picture + (index % 4) * strip, 4) }
            let sizes = data.count
            for _ in 0..<lengths { data += bytes(length ?? strip, 4) }
            data.replaceSubrange(link..<link + word, with: bytes(data.count, word))
            // Tag, type (3 is 16 bits, 4 is 32), how many, and the number or where they are.
            var entries = [(256, 4, 1, 16), (257, 4, 1, 16), (258, 3, 3, depths), (259, 3, 1, 1), (262, 3, 1, 2),
                           (273, 4, strips, offsets), (277, 3, 1, 3), (278, 4, 1, 4), (279, 4, lengths, sizes)]
            entries.removeAll { fields.keys.contains($0.0) }
            for (tag, value) in fields { if let value { entries.append((tag, 4, 1, value)) } }
            entries.sort { $0.0 < $1.0 }
            data += bytes(entries.count, big ? 8 : 2)
            for (tag, type, count, value) in entries {
                data += bytes(tag, 2) + bytes(type, 2) + bytes(count, word)
                let size = type == 3 ? 2 : 4
                if count == 1, tag != 273, tag != 279 {
                    data += bytes(value, size) + [UInt8](repeating: 0, count: word - size)
                } else if count * size <= word {
                    let values = [UInt8](data[value..<value + count * size])
                    data += values + [UInt8](repeating: 0, count: word - values.count)
                } else {
                    data += bytes(value, word)
                }
            }
            link = data.count
            data += bytes(0, word)
        }
        return data
    }

    @Test(arguments: [(true, false), (false, false), (true, true), (false, true)])
    func everyKindOfTIFFIsChecked(littleEndian: Bool, big: Bool) async throws {
        let whole = handmadeTIFF(littleEndian: littleEndian, big: big)
        #expect(try TIFFPages.check(whole) == .intact(pages: 3))
        let scan = folder.appendingPathComponent("handmade.tiff"), out = folder.appendingPathComponent("handmade.pdf")
        try whole.write(to: scan)
        #expect(try await Converters.combinedPDF([scan], out: out, stripLocation: true) == nil)
        #expect(try colors(of: out) == [0, 1, 2])
        // More lengths than strips: ImageIO reads some from the wrong place.
        for lengths in [3, 6] {
            let odd = handmadeTIFF(littleEndian: littleEndian, big: big, lengths: lengths)
            #expect(try TIFFPages.check(odd) == .damaged(page: 1))
        }
    }

    /// As many offsets as lengths, but not enough of either to reach the foot of the page.
    @Test func aScanWhoseStripsStopShortIsRefused() async throws {
        let scan = folder.appendingPathComponent("short.tiff"), out = folder.appendingPathComponent("short.pdf")
        try handmadeTIFF(offsets: 3, lengths: 3).write(to: scan)
        await #expect(throws: ConvertError.badPage("short.tiff", number: 1)) {
            try await Converters.combinedPDF([scan], out: out, stripLocation: true)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func partsAreCountedAgainstThePage() throws {
        func verdict(_ parts: Int, length: Int? = nil, _ fields: [Int: Int?] = [:]) throws -> TIFFPages.Verdict {
            try TIFFPages.check(handmadeTIFF(offsets: parts, lengths: parts, length: length, fields: fields))
        }
        let whole = TIFFPages.Verdict.intact(pages: 3), damaged = TIFFPages.Verdict.damaged(page: 1)
        #expect(try verdict(4) == whole)
        // The last strip may be shorter: 15 rows still take four.
        #expect(try verdict(4, [257: 15]) == whole)
        #expect(try verdict(3, [257: 15]) == damaged)
        // Without rows per strip, one strip is the page.
        #expect(try verdict(1, length: 768, [278: nil]) == whole)
        // Each of three colours apart: three times as many.
        #expect(try verdict(12, length: 64, [284: 2]) == whole)
        #expect(try verdict(4, [284: 2]) == damaged)
        // 8×8 tiles: two across and two down.
        #expect(try verdict(4, [322: 8, 323: 8]) == whole)
        #expect(try verdict(4, length: 191, [322: 8, 323: 8]) == damaged)
        #expect(try verdict(3, [322: 8, 323: 8]) == damaged)
        #expect(try verdict(4, [322: 8, 323: 8, 256: 17]) == damaged)
        // Can't be told, so it isn't called whole.
        #expect(try verdict(5) == .unknown)
        #expect(try verdict(4, [257: nil]) == .unknown)
        #expect(try verdict(4, [278: 0]) == .unknown)
        #expect(try verdict(4, [322: 8]) == .unknown)
        // Old programs that give no lengths: macOS reads those as they were meant.
        #expect(try verdict(4, length: 0) == .unknown)
        // Shorter than its rows need.
        #expect(try verdict(4, length: 191) == damaged)
        // Compressed, how long it should be can't be told.
        #expect(try verdict(4, length: 100, [259: 5]) == whole)
        // YCbCr, whose colours may be shared between pixels.
        #expect(try verdict(4, [262: 6]) == .unknown)
    }

    /// A one-page TIFF of one colour with nothing but what's given, and `spare` bytes after
    /// the picture for a reader to stray into.
    private func plainTIFF(width: Int, height: Int, bits: Int, tile: Int? = nil, at offset: Int = 8, length: Int, spare: Int = 400) -> Data {
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let picture = [UInt8](repeating: 0xFF, count: length) + [UInt8](repeating: 0x55, count: spare)
        var data = Data([0x49, 0x49, 42, 0])
        data += bytes(8 + picture.count, 4) + picture
        var entries = [(256, width), (257, height), (258, bits), (259, 1), (262, 1), (277, 1)]
        if let tile {
            entries += [(322, tile), (323, tile), (324, offset), (325, length)]
        } else {
            entries += [(273, offset), (278, height), (279, length)]
        }
        data += bytes(entries.count, 2)
        for (tag, value) in entries.sorted(by: { $0.0 < $1.0 }) { data += bytes(tag, 2) + bytes(4, 2) + bytes(1, 4) + bytes(value, 4) }
        data += bytes(0, 4)
        return data
    }

    /// macOS gives these a black foot, or whatever comes next in the file, and no error.
    @Test func uncompressedPartsHaveToHoldTheirRows() throws {
        func verdict(_ data: Data) throws -> TIFFPages.Verdict { try TIFFPages.check(data) }
        // Nine black-or-white pixels take two bytes, so sixteen rows take 32.
        #expect(try verdict(plainTIFF(width: 9, height: 16, bits: 1, length: 32)) == .intact(pages: 1))
        for length in [16, 18, 31] {
            #expect(try verdict(plainTIFF(width: 9, height: 16, bits: 1, length: length)) == .damaged(page: 1))
        }
        #expect(try verdict(plainTIFF(width: 16, height: 16, bits: 8, tile: 16, length: 256)) == .intact(pages: 1))
        for length in [128, 255] {
            #expect(try verdict(plainTIFF(width: 16, height: 16, bits: 8, tile: 16, length: length)) == .damaged(page: 1))
        }
        // A tile is stored whole, however little of it is on the page.
        #expect(try verdict(plainTIFF(width: 5, height: 5, bits: 8, tile: 16, length: 256)) == .intact(pages: 1))
        #expect(try verdict(plainTIFF(width: 5, height: 5, bits: 8, tile: 16, length: 80)) == .damaged(page: 1))
        // No length given, and not enough of the file left for it.
        #expect(try verdict(plainTIFF(width: 100, height: 100, bits: 8, length: 0, spare: 50)) == .damaged(page: 1))
    }

    /// The file's first 8 bytes (16 in BigTIFF) say what it is. macOS would draw them.
    @Test func partsInTheHeaderArentPictures() throws {
        for offset in [0, 2, 4, 7] {
            #expect(try TIFFPages.check(plainTIFF(width: 16, height: 16, bits: 8, at: offset, length: 256)) == .damaged(page: 1))
            #expect(try TIFFPages.check(plainTIFF(width: 16, height: 16, bits: 8, tile: 16, at: offset, length: 256)) == .damaged(page: 1))
        }
        #expect(try TIFFPages.check(plainTIFF(width: 16, height: 16, bits: 8, at: 8, length: 256)) == .intact(pages: 1))
        // Left empty on purpose is still only unchecked.
        #expect(try TIFFPages.check(plainTIFF(width: 16, height: 16, bits: 8, tile: 16, at: 0, length: 0)) == .unknown)
        // BigTIFF's header is twice as long: 8 is still inside it.
        var big = handmadeTIFF(big: true)
        #expect(try TIFFPages.check(big) == .intact(pages: 3))
        // The first page's four strip offsets, after its 16×16 picture of three bytes each
        // and its three 16-bit depths.
        let offsets = 16 + 16 * 16 * 3 + 6
        #expect(big[offsets] == 16)
        big[offsets] = 8
        #expect(try TIFFPages.check(big) == .damaged(page: 1))
    }

    /// A page that names the same long list again and again: only a file that isn't a scan does.
    @Test func listsThatLieOverEachOtherArentRead() throws {
        func scan(lists: Int) -> Data {
            func bytes(_ values: [Int], _ size: Int) -> Data { Data(values.flatMap { value in (0..<size).map { UInt8(value >> ($0 * 8) & 0xFF) } }) }
            let count = 1_000_000
            var data = Data("II".utf8) + bytes([42], 2) + bytes([8 + count * 2], 4) + Data(count: count * 2) + bytes([lists], 2)
            for _ in 0..<lists { data += bytes([324, 3], 2) + bytes([count, 8], 4) }
            return data + bytes([0], 4)
        }
        #expect(try TIFFPages.read(scan(lists: 1)) != nil)
        #expect(try TIFFPages.read(scan(lists: 1000)) == nil)
    }

    /// Goes by the size the file gives, before any of it is unpacked.
    @Test func aPictureOfTooManyPixelsIsRefused() throws {
        let photo = try makePNG("small.png")
        let source = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil)), size = try #require(pixelSize(photo))
        let pixels = Int(size.width * size.height)
        try Converters.checkSize(of: source, at: 0, named: "small.png", most: pixels)
        #expect(throws: ConvertError.tooLarge("small.png")) { try Converters.checkSize(of: source, at: 0, named: "small.png", most: pixels - 1) }
    }

    /// Numbers no real scan has must not bring the app down.
    @Test func absurdNumbersArentTrusted() throws {
        let huge = 0xFFFF_FFFF
        for bits in [0, 65, huge] {
            #expect(try TIFFPages.check(plainTIFF(width: 16, height: 16, bits: bits, length: 256)) == .unknown)
        }
        func verdict(_ fields: [Int: Int?], big: Bool = false) throws -> TIFFPages.Verdict {
            try TIFFPages.check(handmadeTIFF(big: big, fields: fields))
        }
        #expect(try verdict([277: huge]) == .unknown)
        #expect(try verdict([277: huge, 258: 64]) != .intact(pages: 3))
        #expect(try verdict([277: huge, 258: huge]) == .unknown)
        #expect(try verdict([256: huge, 277: huge, 258: 64]) == .unknown)
        #expect(try verdict([277: huge, 284: 2, 278: 1]) == .damaged(page: 1))
        #expect(try verdict([256: huge, 257: huge, 278: huge]) == .unknown)
        #expect(try verdict([256: huge, 257: huge, 322: 1, 323: 1, 277: huge, 284: 2], big: true) == .unknown)
    }

    @Test func aScanThatCantBeCheckedIsNamedWithItsFolder() async throws {
        func scan(_ place: String, _ data: Data) throws -> URL {
            let url = folder.appendingPathComponent("\(place)/Scan.tiff")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        }
        let home = try scan("Home", handmadeTIFF()), work = try scan("Work", handmadeTIFF(offsets: 5, lengths: 5))
        let out = folder.appendingPathComponent("both.pdf")
        #expect(try await Converters.combinedPDF([home, work], out: out, stripLocation: true)
                == .init(kind: .unchecked, text: "Look through the pages of Scan.tiff in Work: they couldn't be checked for damage."))
        // An animation among them comes after that, which matters more.
        let cat = folder.appendingPathComponent("cat.gif")
        let frames = try #require(CGImageDestinationCreateWithURL(cat as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let source = try #require(CGImageSourceCreateWithURL(home as CFURL, nil))
        for index in 0..<2 { CGImageDestinationAddImageFromSource(frames, source, index, nil) }
        #expect(CGImageDestinationFinalize(frames))
        #expect(try await Converters.combinedPDF([cat, work], out: out, stripLocation: true)
                == .init(kind: .unchecked, text: "Look through the pages of Scan.tiff: they couldn't be checked for damage. "
                         + "cat.gif is animated: only the first of its 2 frames was kept."))
        // The same check comes before reading the text in one.
        func isChecked(_ scan: URL) throws -> Bool {
            let source = try #require(CGImageSourceCreateWithURL(scan as CFURL, nil))
            return try Converters.pictures(in: source, of: scan, named: "Scan.tiff").checked
        }
        #expect(try isChecked(home))
        #expect(try !isChecked(work))
        try handmadeTIFF(offsets: 3, lengths: 3).write(to: work)
        await #expect(throws: ConvertError.badPage("Scan.tiff in Work", number: 1)) {
            try await Converters.combinedPDF([home, work], out: out, stripLocation: true)
        }
    }

    @Test func checkingAScanCanBeStopped() async throws {
        let scan = handmadeTIFF(littleEndian: true, big: false)
        await #expect(throws: CancellationError.self) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try TIFFPages.check(scan)
            }.value
        }
    }

    /// Lines as fine as small print on a 300 dpi page, black on white, stay that way once
    /// they've been through the PDF's compression.
    @Test func finePrintSurvivesTheMerge() async throws {
        let width = 1240, height = 1754
        let gray = CGColorSpaceCreateDeviceGray()
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0, alpha: 1)
        for x in stride(from: 100, to: 1100, by: 6) { context.fill(CGRect(x: x, y: 100, width: 2, height: 1500)) }
        let scan = folder.appendingPathComponent("print.tiff"), out = folder.appendingPathComponent("print.pdf")
        let destination = try #require(CGImageDestinationCreateWithURL(scan as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        try await Converters.combinedPDF([scan], out: out, stripLocation: true)

        let pdf = try #require(PDFDocument(url: out)), page = try #require(pdf.page(at: 0))
        defer { withExtendedLifetime(pdf) {} }
        let drawn = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                           space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let scale = CGFloat(height) / page.bounds(for: .mediaBox).height
        drawn.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: drawn)
        let pixels = try #require(drawn.data).assumingMemoryBound(to: UInt8.self)
        let row = 900 * width
        let lines = stride(from: 100, to: 1100, by: 6)
        let ink = lines.map { Int(pixels[row + $0]) }.max() ?? 255
        let paper = lines.map { Int(pixels[row + $0 + 4]) }.min() ?? 0
        #expect(ink < 64 && paper > 192, "lines up to \(ink), paper down to \(paper)")
    }

    @Test func pagesLeftBlankOnPurposeAreMerged() async throws {
        let blank = folder.appendingPathComponent("blank.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let context = try #require(CGContext(blank as CFURL, mediaBox: &box, nil))
        for _ in 0..<3 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        let out = folder.appendingPathComponent("out.pdf")
        try await Converters.combinedPDF([blank, try makePNG("page.png"), blank], out: out, stripLocation: true)
        #expect(PDFDocument(url: out)?.pageCount == 7)
    }

    /// Counts pages handed out, and stops the task asking for them at one.
    private final class StoppingPDF: PDFDocument {
        nonisolated(unsafe) var asked = 0
        override func page(at index: Int) -> PDFPage? {
            asked += 1
            if asked == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            return super.page(at: index)
        }
    }

    private final class PageCount: Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)
        var total: Int { count.withLock { $0 } }
        func addOne() -> Int { count.withLock { $0 += 1; return $0 } }
    }

    @Test func stopIsNoticedBetweenPages() async throws {
        let png = try makePNG("page.png")
        let many = folder.appendingPathComponent("many.pdf")
        try await Converters.combinedPDF(Array(repeating: png, count: 20), out: many, stripLocation: true)
        let asked = await Task { () -> Int in
            let document = StoppingPDF(url: many)!
            var taken = 0
            #expect(throws: CancellationError.self) {
                try Converters.eachPage(of: document, named: "many.pdf") { _, _ in taken += 1 }
            }
            #expect(taken == 3)
            return document.asked
        }.value
        #expect(asked == 3)

        // A scan stopped at its third page: no fourth one, and nothing made.
        let scan = try makeScan("long.tiff", pages: 20)
        let out = folder.appendingPathComponent("long.pdf")
        let added = PageCount()
        let job = Task {
            try await Converters.combinedPDF([scan], out: out, stripLocation: true) {
                if added.addOne() == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(added.total == 3)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        try await Converters.combinedPDF([scan], out: out, stripLocation: true)
        #expect(PDFDocument(url: out)?.pageCount == 20)
    }

    @Test func pdfPagesBecomeImages() async throws {
        let png = try makePNG("page.png")
        let pdf = folder.appendingPathComponent("doc.pdf")
        try await Converters.combinedPDF([png, png, png], out: pdf, stripLocation: true)
        let made = try await Converters.pdfPages(pdf, to: .png, folder: folder, base: "doc") { _ in }
        let pages = try FileManager.default.contentsOfDirectory(atPath: made.path).sorted()
        #expect(pages == ["doc 1.png", "doc 2.png", "doc 3.png"])

        let single = folder.appendingPathComponent("single.pdf")
        try await Converters.combinedPDF([png], out: single, stripLocation: true)
        let one = try await Converters.pdfPages(single, to: .jpeg, folder: folder, base: "single") { _ in }
        #expect(one.lastPathComponent == "single.jpg")
        // 842 pt on the long side, at twice the size.
        #expect(pixelSize(one) == CGSize(width: 1684, height: 1123))
    }

    /// Which of `pageColors` the middle of a picture is.
    private func color(ofPicture url: URL) throws -> Int? {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let seen = [pixel[0], pixel[1], pixel[2]]
        return Self.pageColors.firstIndex { color in
            zip(seen, [color.red, color.green, color.blue]).allSatisfy { abs(CGFloat($0) / 255 - $1) < 0.15 }
        }
    }

    /// Like a PDF's: a folder of numbered pictures, each upright and in its turn.
    @Test(arguments: PhotoTests.writesHEIC ? [ConvertTarget.jpeg, .png, .heic] : [.jpeg, .png], [false, true])
    func everyPageOfAScannedTIFFBecomesAPicture(target: ConvertTarget, sideways: Bool) async throws {
        let scan = try makeScan("scan.tiff", pages: 11, sideways: sideways)
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        let (made, note) = try await Converters.convert(scan, to: target, options: .init(), into: folder) { done in
            seen.withLock { $0.append(done) }
        }
        #expect(note == nil)
        #expect(made.lastPathComponent == "scan")
        let ext = target.fileExtension
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: made.path)) == Set((1...11).map { "scan \($0).\(ext)" }))
        for number in 1...11 {
            let page = made.appendingPathComponent("scan \(number).\(ext)")
            #expect(try color(ofPicture: page) == (number - 1) % 3)
            #expect(pixelSize(page) == (sideways ? CGSize(width: 40, height: 60) : CGSize(width: 60, height: 40)))
        }
        #expect(seen.withLock { $0 } == (1...11).map { Double($0) / 11 })
    }

    @Test func aScanOfOnePageStaysOnePicture() async throws {
        let scan = try makeScan("one.tiff", pages: 1)
        let (made, note) = try await Converters.convert(scan, to: .png, options: .init(), into: folder) { _ in }
        #expect(made.lastPathComponent == "one.png" && note == nil)
        #expect(try color(ofPicture: made) == 0)
    }

    /// Saved, counted and undone as one folder, and nothing at all when a page is damaged.
    @Test func aScansPagesAreSavedAsOneResult() async throws {
        let destination = folder.appendingPathComponent("saved", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let scan = try makeScan("scan.tiff", pages: 3), damaged = try makeScan("damaged.tiff", pages: 3)
        try pointPage(2, of: damaged, tag: 279, to: 0)
        let outcome = await ConvertService.run([scan, damaged], to: .png, combining: false, options: .init(),
                                               destination: .folder, folder: destination.path) { _, _ in }
        #expect(outcome.failures == [.badPage("damaged.tiff", number: 2)] && outcome.failedInputs == [damaged])
        #expect(outcome.made.map(\.lastPathComponent) == ["scan"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["scan"])
        #expect(outcome.converted == 1 && outcome.madeFolders == 1 && outcome.sources == [scan])
        #expect(outcome.bytesBefore == ConvertService.size(of: [scan]))
        let pages = try FileManager.default.contentsOfDirectory(at: try #require(outcome.made.first), includingPropertiesForKeys: nil)
        #expect(pages.count == 3 && outcome.bytesAfter == ConvertService.size(of: pages))
        // For Undo: all three are known to be from here.
        #expect(outcome.saved.first?.differences() == .init())
        #expect(ConvertReport(outcome, target: .png, place: "").title == "1 of 2 converted")
    }

    /// An 8×8 page in four strips, marked as a smaller copy of another: `mark` is how.
    private func preview(_ mark: [Int: Int?] = [254: 1]) -> [Int: Int?] {
        [256: 8, 257: 8, 278: 2].merging(mark) { $1 }
    }

    /// The pictures a TIFF of these pages becomes, by the colour of each, and their note.
    private func pictures(of pages: [[Int: Int?]]) async throws -> (colors: [Int?], isFolder: Bool, note: ConvertNote?) {
        let own = folder.appendingPathComponent(UUID().uuidString), scan = own.appendingPathComponent("photo.tiff")
        let out = own.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try handmadeTIFF(pages: pages).write(to: scan)
        let (made, note) = try await Converters.convert(scan, to: .png, options: .init(), into: out) { _ in }
        guard ConvertCatalog.isFolder(made) else { return ([try color(ofPicture: made)], false, note) }
        let count = try FileManager.default.contentsOfDirectory(atPath: made.path).count
        return (try (1...count).map { try color(ofPicture: made.appendingPathComponent("photo \($0).png")) }, true, note)
    }

    /// Cameras and Photoshop put a small copy of the photo in the same file.
    @Test func aPhotosOwnPreviewIsntAPage() async throws {
        // Marked the new way, the old way, first in the file, and one that's damaged.
        for (pages, color) in [([[:], preview()], 0), ([[:], preview([255: 2])], 0), ([preview(), [:]], 1),
                               ([[:], preview([254: 1, 278: 1])], 0)] {
            let made = try await pictures(of: pages)
            #expect(made.colors == [color] && !made.isFolder && made.note == nil)
        }
        // Whichever way round the pages and their previews are.
        for (pages, colors) in [([[:], preview(), [:]], [0, 2]), ([[:], [:], preview()], [0, 1]), ([preview(), [:], [:]], [1, 2]),
                                ([[:], preview([255: 2]), [:], preview()], [0, 2])] {
            let two = try await pictures(of: pages)
            #expect(two.colors == colors && two.isFolder && two.note == nil)
        }

        // The same goes for a PDF, and for every kind of TIFF.
        let photo = folder.appendingPathComponent("photo.tiff"), out = folder.appendingPathComponent("photo.pdf")
        for (littleEndian, big) in [(true, false), (false, false), (true, true), (false, true)] {
            try handmadeTIFF(littleEndian: littleEndian, big: big, pages: [[:], preview(), [:]]).write(to: photo)
            #expect(try await Converters.combinedPDF([photo], out: out, stripLocation: true) == nil)
            #expect(try colors(of: out) == [0, 2])
        }
    }

    /// When in doubt, it's a page.
    @Test func pagesThatMayNotBePreviewsAreKept() async throws {
        #expect(try await pictures(of: [[:], [:], [:]]).colors == [0, 1, 2])
        // All marked, and marked but as large as the rest.
        #expect(try await pictures(of: [preview(), preview(), preview()]).colors == [0, 1, 2])
        #expect(try await pictures(of: [[:], [254: 1], [:]]).colors == [0, 1, 2])
        // Small, but only said to be a page.
        #expect(try await pictures(of: [[:], preview([254: 2]), preview([255: 3])]).colors == [0, 1, 2])
        // A damaged page still fails, with a preview or without.
        for pages in [[[278: 2], preview()], [preview(), [:], [278: 2]], [preview(), preview([254: 1, 278: 1])]] {
            await #expect(throws: ConvertError.self) { try await pictures(of: pages) }
        }
    }

    @Test func aScanThatCantBeCheckedSaysSoAsPictures() async throws {
        let scan = folder.appendingPathComponent("odd.tiff")
        try handmadeTIFF(offsets: 5, lengths: 5).write(to: scan)
        let (_, note) = try await Converters.convert(scan, to: .png, options: .init(), into: folder) { _ in }
        #expect(note?.kind == .unchecked)
        #expect(note?.text == "Its pages couldn't be checked for damage, so make sure nothing's missing.")
    }

    @Test func aScanBecomingPicturesStopsBetweenPages() async throws {
        let scan = try makeScan("long.tiff", pages: 20)
        let made = PageCount()
        let job = Task {
            try await Converters.convert(scan, to: .png, options: .init(), into: folder) { _ in
                if made.addOne() == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }.url
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(made.total == 3)
    }

    /// A page whose media box is 600×800 with a 200×300 crop box at (100, 200): blue
    /// outside the crop, red inside, with a green band along the crop's top edge. As the app
    /// draws it, at twice the size.
    private func croppedPage(rotation: Int) throws -> CGImage {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 600, height: 800)
        let crop = CGRect(x: 100, y: 200, width: 200, height: 300)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(media)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(crop)
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: crop.minX, y: crop.maxY - 30, width: crop.width, height: 30))
        context.endPDFPage()
        context.closePDF()
        let pdf = try #require(PDFDocument(data: data as Data)), page = try #require(pdf.page(at: 0))
        defer { withExtendedLifetime(pdf) {} }
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        guard case .image(let image) = Converters.render(page, scale: 2) else { throw ConvertError.failed("page") }
        return image
    }

    /// The colour at (x, y) from the image's top left, as "r", "g", "b" or "w".
    private func colour(_ image: CGImage, _ x: Int, _ y: Int) -> String {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        switch (pixel[0] > 128, pixel[1] > 128, pixel[2] > 128) {
        case (true, false, false): return "r"
        case (false, true, false): return "g"
        case (false, false, true): return "b"
        case (true, true, true): return "w"
        default: return "?"
        }
    }

    @Test func pdfPagesShowOnlyTheCropBox() throws {
        let image = try croppedPage(rotation: 0)
        // 200×300 points at twice the size.
        #expect((image.width, image.height) == (400, 600))
        // Nothing from outside the crop; the green band is at the top.
        #expect(colour(image, 2, 2) == "g")
        #expect(colour(image, 397, 2) == "g")
        #expect(colour(image, 2, 597) == "r")
        #expect(colour(image, 397, 597) == "r")
        #expect(colour(image, 200, 300) == "r")
    }

    @Test func aRotatedCroppedPageTurnsUpright() throws {
        let image = try croppedPage(rotation: 90)
        #expect((image.width, image.height) == (600, 400))
        // Turned a quarter clockwise: the top edge is now on the right.
        #expect(colour(image, 597, 2) == "g")
        #expect(colour(image, 597, 397) == "g")
        #expect(colour(image, 2, 2) == "r")
        #expect(colour(image, 2, 397) == "r")
        #expect(colour(image, 300, 200) == "r")
    }

    /// The bitmap's size is worked out before anything is allocated: too big at 2×
    /// renders smaller, too big even at 1× is refused.
    @Test func pageImagesStayWithinTheMemoryBudget() {
        let letter = Converters.pageImageSize(CGSize(width: 612, height: 792), rotation: 0, scale: 2)
        #expect(letter == .fits(.init(width: 1224, height: 1584, scale: 2)))
        let turned = Converters.pageImageSize(CGSize(width: 612, height: 792), rotation: 270, scale: 2)
        #expect(turned == .fits(.init(width: 1584, height: 1224, scale: 2)))

        // 8000×8000 points: 1 GB at 2×, so a lower scale that fits 400 MB.
        guard case .fits(let poster) = Converters.pageImageSize(CGSize(width: 8000, height: 8000), rotation: 0,
                                                                  scale: 2)
        else {
            Issue.record("a big page should still render")
            return
        }
        #expect(poster.scale < 2 && poster.scale >= 1)
        #expect((poster.width * 4 + 64) * poster.height <= Converters.pageBitmapBudget)
        #expect(poster.width > 9_000)

        // 14,400 points square (the largest a PDF page may be): 830 MB even at 1×.
        #expect(Converters.pageImageSize(CGSize(width: 14_400, height: 14_400), rotation: 0, scale: 2) == .tooLarge)
        #expect(Converters.pageImageSize(CGSize(width: 0, height: 800), rotation: 0, scale: 2) == .invalid)
        #expect(Converters.pageImageSize(CGSize(width: CGFloat.infinity, height: 800), rotation: 0, scale: 2)
                == .invalid)
        // A smaller budget, for the arithmetic.
        #expect(Converters.pageImageSize(CGSize(width: 100, height: 100), rotation: 0, scale: 2, budget: 30_000)
                == .tooLarge)
        guard case .fits(let small) = Converters.pageImageSize(CGSize(width: 100, height: 100), rotation: 0,
                                                                 scale: 2, budget: 100_000)
        else {
            Issue.record("should fit at a lower scale")
            return
        }
        #expect(small.scale < 2)
        #expect((small.width * 4 + 64) * small.height <= 100_000)
    }

    /// A few frames of H.264 and no sound track.
    private func makeSilentMovie(_ name: String) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        // Once: see `VideoLocationTests.film`.
        let pool = try #require(adaptor.pixelBufferPool)
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            #expect(adaptor.append(try #require(buffer), withPresentationTime: CMTime(value: Int64(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    @Test func soundOnlyFromAVideoWithoutSoundSaysSo() async throws {
        let movie = try await makeSilentMovie("silent.mov")
        #expect(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).count == 1)
        await #expect(throws: ConvertError.noSound("silent.mov")) {
            try await Converters.convert(movie, to: .m4a, options: .init(), into: folder) { _ in }
        }
    }

    @Test func aPDFWithoutTextSaysSo() async throws {
        let pdf = folder.appendingPathComponent("picture.pdf")
        try await Converters.combinedPDF([try makePNG("p.png")], out: pdf, stripLocation: true)
        await #expect(throws: ConvertError.noText("picture.pdf")) {
            try await TextReading.pdf(pdf, out: folder.appendingPathComponent("picture.txt")) { _ in }
        }
    }

    @Test @MainActor func documentsPrintToPDFAndWord() throws {
        let text = NSAttributedString(string: String(repeating: "A line of text.\n", count: 120))
        let pdf = folder.appendingPathComponent("text.pdf")
        try TextSystem.printPDF(text, to: pdf, name: "text")
        #expect((PDFDocument(url: pdf)?.pageCount ?? 0) >= 2)
        #expect(PDFDocument(url: pdf)?.string?.contains("A line of text.") == true)
        let docx = folder.appendingPathComponent("text.docx")
        try TextSystem.writeWord(text, to: docx, name: "text")
        let back = try NSAttributedString(url: docx, options: [:], documentAttributes: nil)
        #expect(back.string.contains("A line of text."))
    }

    @Test func markdownBecomesHTML() async throws {
        let md = folder.appendingPathComponent("notes.md")
        try "# Notes\n\n- a\n- b\n".write(to: md, atomically: true, encoding: .utf8)
        let out = folder.appendingPathComponent("notes.html")
        let note = try await Documents.convert(md, to: .html, useWord: false, out: out)
        #expect(note == nil)
        let html = try String(contentsOf: out, encoding: .utf8)
        #expect(html.contains("<title>notes</title>"))
        #expect(html.contains("<h1>Notes</h1>"))
    }

    @Test func audioBecomesWAV() async throws {
        // Half a second of silence as AIFF, written without any devices.
        let input = folder.appendingPathComponent("tone.aiff")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: input, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
            buffer.frameLength = 22_050
            try file.write(from: buffer)
        }
        let out = folder.appendingPathComponent("tone.wav")
        try await Converters.wav(input, out: out) { _ in }
        let result = try AVAudioFile(forReading: out)
        #expect(result.length == 22_050)
        #expect(result.fileFormat.channelCount == 2)
    }

    /// A tone as an uncompressed 16-bit mono FLAC, with `block` samples in each of its blocks.
    /// `claiming` is how many samples the file says it has.
    private func makeFLAC(_ name: String, block: Int, blocks: Int, claiming: Int? = nil) throws -> URL {
        func checksum(_ bytes: [UInt8], bits: Int, _ polynomial: Int) -> Int {
            let top = 1 << (bits - 1)
            return bytes.reduce(0) { sum, byte in
                (0..<8).reduce(sum ^ Int(byte) << (bits - 8)) { value, _ in
                    (value & top != 0 ? value << 1 ^ polynomial : value << 1) & (top << 1 - 1)
                }
            }
        }
        func big(_ value: Int, _ count: Int) -> [UInt8] {
            (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - $0))) }
        }
        // Smallest and largest block, frame sizes and checksum unknown.
        var bytes = Array("fLaC".utf8) + [0x80]
        for (value, count) in [(34, 3), (block, 2), (block, 2), (0, 6)] { bytes += big(value, count) }
        let samples = claiming ?? block * blocks
        bytes += big(44_100 << 44 | 15 << 36 | samples, 8) + big(0, 16)
        for number in 0..<blocks {
            // 44.1 kHz, mono, 16 bits; the block's number as UTF-8 would have it, then its size.
            var frame: [UInt8] = [0xFF, 0xF8, 0x79, 0x08]
            let character = Character(try #require(Unicode.Scalar(UInt32(number))))
            frame += Array(String(character).utf8) + big(block - 1, 2)
            frame += big(checksum(frame, bits: 8, 0x07), 1)
            frame.append(0x02)
            for sample in 0..<block {
                frame += big(Int(8_000 * sin(Double(number * block + sample) * 0.06)), 2)
            }
            bytes += frame + big(checksum(frame, bits: 16, 0x8005), 2)
        }
        let url = folder.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test func aFLACBecomesWAVWhole() async throws {
        let input = try makeFLAC("tone.flac", block: 4_096, blocks: 30)
        let out = folder.appendingPathComponent("flac.wav")
        let last = OSAllocatedUnfairLock(initialState: 0.0)
        try await Converters.wav(input, out: out) { done in last.withLock { $0 = done } }
        #expect(try AVAudioFile(forReading: out).length == 4_096 * 30)
        #expect(last.withLock { $0 } == 1)
    }

    /// As long as macOS says the M4A is, which leaves out the padding its encoder added.
    @Test func anM4ABecomesWAVWhole() async throws {
        let input = folder.appendingPathComponent("tone.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: input, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 100_000)!
            buffer.frameLength = 100_000
            try file.write(from: buffer)
        }
        let out = folder.appendingPathComponent("tone.wav")
        try await Converters.wav(input, out: out) { _ in }
        #expect(try AVAudioFile(forReading: out).length == 100_000)
    }

    /// macOS opens a FLAC with blocks this small but can't decode it, and asking such a file
    /// how far it has been read ends the app. A macOS that can decode it has to give it all.
    @Test func soundThatOpensButCantBeReadIsAFailure() async throws {
        let input = try makeFLAC("small.flac", block: 47, blocks: 1_000)
        let out = folder.appendingPathComponent("small.wav")
        do {
            try await Converters.wav(input, out: out) { _ in }
            #expect(try AVAudioFile(forReading: out).length == 47_000)
        } catch {
            #expect(error as? ConvertError == .failed("small.flac"))
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
    }

    /// Cut short, or not saying how long it is: never part of the sound as if it were all of it.
    @Test(arguments: [4_096 * 60, 0])
    func soundThatEndsEarlyIsAFailure(claiming: Int) async throws {
        let input = try makeFLAC("short.flac", block: 4_096, blocks: 30, claiming: claiming)
        let out = folder.appendingPathComponent("short.wav")
        await #expect(throws: ConvertError.failed("short.flac")) { try await Converters.wav(input, out: out) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}
