import AVFoundation
import CryptoKit
import Testing
@testable import YihaosNotch

/// Where a film was made goes on every way a video or its sound is made, wherever the file says
/// it, and nothing else does. Read back from what was made.
final class VideoLocationTests {
    private let folder: URL
    private let out: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("VideoLocationTests-\(UUID().uuidString)")
        out = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    // MARK: A film

    private static let iso = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
    private static let date = "2024-05-06T07:08:09+0100"

    private static func item(_ identifier: AVMetadataIdentifier, _ value: String,
                             _ type: String = kCMMetadataBaseDataType_UTF8 as String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        (item.identifier, item.dataType, item.value) = (identifier, type, value as NSString)
        return item
    }

    /// A second of a wide-colour picture on its side, with sound. `places` are said for the
    /// whole film (twice, as newer and older cameras do), for its tracks, and in a track of
    /// their own; that also has one that's about something else.
    private func film(_ name: String, codec: AVVideoCodecType = .h264, places: Bool = true) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = [Self.item(.quickTimeMetadataCreationDate, Self.date), Self.item(.quickTimeMetadataTitle, "Harbour")]
            + (places ? [Self.item(.quickTimeMetadataLocationISO6709, "+51.5000-000.1000/", Self.iso),
                         Self.item(.quickTimeUserDataLocationISO6709, "+51.6000-000.1000/")] : [])
        let aboutTracks = [Self.item(.quickTimeUserDataTrackName, "Camera A")]
            + (places ? [Self.item(.quickTimeUserDataLocationISO6709, "+51.7000-000.1000/")] : [])

        var settings: [String: Any] = [
            AVVideoCodecKey: codec, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if codec == .h264 { settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 12_000_000] }
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        picture.transform = CGAffineTransform(rotationAngle: .pi / 2)
        picture.metadata = aboutTracks
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360,
        ])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        sound.metadata = aboutTracks
        writer.add(picture)
        writer.add(sound)
        let kinds: [(AVMetadataIdentifier, String, String)] = [(.quickTimeMetadataContentIdentifier, kCMMetadataBaseDataType_UTF8 as String, "about-the-picture")]
            + (places ? [(.quickTimeMetadataLocationISO6709, Self.iso, "+51.8000-000.1000/")] : [])
        let logs = kinds.map { identifier, type, value in
            var format: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: nil, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [[
                    kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: identifier.rawValue,
                    kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: type,
                ]] as CFArray, formatDescriptionOut: &format)
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
            writer.add(input)
            return (AVAssetWriterInputMetadataAdaptor(assetWriterInput: input), Self.item(identifier, value, type))
        }

        #expect(writer.startWriting())
        // Asked for once, before the first frame: macOS replaces its store of frames as it
        // starts, and gives it out without holding on to it, so asking again for each frame
        // now and then got one that was just being freed, and the tests crashed.
        let pool = try #require(frames.pixelBufferPool)
        writer.startSession(atSourceTime: .zero)
        for (log, said) in logs {
            let whole = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
            #expect(log.append(AVTimedMetadataGroup(items: [said], timeRange: whole)))
            log.assetWriterInput.markAsFinished()
        }
        let tone = try #require(AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2,
                                                                          interleaved: true)!, frameCapacity: 48_000))
        tone.frameLength = 48_000
        for index in 0..<96_000 { tone.int16ChannelData![0][index] = Int16(8000 * sin(Double(index / 2) * 0.06)) }
        var samples: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                             formatDescription: tone.format.formatDescription, sampleCount: 48_000, sampleTimingEntryCount: 1,
                             sampleTimingArray: [CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                                                    presentationTimeStamp: .zero, decodeTimeStamp: .invalid)],
                             sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &samples)
        let made = try #require(samples)
        CMSampleBufferSetDataBufferFromAudioBufferList(made, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                       flags: 0, bufferList: tone.audioBufferList)
        while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        #expect(sound.append(made))
        sound.markAsFinished()
        for frame in 0..<30 {
            while !picture.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            // Noise, so that Smaller video has something to do.
            arc4random_buf(CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(frames.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
        }
        picture.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        return url
    }

    // MARK: What a file says

    private struct Facts: Equatable {
        /// "film", "vide", "soun" and "meta", for each time a place is said there.
        var places: [String] = []
        /// The rest of what's said, with where.
        var others: [String] = []
        /// The kinds of thing noted in tracks of their own.
        var logs: [String] = []
        var codecs: [String] = []
        var colour: String?
        /// Taller than wide as it's shown, however it's stored.
        var turned = false
        var duration = 0.0
        /// The picture and the sound as they're stored.
        var media: [String] = []
    }

    private func facts(_ url: URL) async throws -> Facts {
        let asset = AVURLAsset(url: url)
        var facts = Facts()
        func note(_ items: [AVMetadataItem], in place: String) async throws {
            for item in items {
                let name = try #require(item.identifier).rawValue
                // By its value: whatever it's called.
                if let value = try await item.load(.stringValue), value.contains("+51.") { facts.places.append(place) }
                else if !name.contains("iTunSMPB") { facts.others.append("\(place) \(name)") }
            }
        }
        try await note(asset.load(.metadata), in: "film")
        for track in try await asset.load(.tracks) {
            let format = try #require(try await track.load(.formatDescriptions).first)
            let kind = track.mediaType.rawValue
            try await note(track.load(.metadata), in: kind)
            if track.mediaType == .metadata {
                facts.logs += CMMetadataFormatDescriptionGetIdentifiers(format) as? [String] ?? [format.mediaSubType.description]
                continue
            }
            facts.codecs.append(format.mediaSubType.description)
            if track.mediaType == .video {
                facts.colour = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
                let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                let shown = CGRect(origin: .zero, size: size).applying(transform)
                facts.turned = shown.height > shown.width
            }
            facts.media.append("\(kind) \(try await stored(track, of: asset))")
        }
        facts.duration = try await asset.load(.duration).seconds
        facts.others.sort()
        facts.logs.sort()
        facts.codecs.sort()
        facts.media.sort()
        return facts
    }

    /// Waits for each sample, so not on one of the few threads that tests share: three at once
    /// held all that GitHub's Mac has, and waited for good.
    private func stored(_ track: AVAssetTrack, of asset: AVAsset) async throws -> String {
        nonisolated(unsafe) let (track, asset) = (track, asset)
        return try await withCheckedThrowingContinuation { reading in
            DispatchQueue.global().async {
                reading.resume(with: Result {
                    let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                    reader.add(output)
                    #expect(reader.startReading())
                    var digest = SHA256()
                    while let sample = output.copyNextSampleBuffer() {
                        if let bytes = try sample.dataBuffer?.dataBytes() { digest.update(data: bytes) }
                    }
                    return digest.finalize().description
                })
            }
        }
    }

    private func convert(_ file: URL, to target: ConvertTarget, strip: Bool) async throws -> Facts {
        let into = out.appendingPathComponent("\(target)-\(strip)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let made = try await Converters.convert(file, to: target, options: .init(stripLocation: strip), into: into) { _ in }.url
        let raw = try Data(contentsOf: made)
        // Nor anywhere this didn't think of. (In MP4 most are numbers rather than words.)
        if strip { for place in 5...8 { #expect(raw.range(of: Data("+51.\(place)".utf8)) == nil) } }
        return try await facts(made)
    }

    // MARK: Each way

    /// Copied as it is, and still so without its places.
    @Test func anMP4ThatsCopiedLosesOnlyItsPlaces() async throws {
        let film = try await film("film.mov")
        let before = try await facts(film)
        #expect(before.places == ["film", "film", "vide", "soun"] && before.logs.count == 2 && before.turned)
        let with = try await convert(film, to: .mp4, strip: false), without = try await convert(film, to: .mp4, strip: true)
        #expect(with.places == before.places && with.logs == before.logs)
        #expect(without.places.isEmpty && without.logs == [AVMetadataIdentifier.quickTimeMetadataContentIdentifier.rawValue])
        for made in [with, without] {
            #expect(made.media == before.media && made.codecs == before.codecs)
            #expect(made.colour == before.colour && made.colour != nil && made.turned)
            #expect(abs(made.duration - before.duration) < 0.001)
            #expect(made.others.contains { $0.contains("date") || $0.contains("day") } && made.others.contains { $0.contains("titl") })
        }
        #expect(with.others == without.others)
    }

    /// One MP4 to another: there it's kept under another name.
    @Test func anMP4ThatSaysWhereLosesIt() async throws {
        let film = try await film("film.mov")
        let mp4 = folder.appendingPathComponent("camera.mp4")
        try await Converters.export(film, to: .mp4, out: mp4, stripLocation: false) { _ in }
        let before = try await facts(mp4)
        #expect(!before.places.isEmpty)
        let without = try await convert(mp4, to: .mp4, strip: true)
        #expect(without.places.isEmpty && without.logs.count == 1)
        #expect(without.others == before.others && without.media == before.media)
        let smaller = try await convert(mp4, to: .smallerVideo, strip: true)
        #expect(smaller.places.isEmpty)
        #expect(smaller.others == before.others.filter { $0.hasPrefix("film") })
    }

    @Test func anMP4ThatsMadeAnewLosesOnlyItsPlaces() async throws {
        let film = try await film("film.mov", codec: .proRes422)
        let before = try await facts(film)
        let with = try await convert(film, to: .mp4, strip: false), without = try await convert(film, to: .mp4, strip: true)
        // (The tracks can come in another order.)
        #expect(with.places.sorted() == before.places.sorted())
        #expect(without.places.isEmpty && without.logs == [AVMetadataIdentifier.quickTimeMetadataContentIdentifier.rawValue])
        for made in [with, without] {
            #expect(made.codecs.contains { $0.contains("avc1") } && !before.codecs.contains { $0.contains("avc1") })
            #expect(made.colour == before.colour && made.colour != nil && made.turned)
            #expect(abs(made.duration - before.duration) < 0.05)
        }
        #expect(with.others == without.others)
    }

    @Test func aSmallerVideoLosesOnlyItsPlaces() async throws {
        let film = try await film("film.mov")
        let with = try await convert(film, to: .smallerVideo, strip: false), without = try await convert(film, to: .smallerVideo, strip: true)
        #expect(with.places == ["film"])
        #expect(without.places.isEmpty)
        #expect(with.logs.isEmpty && without.logs.isEmpty)
        #expect(with.others == without.others && !with.others.isEmpty)
        #expect(without.turned && without.codecs.count == 2 && abs(without.duration - 1) < 0.1)
    }

    @Test func aFilmsSoundLosesOnlyItsPlaces() async throws {
        let film = try await film("film.mov")
        let with = try await convert(film, to: .m4a, strip: false), without = try await convert(film, to: .m4a, strip: true)
        #expect(with.places == ["film", "film", "soun"] && without.places.isEmpty)
        #expect(Set(with.others).isSubset(of: without.others) && !with.others.isEmpty)
        #expect(with.media.count == 1 && without.media.count == 1 && abs(with.duration - without.duration) < 0.001)

        // A recording that's sound already.
        let recording = folder.appendingPathComponent("recording.m4a")
        try await Converters.export(film, to: .m4a, out: recording, stripLocation: false) { _ in }
        let again = try await convert(recording, to: .m4a, strip: true)
        #expect(again.places.isEmpty && again.others == with.others)
        // WAV has nothing of the kind.
        #expect(try await convert(recording, to: .wav, strip: false).places.isEmpty)
    }

    /// Nothing an MKV says about itself is copied: with the setting off either.
    @Test func anMKVsPlaceIsNeverCopied() async throws {
        let track = MKV.element(0xAE, [MKV.uint(0xD7, 1), MKV.uint(0x83, 2), MKV.string(0x86, "A_PCM/INT/LIT"),
                                       MKV.element(0xE1, [MKV.float(0xB5, 48_000), MKV.uint(0x9F, 2), MKV.uint(0x6264, 16)])])
        // Tags: one, about the whole file.
        func tag(_ name: String, _ value: String) -> Data { MKV.element(0x67C8, [MKV.string(0x45A3, name), MKV.string(0x4487, value)]) }
        let tags = MKV.element(0x1254C367, [MKV.element(0x7373, [
            MKV.element(0x63C0, Data()), tag("LOCATION", "+51.5000-000.1000/"), tag("RECORDING_LOCATION", "+51.6000"),
        ])])
        let blocks = (0..<20).map { MKV.block(track: 1, time: Int16($0 * 20), frames: [Data(count: 960 * 4)]) }
        let file = folder.appendingPathComponent("film.mkv")
        try MKV.file(tracks: [track], clusters: [blocks], more: [tags]).write(to: file)
        for target in [ConvertTarget.mp4, .m4a] {
            for strip in [true, false] {
                let made = try await convert(file, to: target, strip: strip)
                #expect(made.places.isEmpty && made.logs.isEmpty && made.media.count == 1)
            }
        }
    }

    /// What action cameras and drones note in a format of their own, where they were among it:
    /// macOS doesn't take it along.
    @Test func aMakersOwnLogIsNeverCopied() async throws {
        var film = try Data(contentsOf: try await film("film.mov"))
        while let kind = film.range(of: Data("mebx".utf8)) { film.replaceSubrange(kind, with: Data("gpmd".utf8)) }
        let camera = folder.appendingPathComponent("camera.mov")
        try film.write(to: camera)
        for strip in [true, false] {
            let made = try await convert(camera, to: .mp4, strip: strip)
            #expect(made.logs.isEmpty && made.media.count == 2)
            #expect(made.places.isEmpty == strip)
        }
    }

    /// A film that doesn't say where goes the way it always did.
    @Test func withoutAPlaceTheFileItselfIsUsed() async throws {
        let film = try await film("film.mov", places: false)
        let removed = try await VideoLocation.removed(from: AVURLAsset(url: film))
        #expect(removed.asset is AVURLAsset && removed.metadata == nil)
        #expect(try await convert(film, to: .mp4, strip: true) == convert(film, to: .mp4, strip: false))
    }

    @Test func whatIsntAFilmIsStillSaidToBeUnreadable() async throws {
        let film = folder.appendingPathComponent("film.mov")
        try Data("not a film".utf8).write(to: film)
        for strip in [true, false] {
            await #expect(throws: ConvertError.self) { try await convert(film, to: .mp4, strip: strip) }
        }
    }

    /// Exports stopped just as their progress is first due: following it from there on crashed
    /// inside macOS, and the tests with it.
    @Test func manyStoppedAsProgressIsDueAreOnlyStopped() async throws {
        // Ten minutes of silence, so that none is done by then.
        let size = 600 * 48_000 * 2
        var sound = Data("RIFF".utf8)
        func add(_ value: Int, _ count: Int) { sound += (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        add(36 + size, 4)
        sound += Data("WAVEfmt ".utf8)
        for (value, count) in [(16, 4), (1, 2), (1, 2), (48_000, 4), (96_000, 4), (2, 2), (16, 2)] { add(value, count) }
        sound += Data("data".utf8)
        add(size, 4)
        sound += Data(count: size)
        let long = folder.appendingPathComponent("long.wav"), folder = folder
        try sound.write(to: long)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for turn in 0..<25 {
                        // Its own file, as in the app: once in a while macOS leaves a stopped one's
                        // behind, and won't write over it.
                        let out = folder.appendingPathComponent("\(worker) \(turn).m4a")
                        let export = Task { try await Converters.export(long, to: .m4a, out: out, stripLocation: false) { _ in } }
                        try await Task.sleep(for: .milliseconds(230 + turn * 2))
                        export.cancel()
                        await #expect(throws: CancellationError.self) { try await export.value }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    /// Exports that fail at once, several at a time: following one of those crashed the same way.
    @Test func manyThatFailAtOnceAreOnlyFailures() async throws {
        let film = folder.appendingPathComponent("film.mov"), folder = folder
        try Data("not a film".utf8).write(to: film)
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    let out = folder.appendingPathComponent("\(worker).mp4")
                    for _ in 0..<1000 {
                        await #expect(throws: ConvertError.self) {
                            try await Converters.export(film, to: .mp4, out: out, stripLocation: false) { _ in }
                        }
                    }
                }
            }
        }
    }
}
