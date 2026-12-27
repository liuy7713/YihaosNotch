import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// PDFs made of photos alone, whose pages go straight into the file. The same photo merged
/// with a PDF goes PDFKit's way, so each kind is held against that. All made on the spot.
final class PhotoPDFTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoPDFTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    deinit { try? FileManager.default.removeItem(at: folder) }

    enum Kind: String, CaseIterable {
        case jpeg, vividJPEG, adobeJPEG, greyJPEG, cmykJPEG, progressive, heaviest
        case png, clearPNG, deepPNG, greyPNG, heic, tiff, clearTIFF, cmykTIFF, greyTIFF

        /// Those the PDF holds as they are.
        var isKept: Bool { [.jpeg, .vividJPEG, .adobeJPEG, .greyJPEG, .progressive].contains(self) }
        var isClear: Bool { self == .clearPNG || self == .clearTIFF }

        var type: UTType {
            switch self {
            case .heic: .heic
            case .png, .clearPNG, .deepPNG, .greyPNG: .png
            case .tiff, .clearTIFF, .cmykTIFF, .greyTIFF: .tiff
            default: .jpeg
            }
        }
        var space: CGColorSpace {
            switch self {
            case .vividJPEG, .heic, .deepPNG: CGColorSpace(name: CGColorSpace.displayP3)!
            case .adobeJPEG: CGColorSpace(name: CGColorSpace.adobeRGB1998)!
            case .greyJPEG, .greyPNG, .greyTIFF: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
            case .cmykJPEG, .cmykTIFF: CGColorSpace(name: CGColorSpace.genericCMYK)!
            default: CGColorSpace(name: CGColorSpace.sRGB)!
            }
        }
        static let writable = allCases.filter { $0 != .heic || PhotoTests.writesHEIC }
    }

    /// 480×320, shaded, with a different square in each corner; `turn` says how to hold it.
    private func makePhoto(_ kind: Kind, turn: Int = 1, name: String? = nil, properties: [CFString: Any] = [:]) throws -> URL {
        let space = kind.space, bits = kind == .deepPNG ? 16 : 8
        let alpha: CGImageAlphaInfo = space.model == .rgb ? (kind.isClear ? .premultipliedLast : .noneSkipLast) : .none
        let context = try #require(CGContext(data: nil, width: 480, height: 320, bitsPerComponent: bits, bytesPerRow: 0, space: space,
                                             bitmapInfo: alpha.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)))
        func fill(_ rgb: (CGFloat, CGFloat, CGFloat), _ box: CGRect, _ clear: Bool = false) throws {
            let parts: [CGFloat] = switch space.model {
            case .monochrome: [(rgb.0 + rgb.1 * 2 + rgb.2) / 4]
            case .cmyk: [1 - rgb.0, 1 - rgb.1, 1 - rgb.2, 0.1]
            default: [rgb.0, rgb.1, rgb.2]
            }
            context.setFillColor(try #require(CGColor(colorSpace: space, components: parts + [clear ? 0.5 : 1])))
            context.fill(box)
        }
        for step in 0..<48 {
            let shade = CGFloat(step) / 60 + 0.1
            try fill((shade, 0.5, 1 - shade), CGRect(x: step * 10, y: 0, width: 10, height: 320))
        }
        if kind == .heaviest {
            // Every pixel its own, so that there's a lot to keep.
            let bytes = try #require(context.data).bindMemory(to: UInt32.self, capacity: context.bytesPerRow / 4 * 320)
            var seed: UInt32 = 7
            for index in 0..<(context.bytesPerRow / 4 * 320) {
                seed = seed &* 1664525 &+ 1013904223
                bytes[index] = seed >> 8 | 0x404040
            }
        }
        if kind.isClear { context.clear(CGRect(x: 160, y: 100, width: 160, height: 120)) }
        try fill((1, 0, 0), CGRect(x: 0, y: 240, width: 80, height: 80))
        try fill((0, 1, 0), CGRect(x: 400, y: 240, width: 80, height: 80))
        try fill((0, 0, 1), CGRect(x: 0, y: 0, width: 80, height: 80))
        try fill((1, 1, 0), CGRect(x: 400, y: 0, width: 80, height: 80), kind.isClear)
        let url = folder.appendingPathComponent(name ?? "\(kind) \(turn).\(kind.type.preferredFilenameExtension ?? "jpg")")
        let to = try #require(CGImageDestinationCreateWithURL(url as CFURL, kind.type.identifier as CFString, 1, nil))
        var all = properties
        all[kCGImagePropertyOrientation] = turn
        all[kCGImageDestinationLossyCompressionQuality] = kind == .heaviest ? 1 : 0.9
        if kind == .progressive { all[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: true] }
        CGImageDestinationAddImage(to, try #require(context.makeImage()), all as CFDictionary)
        #expect(CGImageDestinationFinalize(to))
        return url
    }

    /// A page of a PDF as bytes, on white, and its size in points.
    private func draw(_ url: URL, page number: Int = 0) throws -> (size: CGSize, bytes: [UInt8]) {
        let page = try #require(PDFDocument(url: url)?.page(at: number)), size = page.bounds(for: .mediaBox).size
        let width = Int(size.width.rounded()) / 4, height = Int(size.height.rounded()) / 4
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                                 bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: 0.25, y: 0.25)
            page.draw(with: .mediaBox, to: context)
        }
        return (size, bytes)
    }

    private func blankPDF() throws -> URL {
        let url = folder.appendingPathComponent("blank.pdf")
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return url
    }

    /// How far two pages are apart: on average, and in how many of a thousand places a lot.
    private func apart(_ one: [UInt8], _ other: [UInt8]) -> (mean: Double, many: Int) {
        guard one.count == other.count, !one.isEmpty else { return (255, 1000) }
        let steps = zip(one, other).map { abs(Int($0) - Int($1)) }
        return (Double(steps.reduce(0, +)) / Double(steps.count), steps.count { $0 > 24 } * 1000 / steps.count)
    }

    @Test(arguments: Kind.writable)
    func aPageLooksAsPDFKitMakesIt(_ kind: Kind) async throws {
        let blank = try blankPDF()
        // PDFKit's way loses some of a turned one's fine detail, and of its CMYK colours.
        for turn in [.heaviest, .cmykJPEG, .cmykTIFF].contains(kind) ? 1...1 : 1...8 {
            let photo = try makePhoto(kind, turn: turn)
            let straight = folder.appendingPathComponent("straight \(turn).pdf"), kit = folder.appendingPathComponent("kit \(turn).pdf")
            try await Converters.combinedPDF([photo], out: straight, stripLocation: true)
            try await Converters.combinedPDF([photo, blank], out: kit, stripLocation: true)
            let (made, wanted) = (try draw(straight), try draw(kit))
            #expect(abs(made.size.width - wanted.size.width) < 0.01 && abs(made.size.height - wanted.size.height) < 0.01, "\(turn)")
            // Compressed twice or once, the edges of a square differ a little.
            let (mean, many) = apart(made.bytes, wanted.bytes)
            #expect(mean < 1.5 && many < 5, "turn \(turn): \(mean), \(many)")
        }
    }

    /// The same colours however it was held, and the right way up.
    @Test(arguments: Kind.writable.filter { $0 != .heaviest })
    func aTurnedPhotoIsTheSamePicture(_ kind: Kind) async throws {
        func page(_ turn: Int) async throws -> (size: CGSize, bytes: [UInt8]) {
            let out = folder.appendingPathComponent("turned \(turn).pdf")
            try await Converters.combinedPDF([try makePhoto(kind, turn: turn)], out: out, stripLocation: true)
            return try draw(out)
        }
        let stored = try await page(1), w = Int(stored.size.width.rounded()) / 4, h = Int(stored.size.height.rounded()) / 4
        for turn in 2...8 {
            let shown = try await page(turn), wide = turn < 5 ? w : h
            #expect((shown.size.width > shown.size.height) == (turn < 5))
            try #require(shown.bytes.count == stored.bytes.count)
            var back = [UInt8](repeating: 0, count: stored.bytes.count)
            for y in 0..<h { for x in 0..<w {
                // Where EXIF's Orientation puts what's stored at x and y, from the top left.
                let (across, down) = switch turn {
                case 2: (w - 1 - x, y)
                case 3: (w - 1 - x, h - 1 - y)
                case 4: (x, h - 1 - y)
                case 5: (y, x)
                case 6: (h - 1 - y, x)
                case 7: (h - 1 - y, w - 1 - x)
                default: (y, w - 1 - x)
                }
                for part in 0..<4 { back[(y * w + x) * 4 + part] = shown.bytes[(down * wide + across) * 4 + part] }
            } }
            let (mean, many) = apart(back, stored.bytes)
            #expect(mean < 1.5 && many < 10, "turn \(turn): \(mean), \(many)")
        }
    }

    /// Nor are a photo's own bytes compressed again, unless it's one that would make the PDF
    /// much larger or that not every viewer reads.
    @Test(arguments: Kind.writable)
    func onlyUsualJPEGsAreKeptAsTheyAre(_ kind: Kind) async throws {
        let photo = try makePhoto(kind, turn: 6), out = folder.appendingPathComponent("out.pdf")
        try await Converters.combinedPDF([photo], out: out, stripLocation: true)
        let pdf = try Data(contentsOf: out), plain = PlainJPEG.picture(in: try Data(contentsOf: photo))
        #expect((plain.map { pdf.range(of: $0) != nil } ?? false) == kind.isKept)
        #expect(kind.isClear || pdf.range(of: Data("/DCTDecode".utf8)) != nil)
    }

    /// What a JPEG says about where it was taken isn't part of its picture, nor is what comes
    /// after it.
    @Test func aKeptPhotoTellsNothing() async throws {
        let place: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Placecity"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Placecomment",
                                             kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
        ]
        let photo = try makePhoto(.vividJPEG, properties: place), alone = try makePhoto(.vividJPEG, name: "alone.jpg")
        var whole = try Data(contentsOf: photo)
        #expect(whole.range(of: Data("Placecity".utf8)) != nil && whole.range(of: Data("Exif".utf8)) != nil)
        // A comment, and a phone's second picture with a place of its own.
        whole.insert(contentsOf: [0xFF, 0xFE, 0, 9] + Data("Placeno".utf8), at: 2)
        whole += whole
        try whole.write(to: photo)
        for strip in [true, false] {
            let out = folder.appendingPathComponent("\(strip).pdf")
            try await Converters.combinedPDF([photo], out: out, stripLocation: strip)
            let pdf = try Data(contentsOf: out)
            for said in ["Place", "GPS", "Exif", "2026:01:02"] { #expect(pdf.range(of: Data(said.utf8)) == nil, "\(said)") }
            let picture = try #require(PlainJPEG.picture(in: try Data(contentsOf: alone)))
            #expect(pdf.range(of: picture) != nil)
        }
    }

    /// A JPEG that was cut short still gives what's there of it, as before.
    @Test func aPhotoCutShortGoesTheOldWay() async throws {
        let photo = try makePhoto(.jpeg), whole = try Data(contentsOf: photo), out = folder.appendingPathComponent("out.pdf")
        try whole.prefix(whole.count * 2 / 3).write(to: photo)
        #expect(PlainJPEG.picture(in: try Data(contentsOf: photo)) == nil)
        try await Converters.combinedPDF([photo], out: out, stripLocation: true)
        #expect(PDFDocument(url: out)?.pageCount == 1)
    }

    @Test func nothingIsLeftOfAPDFThatFailsOrIsStopped() async throws {
        let photo = try makePhoto(.jpeg), bad = folder.appendingPathComponent("bad.jpg"), out = folder.appendingPathComponent("out.pdf")
        try Data("not a photo".utf8).write(to: bad)
        await #expect(throws: ConvertError.unreadable("bad.jpg")) {
            try await Converters.combinedPDF([photo, photo, bad], out: out, stripLocation: true)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        await #expect(throws: CancellationError.self) {
            try await Converters.combinedPDF([photo, photo, photo], out: out, stripLocation: true) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: Taking a JPEG apart, on made-up ones

    private static let tables: [UInt8] = [0xFF, 0xDB, 0, 4, 1, 2]
    private static let scan: [UInt8] = [0xFF, 0xDA, 0, 4, 9, 9, 1, 0xFF, 0, 2, 0xFF, 0xD0, 3, 0xFF, 0xD7, 4]
    private static func frame(_ marker: UInt8 = 0xC0, bits: UInt8 = 8, ids: [UInt8] = [1, 2, 3], height: UInt8 = 5) -> [UInt8] {
        [0xFF, marker, 0, UInt8(8 + ids.count * 3), bits, 0, height, 0, 5, UInt8(ids.count)] + ids.flatMap { [$0, 0x11, 0] }
    }
    private static func adobe(_ transform: UInt8) -> [UInt8] {
        [0xFF, 0xEE, 0, 14] + Array("Adobe".utf8) + [0, 100, 0, 0, 0, 0, transform]
    }
    private static func file(_ parts: [UInt8]...) -> Data { Data([0xFF, 0xD8] + parts.flatMap(\.self) + [0xFF, 0xD9]) }

    @Test func whatIsntThePictureIsLeftOut() {
        let profile = [0xFF, 0xE2, 0, 16] + Array("ICC_PROFILE\0".utf8) + [1, 1], preview: [UInt8] = [0xFF, 0xE1, 0, 6, 0xFF, 0xD8, 0xFF, 0xD9]
        let second: [UInt8] = [0xFF, 0xE2, 0, 6] + Array("MPF\0".utf8), padding: [UInt8] = [0xFF, 0xFF]
        let whole = Self.file(preview, profile, second, Self.tables, padding, Self.adobe(1), Self.frame(), Self.scan, Self.tables, Self.scan)
        let plain = Self.file(profile, Self.tables, Self.adobe(1), Self.frame(), Self.scan, Self.tables, Self.scan)
        #expect(PlainJPEG.picture(in: whole + whole) == plain)
        #expect(PlainJPEG.picture(in: plain) == plain)
        // Part of something larger, whose bytes aren't counted from 0.
        #expect(PlainJPEG.picture(in: (Data([7, 7]) + whole).dropFirst(2)) == plain)
        for length in 0..<whole.count { #expect(PlainJPEG.picture(in: whole.prefix(length)) == nil, "\(length)") }
    }

    @Test func unusualOnesArentTaken() {
        #expect(PlainJPEG.picture(in: Self.file(Self.frame(0xC2), Self.scan)) != nil)
        #expect(PlainJPEG.picture(in: Self.file(Self.adobe(0), Self.frame(ids: [1]), Self.scan)) != nil)
        for parts in [[Self.frame(ids: [1, 2, 3, 4]), Self.scan], [Self.frame(ids: Array("RGB".utf8)), Self.scan],
                      [Self.adobe(0), Self.frame(), Self.scan], [Self.frame(), Self.adobe(2), Self.scan],
                      [Self.frame(bits: 12), Self.scan], [Self.frame(height: 0), Self.scan], [Self.frame(0xC3), Self.scan],
                      [Self.frame(0xC9), Self.scan], [Self.frame(), [0xFF, 0xCC, 0, 2], Self.scan], [Self.frame(), Self.frame(), Self.scan],
                      [Self.scan], [Self.frame()], []] {
            #expect(PlainJPEG.picture(in: Data([0xFF, 0xD8] + parts.flatMap(\.self) + [0xFF, 0xD9])) == nil)
        }
        #expect(PlainJPEG.picture(in: Data("GIF89a".utf8)) == nil)
    }
}
