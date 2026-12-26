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

    /// Upright iPhone photos are stored on their side, in P3: a red this strong isn't in sRGB.
    @Test(.enabled(if: writesHEIC), arguments: 1...8, [ConvertTarget.jpeg, .png, .heic])
    func turnedPhotosKeepTheirColours(orientation: Int, target: ConvertTarget) async throws {
        let photo = try makePhoto("photo.heic", .heic, orientation: orientation)
        let out = folder.appendingPathComponent("out.\(target.fileExtension)")
        try await Converters.image(photo, to: target, stripLocation: true, out: out)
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
        let photo = try makePhoto("clear", type, alpha: .premultipliedLast, background: [0, 0, 0, 0],
                                  second: [1, 0, 0, 0.5], orientation: orientation)
        let out = folder.appendingPathComponent("clear.jpg")
        try await Converters.image(photo, to: .jpeg, stripLocation: true, out: out)
        let made = try image(out)
        let (left, right) = Self.corners[orientation - 1]
        #expect(made.colorSpace?.name == CGColorSpace.displayP3)
        #expect(isClose(try color(made, left), [255, 0, 0, 255]))
        #expect(isClose(try color(made, right), [255, 128, 128, 255]))
        #expect(isClose(try color(made, orientation == 1 ? .bottomLeft : .topLeft), [255, 255, 255, 255]))

        // A PNG keeps it transparent.
        let png = folder.appendingPathComponent("clear.png")
        try await Converters.image(photo, to: .png, stripLocation: true, out: png)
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
            let out = folder.appendingPathComponent("\(orientation).\(target.fileExtension)")
            try await Converters.image(try photo(orientation), to: target, stripLocation: true, out: out)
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
        let page = try #require(PDFDocument(url: out)?.page(at: 0))
        let size = page.bounds(for: .mediaBox).size
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                             bytesPerRow: 0, space: Self.p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        page.draw(with: .mediaBox, to: context)
        let drawn = try #require(context.makeImage())
        #expect(isClose(try color(drawn, Self.corners[orientation - 1].left), [255, 0, 0, 255]))
    }
}
