import AVFoundation
import CoreMedia

/// The sound: AAC copied as it is; anything else macOS can decode (and AAC with gaps
/// in it) turned into AAC.
final class MatroskaAudioRoute {
    let track: Matroska.Track
    let input: AVAssetWriterInput
    /// Set when the sound is copied.
    private var aacFormat: CMAudioFormatDescription?
    /// Set when it's decoded and re-encoded.
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var startTime: Int64?
    private var framesOut: Int64 = 0

    /// Nil when this track can't be converted: an unknown codec, a damaged header, or
    /// a decoder that produces nothing from `trial`, the track's first packets.
    init?(track: Matroska.Track, writer: AVAssetWriter, trial: [Data], reencode: Bool) {
        self.track = track
        // A damaged header can give any rate; nothing below can work with these.
        guard !track.compressed, track.sampleRate.isFinite, (8_000...192_000).contains(track.sampleRate),
              (1...64).contains(track.channels) else { return nil }
        let isAAC = track.codec.hasPrefix("A_AAC")
        if isAAC, !reencode {
            guard let format = MatroskaAudioFormat.aacFormat(track) else { return nil }
            aacFormat = format
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        } else {
            guard let source = MatroskaAudioFormat.sourceFormat(track), Self.decodes(trial, source: source, track: track)
            else { return nil }
            let channels = AVAudioChannelCount(min(track.channels, 2))
            // AAC can't take high bit rates at low sample rates: those are raised.
            let rate = source.sampleRate < 32_000 ? 44_100 : min(source.sampleRate, 48_000)
            guard let output = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels),
                  let converter = Self.converter(from: source, to: output, track: track)
            else { return nil }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 96_000 : 192_000,
            ]
            // Settings the writer refuses would raise an exception rather than an error.
            guard writer.canApply(outputSettings: settings, forMediaType: .audio) else { return nil }
            self.converter = converter
            inputFormat = source
            outputFormat = output
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        }
        input.expectsMediaDataInRealTime = false
    }

    func samples(_ bytes: Data, time: Int64) -> [CMSampleBuffer] {
        if startTime == nil { startTime = time }
        if let aacFormat {
            guard let block = blockBuffer(bytes) else { return [] }
            var packet = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                      mDataByteSize: UInt32(bytes.count))
            var buffer: CMSampleBuffer?
            let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: aacFormat, sampleCount: 1,
                presentationTimeStamp: CMTime(value: time, timescale: 1_000_000_000),
                packetDescriptions: &packet, sampleBufferOut: &buffer)
            return status == noErr ? buffer.map { [$0] } ?? [] : []
        }
        // Sound missing from the file (a dropped stream) becomes silence, so what
        // follows stays in step with the picture.
        var result: [CMSampleBuffer] = []
        if let outputFormat, let startTime {
            let rate = outputFormat.sampleRate
            let expected = startTime + Int64(Double(framesOut) / rate * 1_000_000_000)
            let gap = time - expected
            if gap > 200_000_000 {
                var missing = min(Int64(Double(gap) / 1_000_000_000 * rate), Int64(rate * 600))
                while missing > 0, let silence = AVAudioPCMBuffer(pcmFormat: outputFormat,
                                                                  frameCapacity: AVAudioFrameCount(min(missing, Int64(rate)))) {
                    silence.frameLength = silence.frameCapacity
                    missing -= Int64(silence.frameLength)
                    if let buffer = sampleBuffer(silence) { result.append(buffer) }
                }
            }
        }
        return result + decode(bytes)
    }

    /// Whatever the decoder still holds.
    func finish() -> [CMSampleBuffer] {
        converter == nil ? [] : decode(nil)
    }

    private func decode(_ bytes: Data?) -> [CMSampleBuffer] {
        guard let converter, let inputFormat, let outputFormat else { return [] }
        return Self.run(converter, bytes.flatMap { Self.packet($0, format: inputFormat) }, ended: bytes == nil,
                        into: outputFormat).compactMap(sampleBuffer)
    }

    /// Feeds one packet (or the end of the stream) through the converter.
    private static func run(_ converter: AVAudioConverter, _ packet: AVAudioBuffer?, ended: Bool,
                            into format: AVAudioFormat) -> [AVAudioPCMBuffer] {
        if packet == nil, !ended { return [] }
        let supply = Supply(packet)
        var result: [AVAudioPCMBuffer] = []
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, status in
                if let next = supply.take() {
                    status.pointee = .haveData
                    return next
                }
                status.pointee = supply.ended ? .endOfStream : .noDataNow
                return nil
            }
            if out.frameLength > 0 { result.append(out) }
            if status != .haveData || out.frameLength == 0 { break }
        }
        if ended { converter.reset() }
        return result
    }

    /// Whether macOS's decoder makes sound from this track's first packets: some
    /// layouts (5.1 FLAC or Opus) are refused, or decode to nothing.
    private static func decodes(_ trial: [Data], source: AVAudioFormat, track: Matroska.Track) -> Bool {
        guard !trial.isEmpty,
              let output = AVAudioFormat(standardFormatWithSampleRate: source.sampleRate,
                                         channels: AVAudioChannelCount(min(track.channels, 2))),
              let converter = converter(from: source, to: output, track: track)
        else { return false }
        let frames = trial.reduce(0) { total, bytes in
            total + run(converter, packet(bytes, format: source), ended: false, into: output)
                .reduce(0) { $0 + Int($1.frameLength) }
        }
        return frames > 0
    }

    private static func converter(from source: AVAudioFormat, to output: AVAudioFormat,
                                  track: Matroska.Track) -> AVAudioConverter? {
        guard let converter = AVAudioConverter(from: source, to: output) else { return nil }
        converter.downmix = track.channels > 2
        if let cookie = MatroskaAudioFormat.cookie(track) { converter.magicCookie = cookie }
        return converter
    }

    private func sampleBuffer(_ pcm: AVAudioPCMBuffer) -> CMSampleBuffer? {
        let rate = Int32(pcm.format.sampleRate)
        let start = CMTime(value: startTime ?? 0, timescale: 1_000_000_000)
        let time = CMTimeAdd(start, CMTime(value: framesOut, timescale: rate))
        framesOut += Int64(pcm.frameLength)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate), presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                                   refcon: nil, formatDescription: pcm.format.formatDescription,
                                   sampleCount: CMItemCount(pcm.frameLength), sampleTimingEntryCount: 1,
                                   sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &buffer) == noErr, let buffer,
              CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil,
                                                             blockBufferMemoryAllocator: nil, flags: 0,
                                                             bufferList: pcm.audioBufferList) == noErr
        else { return nil }
        return buffer
    }

    private static func packet(_ bytes: Data, format: AVAudioFormat) -> AVAudioBuffer? {
        guard !bytes.isEmpty else { return nil }
        if format.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM {
            let frameBytes = Int(format.streamDescription.pointee.mBytesPerFrame)
            let frames = AVAudioFrameCount(bytes.count / max(frameBytes, 1))
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
            buffer.frameLength = frames
            let target = buffer.mutableAudioBufferList.pointee.mBuffers
            bytes.withUnsafeBytes { source in
                target.mData?.copyMemory(from: source.baseAddress!, byteCount: Int(frames) * frameBytes)
            }
            return buffer
        }
        let buffer = AVAudioCompressedBuffer(format: format, packetCapacity: 1, maximumPacketSize: bytes.count)
        bytes.withUnsafeBytes { source in
            buffer.data.copyMemory(from: source.baseAddress!, byteCount: bytes.count)
        }
        buffer.byteLength = UInt32(bytes.count)
        buffer.packetCount = 1
        buffer.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(bytes.count))
        return buffer
    }
}

/// Hands the decoder one packet, then nothing (or the end of the stream).
private final class Supply: @unchecked Sendable {
    private var packet: AVAudioBuffer?
    let ended: Bool

    init(_ packet: AVAudioBuffer?) {
        self.packet = packet
        ended = packet == nil
    }

    func take() -> AVAudioBuffer? {
        defer { packet = nil }
        return packet
    }
}
