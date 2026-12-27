import AVFoundation
import CoreMedia
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// MKV to MP4 (or its sound to M4A) without re-encoding the picture: H.264 and HEVC
/// frames are copied as they are, so it's quick and loses nothing. AAC sound is
/// copied too; AC-3, E-AC-3, MP3, Opus, FLAC and PCM are decoded and re-encoded as
/// AAC, which plays everywhere. Other video (VP9, AV1) would need re-encoding, which
/// macOS can't do from MKV, so it's refused with a reason.
enum MatroskaConverter {
    static let videoCodecs = ["V_MPEG4/ISO/AVC", "V_MPEGH/ISO/HEVC"]

    /// Returns a note when the video came out without its sound, or without something else
    /// that was in it. `name` is the original's, when `input` is a copy of it.
    @concurrent
    static func convert(_ input: URL, to target: ConvertTarget, out: URL, name: String? = nil,
                        progress: @escaping Converters.Progress) async throws -> ConvertNote? {
        let name = name ?? input.lastPathComponent
        let mkv: Matroska
        do { mkv = try Matroska(url: input) } catch { throw ConvertError.unreadable(name) }

        // A track that's declared but has no frames would leave the writer waiting
        // for it while the rest of the film piled up in memory.
        let withFrames = Set(mkv.frames.map(\.track))
        func candidates(_ kind: Matroska.Track.Kind) -> [Matroska.Track] {
            let tracks = mkv.tracks.filter { $0.kind == kind && $0.isEnabled && withFrames.contains($0.number) }
            // The file's default track first, as a player would choose.
            return tracks.filter(\.isDefault) + tracks.filter { !$0.isDefault }
        }

        let videoTrack = target == .mp4 ? candidates(.video).first : nil
        if let videoTrack {
            if !videoCodecs.contains(videoTrack.codec) {
                throw ConvertError.unsupportedVideo(name, codec: label(videoTrack.codec))
            }
            // H.264 or HEVC, stored in a way that can't be read back: saying the
            // codec can't be converted would contradict "H.264 and HEVC videos work".
            if videoTrack.encrypted { throw ConvertError.encrypted(name) }
            if videoTrack.compressed { throw ConvertError.packed(name) }
        }

        try? FileManager.default.removeItem(at: out)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: out, fileType: target == .mp4 ? .mp4 : .m4a) } catch {
            throw ConvertError.failed(name)
        }

        // The picture starts at its first keyframe: frames before it (a recording cut
        // mid-way) can't be shown.
        var videoFrames = videoTrack.map { track in mkv.frames.filter { $0.track == track.number } } ?? []
        let skipped = videoFrames.firstIndex(where: \.keyframe) ?? videoFrames.count
        videoFrames.removeFirst(skipped)
        var video: MatroskaVideoRoute?
        if let videoTrack {
            guard let route = MatroskaVideoRoute(track: videoTrack, frames: videoFrames) else { throw ConvertError.failed(name) }
            writer.add(route.input)
            video = route
        }

        // The first sound track that macOS can actually decode: each is tried on its
        // first packets, so nothing comes out silently empty.
        var audio: MatroskaAudioRoute?
        let audioTracks = candidates(.audio)
        for track in audioTracks {
            let packets = mkv.frames.lazy.filter { $0.track == track.number }
            let times = packets.map(\.time)
            // A gap in the sound (a dropped stream) must stay a gap, which copying
            // AAC as it is can't do.
            let gaps = zip(times, times.dropFirst()).contains { $1 - $0 > 250_000_000 }
            if let route = MatroskaAudioRoute(track: track, writer: writer, trial: packets.prefix(24).map(mkv.bytes(of:)),
                                      reencode: gaps) {
                writer.add(route.input)
                audio = route
                break
            }
        }
        if audio == nil, let first = audioTracks.first {
            if target == .m4a {
                if first.encrypted { throw ConvertError.encrypted(name) }
                if first.compressed { throw ConvertError.packed(name) }
                throw ConvertError.unsupportedAudio(name, codec: label(first.codec, first))
            }
        }
        if target == .m4a, audioTracks.isEmpty { throw ConvertError.noSound(name) }
        if video == nil, audio == nil { throw ConvertError.failed(name) }
        let note = note(for: mkv, to: target, sound: audio?.track.number, lost: audio == nil ? audioTracks.first : nil)

        var videoSeen = 0
        let relevant = mkv.frames.filter { frame in
            if frame.track == video?.track {
                videoSeen += 1
                return videoSeen > skipped
            }
            return frame.track == audio?.track.number
        }
        guard let start = relevant.map(\.time).min() else { throw ConvertError.failed(name) }
        guard writer.startWriting() else {
            log.error("MKV writer didn't start: \(String(describing: writer.error), privacy: .private)")
            throw ConvertError.failed(name)
        }
        writer.startSession(atSourceTime: CMTime(value: start, timescale: 1_000_000_000))

        let loop = MatroskaWriterLoop(writer: writer, inputs: [video?.input, audio?.input].compactMap { $0 },
                                      name: name)
        var lastFrame: [UInt64: Int] = [:]
        for (index, frame) in relevant.enumerated() { lastFrame[frame.track] = index }
        // Stop pressed while waiting: the writer is cancelled, not left mid-file.
        func pause() async throws {
            do { try await Task.sleep(for: .milliseconds(2)) } catch {
                writer.cancelWriting()
                throw error
            }
        }

        var videoIndex = 0
        for (index, frame) in relevant.enumerated() {
            if Task.isCancelled {
                writer.cancelWriting()
                throw CancellationError()
            }
            if writer.status == .failed { break }
            let bytes = mkv.bytes(of: frame)
            if let video, frame.track == video.track {
                if let buffer = video.sample(bytes, index: videoIndex) { loop.enqueue([buffer], for: video.input) }
                videoIndex += 1
                loop.drain(video.input)
                if index == lastFrame[video.track] { loop.lastRead(video.input) }
            } else if let audio {
                loop.enqueue(audio.samples(bytes, time: frame.time), for: audio.input)
                if index == lastFrame[audio.track.number] {
                    loop.enqueue(audio.finish(), for: audio.input)
                    loop.lastRead(audio.input)
                }
                loop.drain(audio.input)
            }
            loop.finishDrained()
            if index % 64 == 0 { progress(Double(index) / Double(relevant.count)) }
            // The writer interleaves the tracks, so it refuses one until the other
            // catches up. Only wait when every track has something queued; otherwise
            // the one it's waiting for is further on in the file.
            while writer.status == .writing, loop.everyTrackHasQueued(), loop.queued > 200 {
                try await pause()
                loop.drainAll()
                loop.finishDrained()
                try loop.stalled()
            }
        }
        // Everything is read (or the writer failed): finish each track as it empties.
        loop.allLastRead()
        while !loop.allFinished, writer.status == .writing {
            loop.drainAll()
            loop.finishDrained()
            if loop.allFinished { break }
            try loop.stalled()
            try await pause()
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            log.error("MKV writer failed: \(String(describing: writer.error), privacy: .private)")
            throw ConvertError.failed(name)
        }
        return note
    }

    /// What isn't in the MP4, or the M4A, made from `mkv`: all its sound when that couldn't
    /// be converted (`lost`), and any track but the one used (`sound`), subtitles and chapters.
    static func note(for mkv: Matroska, to target: ConvertTarget, sound: UInt64?, lost: Matroska.Track?) -> ConvertNote? {
        let withFrames = Set(mkv.frames.map(\.track))
        func count(_ kind: Matroska.Track.Kind) -> Int {
            mkv.tracks.filter { $0.kind == kind && $0.number != sound && withFrames.contains($0.number) }.count
        }
        var others: [String] = []
        if sound != nil, count(.audio) > 0 {
            others.append(count(.audio) == 1 ? "the other sound track" : "\(count(.audio)) other sound tracks")
        }
        // Not expected in a file of only its sound.
        if target == .mp4 {
            if count(.subtitles) > 0 { others.append("the subtitles") }
            if mkv.hasChapters { others.append("the chapters") }
        }
        let list = others.count > 1 ? others.dropLast().joined(separator: ", ") + " and " + others[others.count - 1] : others.first
        let damage = mkv.isIncomplete ? "It isn't all there (an unfinished download?) or it's damaged, so part of it is missing." : nil
        if let lost {
            return .init(kind: .noSound, text: noSoundNote(lost) + (list.map { " Also left out: \($0)." } ?? "")
                + (damage.map { " " + $0 } ?? ""))
        }
        let left = list.map { "Left out: \($0)." }
        guard let damage else { return left.map { .init(kind: .leftOut, text: $0) } }
        return .init(kind: .incomplete, text: [damage, left].compactMap(\.self).joined(separator: " "))
    }

    /// Why an MP4 came out without sound, from the sound track that couldn't be used.
    /// An encrypted track counts as compressed too: encryption is said first.
    static func noSoundNote(_ track: Matroska.Track) -> String {
        if track.encrypted { return "No sound: it's encrypted." }
        if track.compressed { return "No sound: it's compressed inside the file in a way this app can't undo." }
        return "No sound: its \(label(track.codec, track)) audio can't be converted."
    }

    static func label(_ codec: String, _ track: Matroska.Track? = nil) -> String {
        let name = switch codec {
        case "V_VP9": "VP9"
        case "V_VP8": "VP8"
        case "V_AV1": "AV1"
        case "V_MPEG2": "MPEG-2"
        case "V_MPEG4/ISO/ASP", "V_MS/VFW/FOURCC": "older MPEG-4"
        case "V_MPEG4/ISO/AVC": "H.264"
        case "V_MPEGH/ISO/HEVC": "HEVC"
        case "A_VORBIS": "Vorbis"
        case "A_DTS": "DTS"
        case "A_TRUEHD": "TrueHD"
        case "A_OPUS": "Opus"
        case "A_AC3": "AC-3"
        case "A_EAC3": "E-AC-3"
        case "A_MPEG/L3": "MP3"
        case "A_MPEG/L2": "MP2"
        case let codec where codec.hasPrefix("A_AAC"): "AAC"
        case let codec where codec.hasPrefix("A_PCM"): "PCM"
        default: codec.split(separator: "/").first.map { String($0.dropFirst(2)) } ?? codec
        }
        // "FLAC 5.1": surround that macOS's decoders don't take, where stereo works.
        guard let track, track.kind == .audio, track.channels > 2 else { return name }
        let surround = switch track.channels {
        case 6: "5.1"
        case 8: "7.1"
        default: "\(track.channels)-channel"
        }
        return "\(name) \(surround)"
    }
}
