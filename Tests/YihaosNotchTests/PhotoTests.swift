import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// What a photo keeps when it's converted: its colours, which way up it is, what's
/// transparent. All made on the spot.
final class PhotoTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// Not every Mac GitHub lends out can write HEIC.
    static let writesHEIC: Bool = {
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: p3,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let image = context?.makeImage(),
              let destination = CGImageDestinationCreateWithData(NSMutableData(), UTType.heic.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }()

    /// 128×96, grey, with a square in the top left corner (`first`) and one in the top
    /// right (`second`), as it's stored; `orientation` says how to hold it.
    private func makePhoto(_ name: String, _ type: UTType, space: CGColorSpace = p3, bits: Int = 8,
                           alpha: CGImageAlphaInfo = .noneSkipLast, background: [CGFloat] = [0.5, 0.5, 0.5, 1],
                           first: [CGFloat] = [1, 0, 0, 1], second: [CGFloat] = [0, 1, 0, 1],
                           orientation: Int = 1, properties: [CFString: Any] = [:]) throws -> URL {
        let order = bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
        let context = try #require(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: bits, bytesPerRow: 0,
                                             space: space, bitmapInfo: alpha.rawValue | order))
        for (color, box) in [(background, CGRect(x: 0, y: 0, width: 128, height: 96)),
                             (first, CGRect(x: 0, y: 64, width: 32, height: 32)),
                             (second, CGRect(x: 96, y: 64, width: 32, height: 32))] {
            context.setFillColor(try #require(CGColor(colorSpace: space, components: color)))
            context.fill(box)
        }
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var all = properties
        all[kCGImagePropertyOrientation] = orientation
        all[kCGImageDestinationLossyCompressionQuality] = 1
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), all as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// `photo` converted, in a folder of its own.
    private func convert(_ photo: URL, to target: ConvertTarget, stripLocation: Bool = true) async throws -> URL {
        let out = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return try await Converters.convert(photo, to: target, options: .init(stripLocation: stripLocation), into: out) { _ in }.url
    }

    private func image(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        // The pixels are turned, so nothing is left to turn.
        #expect(properties?[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    /// The red, green, blue and opacity in the middle of a corner's square, in P3.
    private func color(_ image: CGImage, _ corner: Corner) throws -> [Int] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: Self.p3,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let x = corner == .topLeft || corner == .bottomLeft ? 16 : image.width - 16
        let y = corner == .topLeft || corner == .topRight ? 16 : image.height - 16
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { Int(bytes[(y * image.width + x) * 4 + $0]) }
    }

    private func isClose(_ a: [Int], _ b: [Int], within limit: Int = 8) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) <= limit }
    }

    /// Where the stored picture's top corners go for each way of holding it.
    private static let corners: [(left: Corner, right: Corner)] = [
        (.topLeft, .topRight), (.topRight, .topLeft), (.bottomRight, .bottomLeft), (.bottomLeft, .bottomRight),
        (.topLeft, .bottomLeft), (.topRight, .bottomRight), (.bottomRight, .topRight), (.bottomLeft, .topLeft),
    ]

    /// All the ways to hold one as a JPEG, and a phone's usual one as the others.
    private static let turns = (1...8).map { ($0, ConvertTarget.jpeg) }
        + (everyCase ? 1...8 : 6...6).flatMap { [($0, ConvertTarget.png), ($0, .heic)] }

    /// Upright iPhone photos are stored on their side, in P3: a red this strong isn't in sRGB.
    @Test(.enabled(if: writesHEIC), arguments: turns)
    func turnedPhotosKeepTheirColours(orientation: Int, target: ConvertTarget) async throws {
        let photo = try makePhoto("photo.heic", .heic, orientation: orientation)
        let out = try await convert(photo, to: target)
        let made = try image(out)
        #expect(made.width == (orientation > 4 ? 96 : 128))
        #expect(made.colorSpace?.name == CGColorSpace.displayP3)
        // Nothing in it is transparent, so nothing says it may be.
        #expect([.none, .noneSkipFirst, .noneSkipLast].contains(made.alphaInfo))
        let (left, right) = Self.corners[orientation - 1]
        #expect(isClose(try color(made, left), [255, 0, 0, 255]))
        #expect(isClose(try color(made, right), [0, 255, 0, 255]))
    }

    @Test(arguments: [1, 6], [UTType.png, .tiff])
    func whatsTransparentTurnsWhiteAndTheRestKeepsItsColours(orientation: Int, type: UTType) async throws {
        let photo = try makePhoto("clear.\(type.preferredFilenameExtension ?? "")", type, alpha: .premultipliedLast, background: [0, 0, 0, 0],
                                  second: [1, 0, 0, 0.5], orientation: orientation)
        let out = try await convert(photo, to: .jpeg)
        let made = try image(out)
        let (left, right) = Self.corners[orientation - 1]
        #expect(made.colorSpace?.name == CGColorSpace.displayP3)
        #expect(isClose(try color(made, left), [255, 0, 0, 255]))
        #expect(isClose(try color(made, right), [255, 128, 128, 255]))
        #expect(isClose(try color(made, orientation == 1 ? .bottomLeft : .topLeft), [255, 255, 255, 255]))

        // A PNG keeps it transparent.
        let png = try await convert(photo, to: .png)
        let kept = try image(png)
        #expect(kept.colorSpace?.name == CGColorSpace.displayP3)
        #expect(try color(kept, orientation == 1 ? .bottomLeft : .topLeft)[3] == 0)
        #expect(isClose(try color(kept, right), [128, 0, 0, 128]))
    }

    /// Other kinds of picture come out turned just as they do when they needn't be.
    @Test(arguments: ["grey", "CMYK", "16 bits"], [ConvertTarget.jpeg, .png])
    func otherKindsOfPictureTurnToo(kind: String, target: ConvertTarget) async throws {
        func photo(_ orientation: Int) throws -> URL {
            switch kind {
            case "grey":
                try makePhoto("\(orientation).tiff", .tiff, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, alpha: .none,
                              background: [0.5, 1], first: [0, 1], second: [1, 1], orientation: orientation)
            case "CMYK":
                try makePhoto("\(orientation).tiff", .tiff, space: CGColorSpace(name: CGColorSpace.genericCMYK)!, alpha: .none,
                              background: [0, 0, 0, 0.5, 1], first: [0, 1, 1, 0, 1], second: [0.5, 0, 0.5, 0, 1], orientation: orientation)
            default:
                try makePhoto("\(orientation).tiff", .tiff, bits: 16, orientation: orientation)
            }
        }
        func converted(_ orientation: Int) async throws -> CGImage {
            let out = try await convert(try photo(orientation), to: target)
            return try image(out)
        }
        let upright = try await converted(1), turned = try await converted(6)
        #expect(turned.width == 96 && turned.height == 128)
        #expect(turned.bitsPerComponent == upright.bitsPerComponent)
        #expect(turned.alphaInfo == .none || turned.alphaInfo == .noneSkipLast || turned.alphaInfo == .noneSkipFirst)
        for (was, now) in [(Corner.topLeft, Corner.topRight), (.topRight, .bottomRight), (.bottomLeft, .topLeft)] {
            #expect(isClose(try color(turned, now), try color(upright, was), within: 12))
        }
    }

    /// In a PDF the photo stays a JPEG, in its own colours, however it was held.
    @Test(.enabled(if: writesHEIC), arguments: [1, 6])
    func photosInAPDFKeepTheirColours(orientation: Int) async throws {
        let photo = try makePhoto("photo.heic", .heic, orientation: orientation)
        let out = folder.appendingPathComponent("photo.pdf")
        try await Converters.combinedPDF([photo], out: out, stripLocation: true)
        #expect(String(decoding: try Data(contentsOf: out), as: UTF8.self).contains("/DCTDecode"))
        let pdf = try #require(PDFDocument(url: out)), page = try #require(pdf.page(at: 0))
        defer { withExtendedLifetime(pdf) {} }
        let size = page.bounds(for: .mediaBox).size
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                             bytesPerRow: 0, space: Self.p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        page.draw(with: .mediaBox, to: context)
        let drawn = try #require(context.makeImage())
        #expect(isClose(try color(drawn, Self.corners[orientation - 1].left), [255, 0, 0, 255]))
    }

    // MARK: What's written in a photo

    /// Where it was taken, as coordinates and as an address, in every way a photo has for it.
    private var place: [CFString: Any] { [
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W",
        ] as [CFString: Any],
        kCGImagePropertyIPTCDictionary: [
            kCGImagePropertyIPTCCity: "Placecity", kCGImagePropertyIPTCSubLocation: "Placestreet",
            kCGImagePropertyIPTCProvinceState: "Placestate",
            kCGImagePropertyIPTCCountryPrimaryLocationName: "Placecountry",
            kCGImagePropertyIPTCCountryPrimaryLocationCode: "PLC",
            kCGImagePropertyIPTCContentLocationName: ["Placecontent"],
            kCGImagePropertyIPTCContentLocationCode: ["Placecode"],
            kCGImagePropertyIPTCCaptionAbstract: "A caption", kCGImagePropertyIPTCByline: ["An author"],
            kCGImagePropertyIPTCCopyrightNotice: "A copyright", kCGImagePropertyIPTCKeywords: ["A keyword"],
            kCGImagePropertyIPTCDateCreated: "20260102",
        ] as [CFString: Any],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
    ] }

    /// The same address the way newer programs write it, only in XMP.
    private static let placeXMP = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
          xmlns:core="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/" xmlns:ext="http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
          xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
          photoshop:City="Placecity" photoshop:State="Placestate" photoshop:Country="Placecountry"
          photoshop:DateCreated="2026-01-02" core:Location="Placestreet" core:CountryCode="PLC"
          exif:GPSLatitude="51,30.0N" exif:GPSLongitude="0,7.2W">
          <dc:creator><rdf:Seq><rdf:li>An author</rdf:li></rdf:Seq></dc:creator>
          <dc:description><rdf:Alt><rdf:li xml:lang="x-default">A caption</rdf:li></rdf:Alt></dc:description>
          <dc:rights><rdf:Alt><rdf:li xml:lang="x-default">A copyright</rdf:li></rdf:Alt></dc:rights>
          <ext:LocationCreated><rdf:Bag><rdf:li rdf:parseType="Resource"><ext:City>Placemade</ext:City>
            <ext:CountryName>Placemadecountry</ext:CountryName></rdf:li></rdf:Bag></ext:LocationCreated>
          <ext:LocationShown><rdf:Bag><rdf:li rdf:parseType="Resource"><ext:City>Placeshown</ext:City></rdf:li></rdf:Bag></ext:LocationShown>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """

    /// Everything a file says about its photo, as macOS reads it.
    private func written(in url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil).map { "\($0)" } ?? ""
        let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCreateXMPData($0, nil) }
        return properties + String(decoding: (xmp as Data?) ?? Data(), as: UTF8.self)
    }

    private func makePlacedPhoto(xmp: Bool) throws -> URL {
        let photo = try makePhoto("placed.jpg", .jpeg, properties: xmp ? [:] : place)
        guard xmp else { return photo }
        let destination = try #require(CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata = try #require(CGImageMetadataCreateFromXMPData(Data(Self.placeXMP.utf8) as CFData))
        CGImageDestinationAddImageAndMetadata(destination, try image(try makePhoto("plain.png", .png)), metadata, nil)
        #expect(CGImageDestinationFinalize(destination))
        return photo
    }

    @Test(arguments: [false, true], writesHEIC ? [ConvertTarget.jpeg, .png, .heic] : [.jpeg, .png])
    func removingTheLocationRemovesTheAddressToo(xmp: Bool, target: ConvertTarget) async throws {
        let photo = try makePlacedPhoto(xmp: xmp)
        #expect(try written(in: photo).contains("Placestreet"))
        for strip in [true, false] {
            let out = try await convert(photo, to: target, stripLocation: strip)
            let written = try written(in: out)
            for address in ["Placecity", "Placestreet", "Placestate", "Placecountry", "PLC", "GPS"] {
                #expect(written.contains(address) != strip, "\(address)")
            }
            if strip {
                #expect(!written.contains("Place"))
                // Nor in a part of the file macOS doesn't read.
                #expect(!String(decoding: try Data(contentsOf: out), as: UTF8.self).contains("Place"))
                #expect(!written.contains("51.5"))
            }
            for kept in ["A caption", "An author", "A copyright", "2026"] + (xmp ? [] : ["A keyword"]) {
                #expect(written.contains(kept), "\(kept)")
            }
            #expect(try image(out).colorSpace?.name == CGColorSpace.displayP3)
        }
    }

    @Test(arguments: [false, true])
    func aPDFSaysNothingOfWhereItsPhotosWereTaken(strip: Bool) async throws {
        let clear = try makePhoto("clear.png", .png, alpha: .premultipliedLast, second: [0, 0, 0, 0], properties: place)
        let out = folder.appendingPathComponent("photos.pdf")
        try await Converters.combinedPDF([try makePlacedPhoto(xmp: false), try makePlacedPhoto(xmp: true), clear],
                                         out: out, stripLocation: strip)
        let raw = String(decoding: try Data(contentsOf: out), as: UTF8.self)
        #expect(!raw.contains("Place") && !raw.contains("GPS"))
        // Nor in the pictures inside, if they're packed.
        let file = try #require(CGPDFDocument(out as CFURL))
        #expect(file.numberOfPages == 3)
        for number in 1...3 {
            let pictures = try #require(file.page(at: number)?.dictionary.map(Self.pictures))
            #expect(!pictures.isEmpty)
            for picture in pictures { #expect(!String(decoding: picture, as: UTF8.self).contains("Place")) }
        }
    }

    /// The unpacked bytes of each picture on a PDF page.
    private static func pictures(_ page: CGPDFDictionaryRef) -> [Data] {
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return [] }
        var found: [Data] = []
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            if CGPDFObjectGetValue(object, .stream, &stream), let stream, let data = CGPDFStreamCopyData(stream, &format) {
                found.append(data as Data)
            }
            return true
        }, nil)
        return found
    }
}
