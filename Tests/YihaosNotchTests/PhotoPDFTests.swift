import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Synchronization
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
    private func makePhoto(_ kind: Kind, turn: Int = 1, name: String? = nil, space: CGColorSpace? = nil,
                           properties: [CFString: Any] = [:]) throws -> URL {
        let space = space ?? kind.space, bits = kind == .deepPNG ? 16 : 8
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
        let pdf = try #require(PDFDocument(url: url)), page = try #require(pdf.page(at: number)), size = page.bounds(for: .mediaBox).size
        defer { withExtendedLifetime(pdf) {} }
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
        // How it's turned is the same for all that are kept, and for all that aren't. (PDFKit's way
        // loses some of a turned one's fine detail, and of its CMYK colours.)
        for turn in [.jpeg, .png].contains(kind) || everyCase && ![.heaviest, .cmykJPEG, .cmykTIFF].contains(kind) ? 1...8 : 1...1 {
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

    /// The same colours however it was held, and the right way up. (Those with clear parts are held
    /// against the photo itself below: macOS shrinks them for `draw` a little to one side, so two
    /// turned apart differ along every edge, though both are exactly the photo.)
    @Test(arguments: Kind.writable.filter { $0 != .heaviest && !$0.isClear })
    func aTurnedPhotoIsTheSamePicture(_ kind: Kind) async throws {
        func page(_ turn: Int) async throws -> (size: CGSize, bytes: [UInt8]) {
            let out = folder.appendingPathComponent("turned \(turn).pdf")
            try await Converters.combinedPDF([try makePhoto(kind, turn: turn)], out: out, stripLocation: true)
            return try draw(out)
        }
        let stored = try await page(1), w = Int(stored.size.width.rounded()) / 4, h = Int(stored.size.height.rounded()) / 4
        // The usual two in every way; the others as a phone and a scanner turn them.
        for turn in [.jpeg, .heic].contains(kind) || everyCase ? Array(2...8) : [3, 6] {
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

    /// Held against the photo itself, as macOS draws it: redrawing it for the PDF moves no
    /// colours, whatever profile it came in, and a small one with clear parts fills its page.
    /// (PDFKit's own page put that in small, with a margin, and what's half clear came out pale.)
    @Test(arguments: Kind.writable.filter { $0 != .heaviest })
    func theColoursAreThePhotos(_ kind: Kind) async throws {
        for turn in kind.isClear ? 1...8 : 1...1 {
            let photo = try makePhoto(kind, turn: turn), out = folder.appendingPathComponent("out \(turn).pdf")
            try await Converters.combinedPDF([photo], out: out, stripLocation: true)
            let made = try draw(out)
            let source = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil))
            // The right way up, as macOS turns it.
            let image = try #require(turn == 1 ? CGImageSourceCreateImageAtIndex(source, 0, nil) : CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 480,
            ] as CFDictionary))
            let width = Int(made.size.width.rounded()) / 4, height = Int(made.size.height.rounded()) / 4
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            try bytes.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                                     bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                context.setFillColor(.white)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            let (mean, many) = apart(made.bytes, bytes)
            #expect(mean < 2 && many < 12, "turn \(turn): \(mean), \(many)")
        }
    }

    // MARK: Nothing but the picture

    /// macOS's profile of that name with `word` in place of some of its own: the same colours.
    private static func profile(_ name: CFString, saying word: String) throws -> CGColorSpace {
        var data = try #require(CGColorSpace(name: name)?.copyICCData()) as Data
        // Older profiles say what they are in ASCII, newer ones in UTF-16.
        for (old, coding) in [("sRGB IEC61966-2.1", String.Encoding.ascii), ("Display P3", .utf16BigEndian), ("Adobe RGB (1998)", .ascii),
                              ("Generic Gray Gamma 2.2 Profile", .utf16BigEndian), ("Generic CMYK Profile", .utf16BigEndian)] {
            let new = word.padding(toLength: old.count, withPad: "x", startingAt: 0)
            guard let there = data.range(of: try #require(old.data(using: coding))) else { continue }
            data.replaceSubrange(there, with: try #require(new.data(using: coding)))
            return try #require(CGColorSpace(iccData: data as CFData))
        }
        throw ConvertError.failed("no words in \(name)")
    }

    /// Everything in a PDF that can be read, also what's compressed in it, as bytes.
    private func contents(_ url: URL) throws -> Data {
        let pdf = try Data(contentsOf: url)
        var all = pdf, at = pdf.startIndex
        while let start = pdf.range(of: Data("stream".utf8), in: at..<pdf.endIndex),
              let end = pdf.range(of: Data("endstream".utf8), in: start.upperBound..<pdf.endIndex) {
            let body = pdf[start.upperBound..<end.lowerBound].drop { $0 == 13 || $0 == 10 }
            // Without the two bytes that say it's zlib, which Foundation doesn't want.
            if let plain = try? (Data(body.dropFirst(2)) as NSData).decompressed(using: .zlib) { all += plain as Data }
            at = end.upperBound
        }
        return all
    }

    private func says(_ word: String, _ data: Data) -> Bool {
        [String.Encoding.ascii, .utf16BigEndian, .utf16LittleEndian].contains { data.range(of: word.data(using: $0)!) != nil }
    }

    /// Every colour profile in a PDF, those inside its JPEGs too.
    private func profiles(_ contents: Data) -> [Data] {
        var found: [Data] = [], at = contents.startIndex
        // Each says how long it is at its start, and "acsp" 36 bytes in.
        while let mark = contents.range(of: Data("acsp".utf8), in: at..<contents.endIndex) {
            at = mark.upperBound
            guard mark.lowerBound - contents.startIndex >= 36 else { continue }
            let start = mark.lowerBound - 36
            let size = contents[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
            if size > 128, start + size <= contents.endIndex { found.append(contents[start..<start + size]) }
        }
        return found
    }

    private static let known = [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.genericGrayGamma2_2].map { CGColorSpace(name: $0)!.copyICCData()! as Data }

    /// Two colours, 64 by 48, in Display P3 with "SecretTown" for a name.
    private static let heicWithWords = """
        AAAAJGZ0eXBoZWljAAAAAG1pZjFNaVBybWlhZk1pSEJoZWljAAADl21ldGEAAAAAAAAAIWhkbHIA
        AAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAA
        AAABAAAADnBpdG0AAAAAAAEAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAvdp
        cHJwAAAC1mlwY28AAAIkY29scnByb2YAAAIYYXBwbAQAAABtbnRyUkdCIFhZWiAH5gABAAEAAAAA
        AABhY3NwQVBQTAAAAABBUFBMAAAAAAAAAAAAAAAAAAAAAAAA9tYAAQAAAADTLWFwcGwAAAAAAAAA
        AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAApkZXNjAAAA/AAAADBjcHJ0
        AAABLAAAAFB3dHB0AAABfAAAABRyWFlaAAABkAAAABRnWFlaAAABpAAAABRiWFlaAAABuAAAABRy
        VFJDAAABzAAAACBjaGFkAAAB7AAAACxiVFJDAAABzAAAACBnVFJDAAABzAAAACBtbHVjAAAAAAAA
        AAEAAAAMZW5VUwAAABQAAAAcAFMAZQBjAHIAZQB0AFQAbwB3AG5tbHVjAAAAAAAAAAEAAAAMZW5V
        UwAAADQAAAAcAEMAbwBwAHkAcgBpAGcAaAB0ACAAQQBwAHAAbABlACAASQBuAGMALgAsACAAMgAw
        ADIAMlhZWiAAAAAAAAD21QABAAAAANMsWFlaIAAAAAAAAIPfAAA9v////7tYWVogAAAAAAAASr8A
        ALE3AAAKuVhZWiAAAAAAAAAoOAAAEQsAAMi5cGFyYQAAAAAAAwAAAAJmZgAA8qcAAA1ZAAAT0AAA
        CltzZjMyAAAAAAABDEIAAAXe///zJgAAB5MAAP2Q///7ov///aMAAAPcAADAbgAAAAxjbGxpAMsA
        QAAAABRpc3BlAAAAAAAAAEAAAAAwAAAACWlyb3QAAAAAEHBpeGkAAAAAAwgICAAAAHFodmNDAQNw
        AAAAsAAAAAAAHvAA/P34+AAACwOgAAEAF0ABDAH//wNwAAADALAAAAMAAAMAHnAkoQABACNCAQED
        cAAAAwCwAAADAAADAB6gFCBBwYxOIe5FlU3AgIGAIKIAAQAJRAHAYoshAUyQAAAAGWlwbWEAAAAA
        AAAAAQABBoECAwWGhAAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAPLAAAANwAAAAFtZGF0AAAAAAAA
        AEcAAAAzKAGvo0f3yr/Ui/IelNgVZz4qzRoftUOPBdjZVdGfheEM2Tcv33N/SvWq8EcVKpYc6Tdj
        """

    @Test(arguments: Kind.allCases)
    func noWordsOfAColourProfile(_ kind: Kind) async throws {
        let name = try #require(kind.space.name)
        let photo = kind == .heic ? folder.appendingPathComponent("made before.heic")
            : try makePhoto(kind, turn: 6, space: try Self.profile(name, saying: "Secret")), blank = try blankPDF()
        // Not every macOS writes a HEIC with the profile it's given, so this one is from macOS 27.
        if kind == .heic { try #require(Data(base64Encoded: Self.heicWithWords, options: .ignoreUnknownCharacters)).write(to: photo) }
        let source = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil))
        let inUse = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)?.colorSpace?.copyICCData()) as Data
        // The words are there to begin with. (macOS writes some PNGs without theirs, and macOS 15
        // takes most profiles for the one of its own they're made from; CMYK ones keep their words.)
        let given = try Self.profile(name, saying: "Secret").copyICCData().map { $0 as Data }
        let canHaveWords = kind == .heic || given.map { says("Secret", $0) } == true
        #expect(try kind.type == .png || !canHaveWords || says("Secret", kind == .heic ? Data(contentsOf: photo) : inUse))
        if #available(macOS 26, *) { #expect(canHaveWords) } else { #expect(canHaveWords || kind.space.model != .cmyk) }
        // By itself, and PDFKit's way.
        for (number, (inputs, strip)) in [([photo], true), ([photo], false), ([photo, blank], true)].enumerated() {
            let out = folder.appendingPathComponent("out \(number).pdf")
            try await Converters.combinedPDF(inputs, out: out, stripLocation: strip)
            let all = try contents(out), found = profiles(all)
            #expect(!says("Secret", all))
            #expect(!found.isEmpty && found.allSatisfy(Self.known.contains), "\(found.map(\.count))")
        }
    }

    /// Whatever else a file says, however it's hidden, the PDF is the same as without it.
    @Test func aPDFIsTheSameWhateverThePhotoSays() async throws {
        /// But for when it was made, and a number that comes from that.
        func made(_ photo: Data, _ name: String) async throws -> (Data, Data) {
            let input = folder.appendingPathComponent("\(name).jpg"), out = folder.appendingPathComponent("\(name).pdf")
            try photo.write(to: input)
            try await Converters.combinedPDF([input], out: out, stripLocation: false)
            var text = try #require(String(data: try Data(contentsOf: out), encoding: .isoLatin1))
            text.replace(/D:\d{14}Z00'00'/, with: "")
            text.replace(/\/ID \[[^\]]*\]/, with: "")
            return (Data(text.unicodeScalars.map { UInt8($0.value) }), try contents(out))
        }
        func segment(_ marker: UInt8, _ body: [UInt8]) -> [UInt8] {
            [0xFF, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 255)] + body
        }
        let clean = try Data(contentsOf: makePhoto(.jpeg)), secret = Array("SecretTown".utf8)
        let long = Array(String(repeating: "SecretTown", count: 7).utf8.prefix(64))
        let place: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "SecretTown"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "SecretTown", kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
        ]
        let withPlace = try Data(contentsOf: makePhoto(.jpeg, name: "place.jpg", properties: place))
        #expect(says("SecretTown", withPlace))
        let hidden: [String: [UInt8]] = [
            "comment": segment(0xFE, secret), "exif": segment(0xE1, Array("Exif\0\0".utf8) + secret),
            // Adobe's block with more than its 12 bytes, or words where its version and flags go.
            "adobe, longer": segment(0xEE, Array("Adobe".utf8) + [0, 100, 0, 0, 0, 0, 1] + secret),
            "adobe, flags": segment(0xEE, Array("AdobeSecret".utf8) + [1]),
            "a profile that isn't one": segment(0xE2, Array("ICC_PROFILE\0".utf8) + [1, 1] + secret),
            "part of a profile": segment(0xE2, Array("ICC_PROFILE\0".utf8) + [7, 9] + secret),
            // A table that nothing in the picture uses.
            "a spare table of steps": segment(0xDB, [3] + long),
            "a second picture's list": segment(0xE2, Array("MPF\0".utf8) + secret), "an unknown block": segment(0xEB, secret),
        ]
        let (wanted, _) = try await made(clean, "clean")
        for (name, bytes) in hidden {
            var photo = clean
            photo.insert(contentsOf: bytes, at: 2)
            let (pdf, all) = try await made(photo, name)
            #expect(pdf == wanted && !says("Secret", all), "\(name)")
        }
        // After the picture's data, and after the file's end.
        let end = clean.count - 2
        for (name, photo) in [("in the data", clean.prefix(end) + secret + clean.suffix(2)), ("after it", clean + secret), ("twice", clean + withPlace),
                              ("its own words", withPlace)] {
            let (pdf, all) = try await made(photo, name)
            #expect(!says("Secret", all), "\(name)")
            #expect(pdf == wanted, "\(name)")
        }
    }

    /// Nor what a clear part of a picture had in it before it was made clear.
    @Test func nothingIsLeftUnderWhatsClear() async throws {
        let secret = Array("SecretTownSecretTown".utf8), side = 64
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for index in 0..<side * side / 2 {
            for part in 0..<3 { bytes[index * 4 + part] = secret[(index * 3 + part) % secret.count] }
            bytes[index * 4 + 3] = 0
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        #expect(Converters.pixels(of: image)?.dataProvider?.data.map { says("SecretTown", $0 as Data) } == false)
    }

    /// Every pixel of one that's partly clear is in the PDF as it was, and how clear it is: also with
    /// rows longer than are packed at once, and fine detail that can't be packed.
    @Test(arguments: [(1, 1), (3, 200), (6001, 7), (640, 480)]) func clearPixelsAreKeptExactly(width: Int, height: Int) async throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4), seed: UInt32 = 7
        for index in 0..<width * height {
            seed = seed &* 1664525 &+ 1013904223
            // Wholly clear, not at all, and one in between.
            let clear = [0, 255, 51][index % 3]
            for part in 0..<3 where clear > 0 { bytes[index * 4 + part] = UInt8(truncatingIfNeeded: seed >> (8 + part * 8)) }
            bytes[index * 4 + 3] = UInt8(clear)
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB)), photo = folder.appendingPathComponent("clear.png")
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let to = try #require(CGImageDestinationCreateWithURL(photo as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(to, image, nil)
        try #require(CGImageDestinationFinalize(to))
        let out = folder.appendingPathComponent("clear.pdf")
        try await Converters.combinedPDF([photo], out: out, stripLocation: true)

        let pdf = try #require(CGPDFDocument(out as CFURL)), page = try #require(pdf.page(at: 1)?.dictionary)
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?, picture: CGPDFStreamRef?, mask: CGPDFStreamRef?
        CGPDFDictionaryGetDictionary(page, "Resources", &resources)
        CGPDFDictionaryGetDictionary(try #require(resources), "XObject", &objects)
        CGPDFDictionaryGetStream(try #require(objects), "P", &picture)
        let stream = try #require(picture), about = try #require(CGPDFStreamGetDictionary(stream))
        CGPDFDictionaryGetStream(about, "SMask", &mask)
        let clear = try #require(mask)
        var format = CGPDFDataFormat.raw
        let colours = [UInt8](try #require(CGPDFStreamCopyData(stream, &format)) as Data)
        let clearness = [UInt8](try #require(CGPDFStreamCopyData(clear, &format)) as Data)
        withExtendedLifetime(pdf) {}
        let count = width * height
        let clearWanted: [UInt8] = stride(from: 3, to: count * 4, by: 4).map { bytes[$0] }
        #expect(clearness == clearWanted)
        // Going through "how much of it shows" and back rounds a half-clear colour: by a step of 255/51 at most.
        #expect(colours.count == count * 3)
        var wrong = 0
        for (index, colour) in colours.enumerated() {
            let pixel = index / 3 * 4, wanted = Int(bytes[pixel + index % 3])
            let isBetween = bytes[pixel + 3] == 51
            if abs(Int(colour) - wanted) > (isBetween ? 5 : 0) { wrong += 1 }
        }
        #expect(wrong == 0)
    }

    /// A JPEG that was cut short still gives what's there of it, as before.
    @Test func aPhotoCutShortGoesTheOldWay() async throws {
        let photo = try makePhoto(.jpeg), whole = try Data(contentsOf: photo), out = folder.appendingPathComponent("out.pdf")
        try whole.prefix(whole.count * 2 / 3).write(to: photo)
        try await Converters.combinedPDF([photo], out: out, stripLocation: true)
        #expect(PDFDocument(url: out)?.pageCount == 1)
    }

    /// Photos are made ready two at a time, but each is on its own page, in order, looking as
    /// it does alone: also beside clear ones and scans, which wait for their turn, and beside one
    /// with the same numbers in every pixel that means other colours by them.
    @Test func manyPhotosKeepTheirOrder() async throws {
        let kinds = Kind.writable, turns = [1, 6, 3, 8, 5]
        var photos: [URL] = [], alone: [(size: CGSize, bytes: [UInt8])] = []
        for (number, kind) in (kinds + kinds.reversed()).enumerated() {
            let photo = folder.appendingPathComponent("\(number)").appendingPathExtension(try makePhoto(kind).pathExtension)
            try FileManager.default.moveItem(at: makePhoto(kind, turn: turns[number % turns.count]), to: photo)
            let out = folder.appendingPathComponent("alone \(number).pdf")
            try await Converters.combinedPDF([photo], out: out, stripLocation: true)
            photos.append(photo)
            alone.append(try draw(out))
        }
        // And some that can't be taken for each other, large and small by turns.
        for number in 0..<12 {
            let side = number.isMultiple(of: 2) ? 1600 : 200
            let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: CGFloat(number) / 12, green: 0.5, blue: 1 - CGFloat(number) / 12, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let photo = folder.appendingPathComponent("plain \(number).jpg"), out = folder.appendingPathComponent("plain \(number).pdf")
            let to = try #require(CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(to, try #require(context.makeImage()), nil)
            try #require(CGImageDestinationFinalize(to))
            try await Converters.combinedPDF([photo], out: out, stripLocation: true)
            photos.append(photo)
            alone.append(try draw(out))
        }
        #expect(Set(alone.suffix(12).map { $0.bytes[0] }).count == 12)
        let out = folder.appendingPathComponent("all of them.pdf")
        let added = Mutex(0)
        try await Converters.combinedPDF(photos, out: out, stripLocation: true) { added.withLock { $0 += 1 } }
        #expect(PDFDocument(url: out)?.pageCount == photos.count && added.withLock { $0 } == photos.count)
        for (number, page) in alone.enumerated() {
            let made = try draw(out, page: number)
            #expect(made.size == page.size && made.bytes == page.bytes, "\(photos[number].lastPathComponent), page \(number + 1)")
        }
        // One that can't be read is named in its turn, wherever it is.
        let bad = folder.appendingPathComponent("bad.heic")
        try Data("not a photo".utf8).write(to: bad)
        for place in 0...3 {
            var some = Array(photos.prefix(3))
            some.insert(bad, at: place)
            await #expect(throws: ConvertError.unreadable("bad.heic")) {
                try await Converters.combinedPDF(some, out: self.folder.appendingPathComponent("bad \(place).pdf"), stripLocation: true)
            }
        }
    }

    /// The PDF is put together here, not by macOS, which mends a wrong one without a word. Read
    /// from its first byte to its last, going by what it says of itself.
    @Test func aPDFOfManyPagesKeepsToTheFormat() async throws {
        let kinds: [(Kind, Int)] = [(.jpeg, 1), (.clearPNG, 1), (.greyJPEG, 1), (.vividJPEG, 6), (.heaviest, 1), (.clearTIFF, 3), (.png, 8)]
        let photos = try kinds.enumerated().map {
            try makePhoto($1.0, turn: $1.1, name: "\($0).\($1.0.type.preferredFilenameExtension ?? "")")
        }
        // Each one again and again, not always after the same one.
        let order = (0..<120).map { ($0 + $0 / photos.count) % photos.count }
        let out = folder.appendingPathComponent("out.pdf")
        try await Converters.combinedPDF(order.map { photos[$0] }, out: out, stripLocation: true)
        let data = try Data(contentsOf: out)
        var at = 0
        /// The next line. None is longer than PDF allows outside a stream.
        func line() throws -> String {
            let end = try #require(data[at...].firstIndex(of: 0x0A))
            defer { at = end + 1 }
            #expect(end - at <= 255, "at \(at)")
            return String(decoding: data[at..<end], as: UTF8.self)
        }
        func numbers(after word: String, in text: String) -> [Int] {
            text.components(separatedBy: word).dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
        }
        #expect(try line() == "%PDF-1.4")
        _ = try line()
        var places: [Int: Int] = [:], objects: [Int: String] = [:], table = 0
        while true {
            table = at
            let first = try line()
            if first == "xref" { break }
            try #require(first.hasSuffix(" 0 obj"), "at \(table)")
            let number = try #require(Int(first.dropLast(6)))
            #expect(places.updateValue(table, forKey: number) == nil)
            var words = "", next = try line()
            while next != "endobj", next != "stream" { (words, next) = (words + next + "\n", try line()) }
            if next == "stream" {
                let body = try data[at..<at + #require(numbers(after: "/Length ", in: words).first)]
                at = body.endIndex
                if words.contains("/FlateDecode") {
                    // In zlib's format to its last four bytes, a sum of all that's in it.
                    let plain = try (Data(body.dropFirst(2)) as NSData).decompressed(using: .zlib) as Data
                    var a: UInt32 = 1, b: UInt32 = 0
                    for byte in plain {
                        a = (a + UInt32(byte)) % 65521
                        b = (b + a) % 65521
                    }
                    let sum = withUnsafeBytes(of: (b << 16 | a).bigEndian) { Data($0) }
                    #expect(body.prefix(2) == Data([0x78, 0x9C]) && body.suffix(4) == sum, "\(number)")
                }
                try #require(data[at...].starts(with: Data("\nendstream\nendobj\n".utf8)), "\(number)")
                at += 18
            }
            objects[number] = words
        }
        // The table has every object there is, where it is.
        let count = objects.count + 1
        #expect(try line() == "0 \(count)" && line() == "0000000000 65535 f ")
        for number in 1..<count {
            let entry = try line()
            #expect(entry.utf8.count == 19 && entry.hasSuffix(" 00000 n ") && Int(entry.prefix(10)) == places[number], "\(number)")
        }
        #expect(try line() == "trailer" && line() == "<< /Size \(count) /Root 1 0 R >>" && line() == "startxref")
        #expect(try line() == "\(table)" && line() == "%%EOF" && at == data.count)
        // Its pages, in order, each with its own picture.
        #expect(objects[1] == "<< /Type /Catalog /Pages 2 0 R >>\n")
        let list = try #require(objects[2])
        let pages = list.components(separatedBy: "\n").compactMap { $0.hasSuffix(" 0 R") ? Int($0.dropLast(4)) : nil }
        #expect(numbers(after: "/Count ", in: list) == [order.count] && pages.count == order.count && Set(pages).count == order.count)
        let shown = try pages.map { page in
            let words = try #require(objects[page])
            #expect(words.hasPrefix("<< /Type /Page /Parent 2 0 R "))
            return try #require(numbers(after: "/P ", in: words).first)
        }
        #expect(shown.allSatisfy { objects[$0]?.contains("/Subtype /Image") == true })
        // One that's there again is stored once, and different ones apart.
        let stored = Dictionary(zip(order, shown), uniquingKeysWith: { first, _ in first })
        #expect(shown == order.map { stored[$0] } && Set(stored.values).count == photos.count)
        #expect(PDFDocument(url: out)?.pageCount == order.count)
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
}
