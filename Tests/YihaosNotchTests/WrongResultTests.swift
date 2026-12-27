import AVFoundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Conversions that would come out wrong or cut short while saying they're done.
final class WrongResultTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WrongResultTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("out"), withIntermediateDirectories: true)
        return url
    }()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func convert(_ file: URL, to target: ConvertTarget) async throws -> (url: URL, note: ConvertNote?) {
        try await Converters.convert(file, to: target, options: .init(useWord: false),
                                     into: folder.appendingPathComponent("out")) { _ in }
    }

    private func save(_ data: Data, as name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: Forms

    /// A page with a box to tick and a "pick one", filled in. `page` adds to the page: a turn, a crop.
    private func form(_ name: String, ticked: Bool, choice: String, page: String = "") throws -> URL {
        let state = ticked ? "Yes" : "Off"
        func stream(_ extra: String, _ data: String) -> String { "<< \(extra) /Length \(data.utf8.count) >>\nstream\n\(data)\nendstream" }
        let shape = "/Type /XObject /Subtype /Form /BBox [0 0 40 40]"
        func radio(_ x: Int, _ value: String) -> String {
            "<< /Type /Annot /Subtype /Widget /Parent 7 0 R /AS /\(value == choice ? value : "Off") /F 4 /P 3 0 R /Rect [\(x) 100 \(x + 40) 140] /AP << /N << /\(value) 5 0 R /Off 6 0 R >> >> >>"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [8 0 R 7 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] \(page) /Resources << >> /Contents 4 0 R /Annots [8 0 R 9 0 R 10 0 R] >>",
            stream("", "0 0 1 rg 20 300 100 30 re f"),
            stream(shape, "0 0 40 40 re f"),
            stream(shape, "1 1 38 38 re S"),
            "<< /FT /Btn /Ff 49152 /T (payer) /V /\(choice) /Kids [9 0 R 10 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /\(state) /AS /\(state) /F 4 /P 3 0 R /Rect [60 200 100 240] /AP << /N << /Yes 5 0 R /Off 6 0 R >> >> >>",
            radio(60, "Private"), radio(160, "Public"),
        ]
        var pdf = "%PDF-1.7\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        pdf += "trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return try save(Data(pdf.utf8), as: name)
    }

    /// The page as it shows, small enough to compare.
    private func picture(_ pdf: URL, page: Int) throws -> (size: CGSize, dark: [Bool]) {
        let page = try #require(PDFDocument(url: pdf)?.page(at: page))
        guard case .image(let image) = Converters.render(page, scale: 1) else { throw ConvertError.failed("page") }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (CGSize(width: image.width, height: image.height), pixels.map { $0 < 128 })
    }

    /// Two people's copies of one form keep their own answers, whichever comes first, also when
    /// the page is turned or cropped.
    @Test(arguments: ["", "/Rotate 90", "/CropBox [10 20 290 380]", "/Rotate 270 /CropBox [10 20 290 380]"])
    func mergedFormsKeepTheirAnswers(page: String) async throws {
        let one = try form("one.pdf", ticked: true, choice: "Private", page: page)
        let two = try form("two.pdf", ticked: false, choice: "Public", page: page)
        for files in [[one, two], [two, one]] {
            let out = folder.appendingPathComponent("\(UUID().uuidString).pdf")
            let note = try await Converters.combinedPDF(files, out: out, stripLocation: true)
            #expect(note?.text == "Its forms can't be filled in any more, so that every answer stays as it was.")
            #expect(note?.needsLook == false)
            for (index, file) in files.enumerated() {
                let was = try picture(file, page: 0), made = try picture(out, page: index)
                #expect(was.size == made.size, "\(was.size) \(made.size)")
                let changed = zip(was.dark, made.dark).count { $0 != $1 }
                #expect(was.dark.contains(true) && changed < 60, "\(changed) pixels changed in \(file.lastPathComponent)")
            }
        }
    }

    // MARK: Cut short

    private func photo(_ type: UTType) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for step in 0..<300 {
            context.setFillColor(red: CGFloat(step * 7 % 256) / 255, green: CGFloat(step) / 300, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: step, width: 400 - step, height: 1))
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        // With a small picture in front, as a camera's has.
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImageDestinationEmbedThumbnail: true] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test(arguments: [(UTType.jpeg, CutShort.Verdict.cut), (.png, .cut), (.heic, .unusable)])
    func aPictureThatsCutShortIsKnown(_ type: UTType, _ verdict: CutShort.Verdict) throws {
        let whole = try photo(type)
        #expect(CutShort.check(whole) == .whole)
        for share in [0.5, 0.8, 0.99] {
            #expect(CutShort.check(whole.prefix(Int(Double(whole.count) * share))) == verdict, "\(share)")
        }
        // Something after its end is no harm.
        if type != .heic { #expect(CutShort.check(whole + Data(repeating: 0, count: 100)) == .whole) }
    }

    @Test func otherFilesAreNotCalledCutShort() {
        for data in [Data(), Data([0xFF, 0xD8]), Data("GIF89a".utf8), Data(repeating: 0, count: 100)] {
            #expect(CutShort.check(data) == .whole)
        }
    }

    @Test func aCutShortPictureSaysSo() async throws {
        let jpeg = try photo(.jpeg), heic = try photo(.heic)
        let half = try save(jpeg.prefix(jpeg.count * 3 / 4), as: "half.jpg")
        let said = try await convert(half, to: .png).note
        #expect(said?.kind == .incomplete)
        #expect(said?.needsLook == true)
        #expect(try await convert(half, to: .pdf).note?.kind == .incomplete)
        #expect(try await convert(try save(jpeg, as: "whole.jpg"), to: .png).note == nil)
        // One of several is named.
        let both = [half, try save(jpeg, as: "other.jpg")]
        let note = try await Converters.combinedPDF(both, out: folder.appendingPathComponent("both.pdf"), stripLocation: true)
        #expect(note?.text.hasPrefix("half.jpg isn't all there") == true)
        // It would be black, or not a picture at all.
        let gone = try save(heic.prefix(heic.count / 2), as: "gone.heic")
        for target in [ConvertTarget.jpeg, .pdf] {
            await #expect(throws: ConvertError.unreadable("gone.heic")) { try await convert(gone, to: target) }
        }
    }

    @Test func aHalfDownloadedMKVSaysSo() throws {
        let track = MKV.audioTrack(1, codec: "A_PCM/INT/LIT", rate: 48_000)
        let blocks = (0..<20).map { MKV.block(track: 1, time: Int16($0 * 20), frames: [MKV.frame(3840)]) }
        let film = MKV.file(tracks: [track], clusters: [blocks, blocks])
        func read(_ data: Data) throws -> Matroska { try Matroska(url: save(data, as: "film.mkv")) }
        #expect(try !read(film).isIncomplete)
        let half = try read(film.prefix(film.count * 2 / 3))
        #expect(half.isIncomplete)
        #expect(half.frames.count > 20)
        let note = MatroskaConverter.note(for: half, to: .m4a, sound: 1, lost: nil)
        #expect(note?.kind == .incomplete)
        #expect(note?.needsLook == true)
        // A hole in the middle.
        var damaged = film
        damaged.replaceSubrange((film.count / 3)..<(film.count / 3 + 8000), with: Data(repeating: 0, count: 8000))
        #expect(try read(damaged).isIncomplete)
        // Recorded live: the sizes of the segment and its clusters were never written.
        var live = film
        for id in [Data([0x18, 0x53, 0x80, 0x67]), Data([0x1F, 0x43, 0xB6, 0x75])] {
            var from = live.startIndex
            while let found = live.range(of: id, in: from..<live.endIndex) {
                live.replaceSubrange(found.upperBound..<(found.upperBound + 8), with: Data([0x01] + [UInt8](repeating: 0xFF, count: 7)))
                from = found.upperBound
            }
        }
        let recording = try read(live)
        #expect(!recording.isIncomplete)
        #expect(recording.frames.count == 40)
    }

    /// Sound that's stored without its length: macOS guesses it from how the file begins, which
    /// here is much denser than the rest.
    @Test func soundIsConvertedToItsEnd() async throws {
        let url = folder.appendingPathComponent("talk.aac")
        let seconds = 24.0, rate = 44_100.0
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                                   AVNumberOfChannelsKey: 1, AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Variable,
                                                                   AVEncoderAudioQualityForVBRKey: AVAudioQuality.max.rawValue])
            let count = AVAudioFrameCount(rate)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
            buffer.frameLength = count
            let samples = try #require(buffer.floatChannelData?[0])
            for second in 0..<Int(seconds) {
                for index in 0..<Int(count) { samples[index] = second < 8 ? Float.random(in: -0.8...0.8) : 0 }
                try file.write(from: buffer)
            }
        }
        let made = try await convert(url, to: .m4a).url
        let length = try await AVURLAsset(url: made).load(.duration).seconds
        #expect(abs(length - seconds) < 0.5, "\(length) s of \(seconds)")
    }

    // MARK: Documents

    @Test func aListGoesOnFromItsNumber() {
        let html = MarkdownHTML.body("1. one\n2. two\n\nSome text\n\n3. three\n4. four", base: nil)
        #expect(html.contains("<ol>\n<li><p>one</p>"))
        #expect(html.contains("<ol start=\"3\">\n<li><p>three</p>"))
    }

    @Test func aLineBreakInHTMLIsOne() {
        let html = MarkdownHTML.body("one<br>two<BR />three <b>four</b> `<br>`", base: nil)
        #expect(html.contains("one<br>two<br>three"))
        // The rest of it stays as it's written.
        #expect(html.contains("&lt;b&gt;four&lt;/b&gt;"))
        #expect(html.contains("<code>&lt;br&gt;</code>"))
    }

    @Test func aFolderIsntNamedLikeADocument() {
        #expect(Converters.folderName("Slides.key", of: "pages") == "Slides.key pages")
        #expect(Converters.folderName("Budget.numbers", of: "sheets") == "Budget.numbers sheets")
        #expect(Converters.folderName("Install.app", of: "pages") == "Install.app pages")
        for name in ["Report", "v1.2", "Letter 3. draft", "notes.txt", "a.b.c", ""] {
            #expect(Converters.folderName(name, of: "pages") == name)
        }
    }
}
