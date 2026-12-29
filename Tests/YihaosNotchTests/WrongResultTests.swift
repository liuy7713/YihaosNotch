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
        let document = try #require(PDFDocument(url: pdf)), page = try #require(document.page(at: page))
        defer { withExtendedLifetime(document) {} }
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
            #expect(note?.text == "Its pages with boxes to tick can't be filled in any more, so that every answer stays as it was.")
            #expect(note?.needsLook == false)
            for (index, file) in files.enumerated() {
                let was = try picture(file, page: 0), made = try picture(out, page: index)
                #expect(was.size == made.size, "\(was.size) \(made.size)")
                let changed = zip(was.dark, made.dark).count { $0 != $1 }
                #expect(was.dark.contains(true) && changed < 60, "\(changed) pixels changed in \(file.lastPathComponent)")
            }
        }
    }

    /// Only a page with answers that could change is drawn: not one with a button to press, or
    /// text to fill in, nor another page of the same file.
    @Test func otherPagesStayAsTheyAre() async throws {
        let answers = try form("answers.pdf", ticked: true, choice: "Private")
        func other(_ name: String, _ field: String) throws -> URL {
            let text = try String(decoding: Data(contentsOf: answers), as: UTF8.self)
            // Same length, so that the table of where things are still holds.
            let changed = text.replacing("/Annots [8 0 R 9 0 R 10 0 R]", with: "/Annots [8 0 R]             ")
                .replacing("/FT /Btn /T (agree) /V /Yes", with: field)
            #expect(changed.utf8.count == text.utf8.count)
            return try save(Data(changed.utf8), as: name)
        }
        let press = try other("press.pdf", "/FT /Btn /Ff 65536 /T (go) "), typed = try other("typed.pdf", "/FT /Tx /T (name) /V (Ann) ")
        let out = folder.appendingPathComponent("all.pdf")
        #expect(try await Converters.combinedPDF([press, typed], out: out, stripLocation: true) == nil)
        #expect(try await Converters.combinedPDF([press, answers, typed], out: out, stripLocation: true)?.kind == .leftOut)
        let made = try #require(PDFDocument(url: out))
        #expect((0..<3).map { made.page(at: $0)?.annotations.count } == [1, 0, 1])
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

    /// With nothing of the picture itself, there's nothing to keep.
    @Test func aPictureWithNothingInItIsRefused() async throws {
        for (type, ext, start) in [(UTType.jpeg, "jpg", Data([0xFF, 0xDA])), (.png, "png", Data("IDAT".utf8))] {
            let whole = try photo(type)
            let begins = try #require(whole.range(of: start, options: .backwards))
            for more in [0, 14, 30] {
                let file = try save(whole.prefix(begins.upperBound + more), as: "empty\(more).\(ext)")
                for target in [ConvertTarget.heic, .pdf] {
                    await #expect(throws: ConvertError.unreadable(file.lastPathComponent), "\(more)") { try await convert(file, to: target) }
                }
            }
        }
        #expect(try made().isEmpty)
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

    /// Frames of silence, the first saying how many there are if it's to have a `note`.
    private func mp3(frames: Int, note: Bool) -> Data {
        // MPEG-1 layer 3, 128 kbit/s at 44.1 kHz: 417 bytes a frame.
        let frame = Data([0xFF, 0xFB, 0x90, 0x64]) + Data(count: 413)
        guard note else { return (0..<frames).reduce(into: Data()) { data, _ in data += frame } }
        func number(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(value >> $0 & 0xFF) }) }
        var first = frame
        let says = Data("Xing".utf8) + number(3) + number(frames) + number((frames + 1) * frame.count)
        first.replaceSubrange(36..<(36 + says.count), with: says)
        return first + mp3(frames: frames, note: false)
    }

    /// What a file is beside its contents: its mode, flags and date, and where a link leads.
    private func traits(_ url: URL) throws -> [String] {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        let leads = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
        return ["\(info.st_mode)", "\(info.st_flags)", "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)", leads ?? ""]
    }

    private func made() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("out").path).sorted()
    }

    @Test func mp3sPutTogetherAreConvertedToTheEnd() async throws {
        let part = mp3(frames: 200, note: true), tag = Data("TAG".utf8) + Data(count: 125)
        let joined = try save(part + tag + part, as: "mix.mp3")
        for target in [ConvertTarget.m4a, .wav] {
            let made = try await convert(joined, to: target)
            #expect(made.note == nil)
            let length = try await AVURLAsset(url: made.url).load(.duration).seconds
            // Each frame is 1152 samples.
            #expect(abs(length - 400 * 1152 / 44_100) < 0.2, "\(length) s")
        }
        // The copy it was read from is gone.
        #expect(try made() == ["mix.m4a", "mix.wav"])
    }

    private static let tag = Data("TAG".utf8) + Data(count: 125)
    private static func seconds(_ frames: Int) -> Double { Double(frames) * 1152 / 44_100 }

    private func look(_ data: Data, as name: String = "x.mp3") throws -> JoinedMP3? { try JoinedMP3.look(at: save(data, as: name)) }

    @Test func onlyWhatIsSurelyMoreOfTheSameLosesItsNote() throws {
        let part = mp3(frames: 200, note: true), plain = mp3(frames: 200, note: false), tag = Self.tag
        let id3 = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 1, 0]) + Data(count: 128)
        // What follows the note's count isn't sound, or not enough of it to tell.
        let start = Data([0xFF, 0xFB, 0x90, 0x64])
        for after in [Data(), tag, tag + id3, start + Data(count: 5000), Data([0xFF, 0xE0]) + Data(count: 5000), plain.prefix(3 * 417 - 1),
                      plain.prefix(417), Data(repeating: 0xFF, count: 5000), Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 * 7) })] {
            #expect(try look(part + after) == nil && look(id3 + part + after) == nil)
        }
        for other in [Data(), Data("ID3".utf8), part.prefix(40)] { #expect(try look(other)?.seconds ?? 0 == 0) }
        // Not an MP3 by name.
        #expect(try look(part + plain, as: "x.aac") == nil)

        func isJoined(_ data: Data, note: Int = 36, frames: Int = 401) throws -> Bool {
            guard let found = try look(data) else { return false }
            return found.note == note && abs(found.seconds - Self.seconds(frames)) < 0.01
        }
        #expect(try isJoined(part + plain))
        #expect(try isJoined(id3 + part + tag + id3 + part, note: id3.count + 36, frames: 402))
        // The last part cut short, but not at once.
        #expect(try isJoined(part + plain.dropLast(300), frames: 400))
        // Whatever is between them.
        for gap in [Data(count: 100_000), Data("APETAGEX".utf8) + Data(count: 24), Data((0..<3_000).map { UInt8(truncatingIfNeeded: $0 * 7) })] {
            #expect(try isJoined(part + gap + plain))
        }
        // Fraunhofer's note, in a frame of its own.
        var other = mp3(frames: 201, note: false)
        other.replaceSubrange(36..<54, with: Data("VBRI".utf8) + Data(count: 6) + Data([0, 1, 0x47, 0x69, 0, 0, 0, 200]))
        #expect(try look(other) == nil && isJoined(other + plain))

        // The note counts to the middle of a piece of sound, into a tag, or sound of another kind
        // follows: it stays, and the rest is only known of.
        var wrong = part + plain
        wrong[51] = wrong[51] &+ 1
        for odd in [wrong, part.dropLast(417) + tag + plain, part + Self.faster] {
            let found = try #require(try look(odd))
            #expect(found.note == nil && found.seconds > Self.seconds(300))
        }
        // One that counts more than there is stays too: it was cut short, and may go on with another.
        for (cut, frames) in [(part.dropLast(1), 200), (part.prefix(417 * 40), 40), (part.prefix(417 * 40) + plain.prefix(417 * 100), 140)] {
            let found = try #require(try look(cut))
            #expect(found.note == nil && found.shortest == nil && abs(found.seconds - Self.seconds(frames)) < 0.01)
        }
        // Where the sound changes, the shortest stretch of one kind counts.
        for (data, frames) in [(part + Self.mono.prefix(417 * 20), 20), (plain + Self.mono.prefix(417 * 20) + plain, 20), (plain.prefix(417 * 30) + Self.mono, 30)] {
            #expect(try abs(#require(look(data)?.shortest) - Self.seconds(frames)) < 0.01)
        }
        // No note at all, or one that doesn't count the bytes.
        let bare = try #require(try look(plain + plain))
        #expect(bare.note == nil && abs(bare.seconds - Self.seconds(400)) < 0.01)
        var silent = part
        silent[43] = 1
        #expect(try look(silent)?.note == nil && look(silent) != nil)
    }

    /// Other kinds of sound: 48 kHz, mono, and MPEG-2 at 22.05 kHz.
    private static let faster = sound([0xFF, 0xFB, 0x94, 0x64], 384)
    private static let mono = sound([0xFF, 0xFB, 0x90, 0xC4], 417)
    private static let slower = sound([0xFF, 0xF3, 0x80, 0x64], 208)
    private static func sound(_ head: [UInt8], _ length: Int) -> Data {
        (0..<200).reduce(into: Data()) { data, _ in data += Data(head) + Data(count: length - 4) }
    }

    /// macOS stops for good where the sound changes, and after much that isn't sound. Whatever was
    /// left out that way, the note says so, and there's none when all of it was converted.
    @Test(arguments: [true, false], [ConvertTarget.wav, .m4a])
    func whatIsLeftOutIsMentioned(hasNote: Bool, target: ConvertTarget) async throws {
        let part = mp3(frames: 200, note: hasNote), first = Self.seconds(hasNote ? 201 : 200), tag = Self.tag
        // The same noise each time: with about 1 in 500 macOS can't make an M4A at all, which the app
        // then says (`Seeded(state: 500)` is one).
        var random = Seeded(state: 1)
        let zeros = Data(count: 100_000), noise = Data((0..<100_000).map { _ in UInt8.random(in: 0...255, using: &random) })
        let whole = [part, part + tag, part + part, part + tag + part, part + zeros + part]
        var cut = [Self.faster, Self.mono, Self.slower].map { part + $0 }
        cut += [part + tag + zeros + Self.faster, part + part + Self.faster, part + Self.faster + part]
        cut += [part + noise + Self.mono]
        // However short the other one is.
        cut += [30, 10, 4].map { part + Self.mono.prefix(417 * $0) } + [part + Self.mono.prefix(417 * 20) + part]
        // A note that counts more than there is.
        if hasNote { cut += [mp3(frames: 600, note: true).prefix(part.count) + Self.mono] }
        // macOS gets past some noise and not past other.
        for (index, data) in (whole + cut + [part + noise + part]).enumerated() {
            let (made, note) = try await convert(save(data, as: "\(index).mp3"), to: target)
            let length = try await AVURLAsset(url: made).load(.duration).seconds
            let isWhole = index < whole.count || index == whole.count + cut.count && length > first * 2 - 0.2
            #expect(isWhole ? note == nil : note?.kind == .incomplete, "\(index)")
            #expect(length > first - 0.2, "\(index): \(length) s")
        }
    }

    /// Cut short in a download, say: it says it's longer than it is.
    @Test(arguments: [ConvertTarget.wav, .m4a]) func aCutOffFileIsConverted(to target: ConvertTarget) async throws {
        let whole = mp3(frames: 600, note: true)
        for (index, data) in [whole.prefix(417 * 201), whole.prefix(417 * 201 - 100), whole.prefix(417 * 101) + mp3(frames: 100, note: true)].enumerated() {
            let (made, note) = try await convert(save(data, as: "\(index).mp3"), to: target)
            let length = try await AVURLAsset(url: made).load(.duration).seconds
            #expect(note == nil && abs(length - Self.seconds(200)) < 0.2, "\(index): \(length) s")
        }
    }

    @Test func theNoteSaysHowMuchItWas() {
        func said(_ made: Double, of seconds: Double, shortest: Double? = nil) -> String? {
            JoinedMP3(seconds: seconds, shortest: shortest).missing(from: made)?.text
        }
        #expect(said(123, of: 246) == "Only the first 2:03 of 4:06 could be converted. It may be several recordings in one file.")
        #expect(said(123, of: 4_000)?.contains("2:03 of 1:06:40") == true)
        #expect(said(245.5, of: 246) == nil && said(250, of: 246) == nil && said(.nan, of: 246) == nil)
        // A short one of another kind, left out or not.
        #expect(said(2, of: 2.712, shortest: 0.6) == "Only the first 0:02 of 0:03 could be converted. It may be several recordings in one file.")
        #expect(said(2, of: 2.2, shortest: 0.1) == "The very end couldn't be converted. It may be several recordings in one file.")
        #expect(said(2.65, of: 2.712, shortest: 0.6) == nil && said(60, of: 61.5, shortest: 30) != nil)
    }

    @Test func lookingCanBeStopped() async throws {
        let song = try save(mp3(frames: 200, note: false), as: "song.mp3"), stopped = Task { try JoinedMP3.look(at: song) }
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value }
    }

    /// A film's, a song's or a letter's original is never written to: not through a link either.
    @Test(arguments: ["file", "absolute", "relative"], [false, true])
    func theOriginalStaysAsItIs(kind: String, isLocked: Bool) async throws {
        let part = mp3(frames: 200, note: true)
        let song = try save(part + part, as: "song.mp3")
        if isLocked { try FileManager.default.setAttributes([.posixPermissions: 0o444, .immutable: true], ofItemAtPath: song.path) }
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: song.path) }
        let link = folder.appendingPathComponent("link.mp3")
        switch kind {
        case "absolute": try FileManager.default.createSymbolicLink(at: link, withDestinationURL: song)
        case "relative": try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "song.mp3")
        default: break
        }
        let given = kind == "file" ? song : link
        let before = try (Data(contentsOf: song), traits(song), traits(given))
        func same() throws -> Bool { try (Data(contentsOf: song), traits(song), traits(given)) == before }

        let length = try await AVURLAsset(url: convert(given, to: .m4a).url).load(.duration).seconds
        #expect(abs(length - 402 * 1152 / 44_100) < 0.2)
        #expect(try same())

        // A copy of its own, that can be written to.
        let scratch = folder.appendingPathComponent("out")
        let copy = try JoinedMP3.copy(of: given, without: 36, in: scratch)
        var info = stat()
        #expect(lstat(copy.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_flags & UInt32(UF_IMMUTABLE) == 0)
        #expect(try Data(contentsOf: copy) != before.0 && same())
        try FileManager.default.removeItem(at: copy)

        // Stopped, or no such note there: nothing is left.
        let stopped = Task { try JoinedMP3.copy(of: given, without: 36, in: scratch) }
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value }
        #expect(throws: ConvertError.failed(given.lastPathComponent)) { try JoinedMP3.copy(of: given, without: 40, in: scratch) }
        #expect(try made() == ["\(given.deletingPathExtension().lastPathComponent).m4a"] && same())
    }

    @Test func anExportThatFailsLeavesNothingBehind() async throws {
        let part = mp3(frames: 200, note: true)
        let song = try save(part + part, as: "song.mp3"), before = try Data(contentsOf: song)
        // Something is in the way of what's made.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("out/song.wav/x"), withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) { try await convert(song, to: .wav) }
        let left = try made()
        #expect(left.isEmpty, "\(left)")
        #expect(try Data(contentsOf: song) == before)
    }

    /// What Word, Excel or Pages is given of a link is a copy of what it leads to.
    @Test func aLinkedOriginalIsCopiedForWord() throws {
        let page = try save(Data("{\\rtf1 Hello}".utf8), as: "page.rtf"), link = folder.appendingPathComponent("link.rtf")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "page.rtf")
        let copy = folder.appendingPathComponent("out/copy.rtf")
        try WordAutomation.copy(link, to: copy)
        try Data("changed".utf8).write(to: copy)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: copy.path)) == nil)
        #expect(try String(contentsOf: page, encoding: .utf8) == "{\\rtf1 Hello}")
    }

    @Test func aFilmStoredSidewaysIsTurned() throws {
        func film(_ roll: Double) throws -> Matroska.Track {
            let turn = MKV.element(0x7670, [MKV.uint(0x7671, 0), MKV.float(0x7675, roll)])
            let video = MKV.element(0xE0, [MKV.uint(0xB0, 1280), turn, MKV.uint(0xBA, 720)])
            let track = MKV.element(0xAE, [MKV.uint(0xD7, 1), MKV.uint(0x83, 1), MKV.string(0x86, "V_MPEG4/ISO/AVC"), video])
            return try #require(try Matroska(url: save(MKV.file(tracks: [track], clusters: []), as: "film.mkv")).tracks.first)
        }
        let track = try film(90)
        #expect(track.roll == 90 && track.width == 1280 && track.height == 720)
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 720)
        func shown(_ roll: Double) -> CGAffineTransform { MatroskaVideoRoute.transform(roll: roll, width: 1280, height: 720) }
        for roll in [90.0, -90, 270] { #expect(frame.applying(shown(roll)) == CGRect(x: 0, y: 0, width: 720, height: 1280)) }
        #expect(shown(-90) == shown(270) && shown(-90) != shown(90))
        #expect(shown(180) != .identity && frame.applying(shown(180)) == frame)
        for roll in [0, 12, .nan, .infinity, 1e300] { #expect(shown(roll) == .identity) }
    }

    // MARK: Names and sizes

    /// The number and the extension stay, and what's left of the name is whole characters.
    @Test(arguments: ["a", "长", "👩‍👩‍👧", "é", "한"]) func theWholeNameFits(_ character: String) {
        let name = String(repeating: character, count: 260), place = URL(fileURLWithPath: "/x")
        for inBytes in [false, true] {
            var tries = 0
            let made = OutputNaming.available(base: name, ext: "xlsx", in: place, inBytes: inBytes) { _ in tries += 1; return tries < 12 }
                .lastPathComponent
            #expect(made.hasSuffix("\(character) 12.xlsx"))
            let saved = made.decomposedStringWithCanonicalMapping, length = inBytes ? saved.utf8.count : saved.utf16.count
            #expect(length <= 255 && length > 255 - 25)
            #expect(made.dropLast(8).allSatisfy { String($0) == character })
        }
        #expect(OutputNaming.available(base: "Ann", ext: "pdf", in: place, inBytes: true) { _ in false }.lastPathComponent == "Ann.pdf")
    }

    /// A folder of what's made, and a second one of the same name, on this disk.
    @Test func theLongestNamesCanBeSavedTwice() throws {
        for (character, count) in [("a", 251), ("长", 251), ("é", 125), ("한", 83)] {
            let name = String(repeating: character, count: count)
            var places: Set<String> = []
            for _ in 0..<2 {
                let made = folder.appendingPathComponent(name + ".txt")
                try Data("x".utf8).write(to: made)
                places.insert(try ConvertService.moveUnique(made, into: folder.appendingPathComponent("out")).lastPathComponent)
            }
            #expect(places.count == 2 && places.allSatisfy { $0.hasSuffix(".txt") && $0.utf16.count <= 255 })
        }
    }

    @Test func aVeryLongNameIsShortened() async throws {
        let long = String(repeating: "长 name ", count: 34)
        let file = folder.appendingPathComponent(long + ".png")
        try writePNG(file)
        let made = try await convert(file, to: .jpeg).url
        let first = try ConvertService.moveUnique(made, into: folder)
        #expect(first.lastPathComponent.hasPrefix(long.prefix(200)))
        #expect(OutputNaming.fitting(long).utf16.count <= 220)
        #expect(OutputNaming.fitting("Report v1. ") == "Report v1. ")
        // Never cut through a character.
        #expect(OutputNaming.fitting(String(repeating: "👩‍👩‍👧", count: 40)).allSatisfy { $0 == "👩‍👩‍👧" })
    }

    @Test func aPictureTooLongForAJPEGSaysSo() async throws {
        let context = try #require(CGContext(data: nil, width: 2, height: 65_536, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let url = folder.appendingPathComponent("chat.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        await #expect(throws: ConvertError.tooLongForJPEG("chat.png")) { try await convert(url, to: .jpeg) }
    }

    // MARK: CSV

    @Test func aCSVIsGivenAsItReads() throws {
        let words = "Naam;Stad\r\nZoë;Curaçao\r\nJosé;Málaga\r\nFrançois;Besançon\r\nBjörn;Malmö\r\nRenée;Orléans\r\nJürgen;Köln\r\nÇelik;Nîmes\r\nÅsa;Ängelholm\r\n"
        let mark = Data([0xEF, 0xBB, 0xBF]), text = Data(words.utf8)
        func read(_ data: Data) throws -> CSV.File { try CSV.File(save(data, as: "a.csv")) }
        let plain = try read(text)
        #expect(plain.text == text && plain.forExcel == mark + text && plain.forNumbers == nil)
        // As Excel on Windows saves it in Western Europe, and as "Unicode text".
        for encoding in [String.Encoding.windowsCP1252, .utf16, .utf16LittleEndian, .utf16BigEndian] {
            let other = try read(#require(words.data(using: encoding)))
            #expect(other.text == text && other.forExcel == mark + text && other.forNumbers == text, "\(encoding)")
        }
        // Right as it is, or not known.
        let marked = try read(mark + text)
        #expect(marked.text == text && marked.forExcel == nil && marked.forNumbers == nil)
        let unclear = TextEncodingTests.unclear[0].1, unknown = try read(unclear)
        #expect(unknown.text == unclear && unknown.forExcel == nil && unknown.forNumbers == nil)
    }

    @Test(arguments: [("name,phone\nAnn,07700900123\n", true), ("a;\"0012\";b", true), ("card\n4111111111111111", true),
                      ("01234,Ann\nx,y\n", true), ("4111111111111111,Ann\n", true), ("\"01234\",Ann\n", true), ("Ann,\"4111111111111111\"", true),
                      ("Ann,01234", true), ("a\t0012\r\n", true),
                      ("0,0.5,10,2026-01-02,007b,-012.5\n", false), ("123456789012345,1", false), ("1,2\n3,4\n", false), ("", false)])
    func numbersThatSpreadsheetsChangeAreFound(_ text: String, _ expected: Bool) throws {
        let plain = Data(text.utf8), wide = try #require(text.data(using: .utf16LittleEndian)), big = try #require(text.data(using: .utf16BigEndian))
        // As it is and with a mark, in UTF-8 and either UTF-16.
        for (index, data) in [plain, Data([0xEF, 0xBB, 0xBF]) + plain, Data([0xFF, 0xFE]) + wide, Data([0xFE, 0xFF]) + big].enumerated() {
            #expect(CSV.hasNumbersThatChange(try CSV.File(save(data, as: "n.csv")).text) == expected, "\(index)")
        }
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
