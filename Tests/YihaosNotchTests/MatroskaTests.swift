import Foundation
import Testing
@testable import YihaosNotch

/// Builds Matroska files byte by byte: just enough EBML for the reader. Frames are
/// made-up bytes; nothing here is decoded or played.
enum MKV {
    static func element(_ id: UInt32, _ body: Data) -> Data {
        var idBytes = withUnsafeBytes(of: id.bigEndian) { Data($0) }
        while idBytes.first == 0 { idBytes.removeFirst() }
        // Sizes always take eight bytes: 0x01, then seven.
        var size = Data([0x01])
        for shift in stride(from: 48, through: 0, by: -8) { size.append(UInt8((body.count >> shift) & 0xFF)) }
        return idBytes + size + body
    }

    static func element(_ id: UInt32, _ children: [Data]) -> Data {
        element(id, children.reduce(Data(), +))
    }

    static func uint(_ id: UInt32, _ value: UInt64) -> Data {
        element(id, withUnsafeBytes(of: value.bigEndian) { Data($0) })
    }

    static func string(_ id: UInt32, _ value: String) -> Data {
        element(id, Data(value.utf8))
    }

    static func float(_ id: UInt32, _ value: Double) -> Data {
        uint(id, value.bitPattern)
    }

    static func videoTrack(_ number: UInt64, codec: String, _ extra: [Data] = []) -> Data {
        element(0xAE, [uint(0xD7, number), uint(0x83, 1), string(0x86, codec),
                       element(0xE0, [uint(0xB0, 64), uint(0xBA, 48)])] + extra)
    }

    static func audioTrack(_ number: UInt64, codec: String, rate: Double, channels: UInt64 = 2,
                           _ extra: [Data] = []) -> Data {
        element(0xAE, [uint(0xD7, number), uint(0x83, 2), string(0x86, codec),
                       element(0xE1, [float(0xB5, rate), uint(0x9F, channels)])] + extra)
    }

    /// ContentEncodings for a track: compressed with `algorithm` (0 is zlib, 3 header
    /// stripping), or encrypted.
    static func encoding(compression algorithm: UInt64? = nil, encrypted: Bool = false) -> Data {
        var encoding: [Data] = []
        if let algorithm { encoding.append(element(0x5034, [uint(0x4254, algorithm)])) }
        if encrypted { encoding.append(element(0x5035, [uint(0x47E1, 5)])) }
        return element(0x6D80, [element(0x6240, encoding)])
    }

    /// A SimpleBlock of one frame, or of several laced the Xiph way.
    static func block(track: UInt8, time: Int16 = 0, keyframe: Bool = true, frames: [Data]) -> Data {
        var body = Data([0x80 | track])
        body += withUnsafeBytes(of: time.bigEndian) { Data($0) }
        var flags: UInt8 = keyframe ? 0x80 : 0
        if frames.count > 1 { flags |= 0x02 }
        body.append(flags)
        if frames.count > 1 {
            body.append(UInt8(frames.count - 1))
            for frame in frames.dropLast() {
                var size = frame.count
                while size >= 255 {
                    body.append(255)
                    size -= 255
                }
                body.append(UInt8(size))
            }
        }
        return element(0xA3, body + frames.reduce(Data(), +))
    }

    /// A whole file: the EBML header, then a segment with millisecond timestamps.
    static func file(tracks: [Data], clusters: [[Data]], chapters: Bool = false, more: [Data] = []) -> Data {
        let header = element(0x1A45DFA3, [string(0x4282, "matroska")])
        let info = element(0x1549A966, [uint(0x2AD7B1, 1_000_000)])
        let blocks = clusters.map { element(0x1F43B675, [uint(0xE7, 0)] + $0) }
        // One edition holding one chapter that starts at 0.
        let marks = chapters ? [element(0x1043A770, [element(0x45B9, [element(0xB6, [uint(0x73C4, 1), uint(0x91, 0)])])])] : []
        return header + element(0x18538067, [info, element(0x1654AE6B, tracks)] + marks + more + blocks)
    }

    static func frame(_ size: Int) -> Data { Data(repeating: 0xAB, count: size) }
}

/// Reading MKV files, and what's refused before anything is written.
struct MatroskaTests {
    private func write(_ data: Data, name: String = "Film.mkv") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Matroska-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func readsTracksAndFrames() throws {
        let url = try write(MKV.file(
            tracks: [MKV.videoTrack(1, codec: "V_MPEG4/ISO/AVC"), MKV.audioTrack(2, codec: "A_AC3", rate: 48_000)],
            clusters: [[MKV.block(track: 1, frames: [MKV.frame(40)]),
                        MKV.block(track: 1, time: 40, keyframe: false, frames: [MKV.frame(20)]),
                        MKV.block(track: 2, time: 10, frames: [MKV.frame(30)])]]))
        defer { remove(url) }
        let mkv = try Matroska(url: url)
        #expect(mkv.tracks.map(\.number) == [1, 2])
        #expect(mkv.tracks[0].kind == .video && mkv.tracks[0].width == 64 && mkv.tracks[0].height == 48)
        #expect(mkv.tracks[1].kind == .audio && mkv.tracks[1].sampleRate == 48_000 && mkv.tracks[1].channels == 2)
        #expect(mkv.frames.map(\.track) == [1, 1, 2])
        #expect(mkv.frames.map(\.time) == [0, 40_000_000, 10_000_000])
        #expect(mkv.frames.map(\.keyframe) == [true, false, true])
        #expect(mkv.frames.map(\.size) == [40, 20, 30])
        #expect(mkv.bytes(of: mkv.frames[2]) == MKV.frame(30))
    }

    @Test func notMatroskaIsRefused() throws {
        let url = try write(Data("not a film".utf8))
        defer { remove(url) }
        #expect(throws: (any Error).self) { try Matroska(url: url) }
    }

    /// Sound laced into one block without a DefaultDuration: each frame follows the
    /// one before by a frame's worth of samples, rather than all playing at once.
    @Test func lacedSoundFramesFollowEachOther() throws {
        let url = try write(MKV.file(
            tracks: [MKV.audioTrack(1, codec: "A_AAC", rate: 48_000),
                     MKV.audioTrack(2, codec: "A_MPEG/L3", rate: 44_100),
                     MKV.audioTrack(3, codec: "A_OPUS", rate: 48_000)],
            clusters: [[MKV.block(track: 1, frames: [MKV.frame(10), MKV.frame(300), MKV.frame(10)]),
                        MKV.block(track: 2, frames: [MKV.frame(10), MKV.frame(10)]),
                        MKV.block(track: 3, frames: [MKV.frame(10), MKV.frame(10)])]]))
        defer { remove(url) }
        let mkv = try Matroska(url: url)
        func times(_ track: UInt64) -> [Int64] { mkv.frames.filter { $0.track == track }.map(\.time) }
        #expect(mkv.frames.filter { $0.track == 1 }.map(\.size) == [10, 300, 10])
        #expect(times(1) == [0, 21_333_333, 42_666_666])   // 1024 samples at 48 kHz
        #expect(times(2) == [0, 26_122_448])               // 1152 samples at 44.1 kHz
        #expect(times(3) == [0, 0])                        // Opus frames vary: no guess
    }

    @Test func aFrameDurationTheFileGivesWins() {
        var track = Matroska.Track()
        track.kind = .audio
        track.codec = "A_AAC"
        track.sampleRate = 48_000
        track.defaultDuration = 20_000_000
        #expect(track.lacedFrameDuration == 20_000_000)
        track.defaultDuration = 0
        #expect(track.lacedFrameDuration == 21_333_333)
        track.codec = "A_MPEG/L3"
        track.sampleRate = 22_050
        #expect(track.lacedFrameDuration == 26_122_448)   // 576 samples
        track.kind = .video
        #expect(track.lacedFrameDuration == 0)
    }

    // MARK: Refused before anything is written

    private func convert(_ tracks: [Data], to target: ConvertTarget = .mp4) async throws {
        let url = try write(MKV.file(tracks: tracks,
                                     clusters: [[MKV.block(track: 1, frames: [MKV.frame(40)]),
                                                 MKV.block(track: 2, frames: [MKV.frame(40)])]]))
        defer { remove(url) }
        let out = url.deletingLastPathComponent().appendingPathComponent("out.\(target == .mp4 ? "mp4" : "m4a")")
        _ = try await MatroskaConverter.convert(url, to: target, out: out) { _ in }
    }

    /// H.264 compressed inside the file (not header stripping) isn't "H.264 video,
    /// which macOS can't convert. H.264 and HEVC videos work."
    @Test func compressedH264SaysWhatsWrong() async throws {
        await #expect(throws: ConvertError.packed("Film.mkv")) {
            try await convert([MKV.videoTrack(1, codec: "V_MPEG4/ISO/AVC", [MKV.encoding(compression: 0)]),
                               MKV.audioTrack(2, codec: "A_AAC", rate: 48_000)])
        }
        #expect(!ConvertError.packed("Film.mkv").description.contains("H.264"))
    }

    @Test func encryptedVideoSaysSo() async throws {
        await #expect(throws: ConvertError.encrypted("Film.mkv")) {
            try await convert([MKV.videoTrack(1, codec: "V_MPEGH/ISO/HEVC", [MKV.encoding(encrypted: true)]),
                               MKV.audioTrack(2, codec: "A_AAC", rate: 48_000)])
        }
    }

    @Test func compressedSoundSaysWhatsWrong() async throws {
        await #expect(throws: ConvertError.packed("Film.mkv")) {
            try await convert([MKV.videoTrack(1, codec: "V_MPEG4/ISO/AVC"),
                               MKV.audioTrack(2, codec: "A_AAC", rate: 48_000, [MKV.encoding(compression: 0)])],
                              to: .m4a)
        }
    }

    /// An MP4 made without its sound says why, encryption first: an encrypted track
    /// is marked compressed too.
    @Test func noSoundSaysWhy() throws {
        let url = try write(MKV.file(
            tracks: [MKV.audioTrack(1, codec: "A_AAC", rate: 48_000, [MKV.encoding(encrypted: true)]),
                     MKV.audioTrack(2, codec: "A_AAC", rate: 48_000, [MKV.encoding(compression: 0)])],
            clusters: []))
        defer { remove(url) }
        let tracks = try Matroska(url: url).tracks
        #expect(tracks[0].encrypted && tracks[0].compressed)
        #expect(MatroskaConverter.noSoundNote(tracks[0]) == "No sound: it's encrypted.")
        #expect(MatroskaConverter.noSoundNote(tracks[1]).contains("compressed inside the file"))
        var dts = Matroska.Track()
        dts.kind = .audio
        dts.codec = "A_DTS"
        #expect(MatroskaConverter.noSoundNote(dts) == "No sound: its DTS audio can't be converted.")
    }

    @Test func otherVideoIsStillNamed() async throws {
        await #expect(throws: ConvertError.unsupportedVideo("Film.mkv", codec: "VP9")) {
            try await convert([MKV.videoTrack(1, codec: "V_VP9", [MKV.encoding(compression: 0)]),
                               MKV.audioTrack(2, codec: "A_AAC", rate: 48_000)])
        }
    }

    // MARK: Timing and formats

    /// Frames stored in decode order (I P B B) but shown in another: each is decoded
    /// before it's shown, in the order stored.
    @Test func decodeTimesComeBeforeShowing() {
        let shown: [Int64] = [0, 100, 50, 25, 75]
        let decoded = MatroskaVideoRoute.decodeTimes(presentation: shown)
        #expect(decoded == [-50, -25, 0, 25, 50])
        #expect(zip(decoded, shown).allSatisfy { $0 <= $1 })
        #expect(decoded == decoded.sorted())
        #expect(MatroskaVideoRoute.decodeTimes(presentation: [0, 10, 20]) == [0, 10, 20])
    }

    @Test func frameDurations() {
        #expect(MatroskaVideoRoute.frameDuration(presentation: [0, 40, 80], defaultDuration: 41_708_333) == 41_708_333)
        #expect(MatroskaVideoRoute.frameDuration(presentation: [0, 80, 40, 120], defaultDuration: 0) == 40)
        #expect(MatroskaVideoRoute.frameDuration(presentation: [5], defaultDuration: 0) == 33_333_333)
    }

    @Test func labels() {
        #expect(MatroskaConverter.label("V_VP9") == "VP9")
        #expect(MatroskaConverter.label("A_AAC/MPEG4/LC") == "AAC")
        #expect(MatroskaConverter.label("V_THEORA") == "THEORA")
        var flac = Matroska.Track()
        flac.kind = .audio
        flac.channels = 6
        #expect(MatroskaConverter.label("A_FLAC", flac) == "FLAC 5.1")
    }

    @Test func aacConfigurationRebuiltFromTheCodecID() {
        var track = Matroska.Track()
        track.kind = .audio
        track.codec = "A_AAC/MPEG4/LC"
        track.sampleRate = 48_000
        track.channels = 2
        let config = MatroskaAudioFormat.audioSpecificConfig(track)
        #expect(config == Data([0x11, 0x90]))   // AAC LC, 48 kHz, stereo
        track.sampleRate = 47_000
        #expect(MatroskaAudioFormat.audioSpecificConfig(track) == nil)

        let esds = MatroskaAudioFormat.esds(Data([0x11, 0x90]))
        #expect(esds.first == 0x03)
        #expect(esds.range(of: Data([0x05, 0x80, 0x80, 0x80, 0x02, 0x11, 0x90])) != nil)
        #expect(Int(esds[4]) == esds.count - 5)
    }

    @Test func flacBlockSizeComesFromStreamInfo() {
        var track = Matroska.Track()
        track.codec = "A_FLAC"
        #expect(MatroskaAudioFormat.flacBlockSize(track) == 4096)
        // "fLaC", the STREAMINFO header, then the smallest and largest block sizes.
        track.codecPrivate = Data("fLaC".utf8) + Data([0x00, 0x00, 0x00, 0x22, 0x04, 0x80, 0x04, 0x80])
        #expect(MatroskaAudioFormat.flacBlockSize(track) == 1152)
    }
}
