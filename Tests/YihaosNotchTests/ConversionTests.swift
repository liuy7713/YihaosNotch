import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Real conversions on small files made on the spot.
struct ConversionTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ConvertTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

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
        let out = folder.appendingPathComponent("turned.jpg")
        try await Converters.image(input, to: .jpeg, stripLocation: true, out: out)
        #expect(pixelSize(out) == CGSize(width: 40, height: 60))
        let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data as Data?)
        // Where it was transparent is now white, not black.
        #expect(data.prefix(3).allSatisfy { $0 > 200 } || data.suffix(4).prefix(3).allSatisfy { $0 > 200 })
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
        #expect(try Converters.pages(of: #require(PDFDocument(url: pdf)), named: "three.pdf").count == 3)
        let missing = try #require(PDFMissingAPage(url: pdf))
        #expect(throws: ConvertError.badPage("three.pdf", number: 2)) {
            try Converters.pages(of: missing, named: "three.pdf")
        }
        let uncopyable = PDFDocument()
        uncopyable.insert(UncopyablePage(), at: 0)
        #expect(throws: ConvertError.badPage("x.pdf", number: 1)) {
            try Converters.pages(of: uncopyable, named: "x.pdf")
        }
        #expect(throws: ConvertError.noPages("empty.pdf")) {
            try Converters.pages(of: PDFDocument(), named: "empty.pdf")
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
    }

    @Test func everyPageOfAScannedTIFFIsMerged() async throws {
        let png = try makePNG("page.png")
        let image = try #require(CGImageSourceCreateWithURL(png as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let tiff = folder.appendingPathComponent("scan.tiff")
        let destination = try #require(CGImageDestinationCreateWithURL(tiff as CFURL, UTType.tiff.identifier as CFString, 3, nil))
        for _ in 0..<3 { CGImageDestinationAddImage(destination, image, nil) }
        #expect(CGImageDestinationFinalize(destination))
        let out = folder.appendingPathComponent("scan.pdf")
        try await Converters.combinedPDF([tiff, png], out: out, stripLocation: true)
        #expect(PDFDocument(url: out)?.pageCount == 4)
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

    /// A page whose media box is 600×800 with a 200×300 crop box at (100, 200): blue
    /// outside the crop, red inside, with a green band along the crop's top edge.
    private func croppedPage(rotation: Int) throws -> PDFPage {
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
        let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        return page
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
        guard case .image(let image) = Converters.render(try croppedPage(rotation: 0), scale: 2) else {
            Issue.record("didn't render")
            return
        }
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
        guard case .image(let image) = Converters.render(try croppedPage(rotation: 90), scale: 2) else {
            Issue.record("didn't render")
            return
        }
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
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let pool = try #require(adaptor.pixelBufferPool)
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
            try await Converters.pdfText(pdf, out: folder.appendingPathComponent("picture.txt"))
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
}
