import AVFoundation
import CoreMedia

/// What Core Audio needs to know about a Matroska sound track: its format, channel
/// layout and decoder set-up data, rebuilt from the track's header.
enum MatroskaAudioFormat {
    static func aacFormat(_ track: Matroska.Track) -> CMAudioFormatDescription? {
        // The ES descriptor's single length bytes hold a configuration of this size.
        guard let config = track.codecPrivate ?? audioSpecificConfig(track), config.count <= 64 else { return nil }
        var description = AudioStreamBasicDescription(
            mSampleRate: track.sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(track.channels),
            mBitsPerChannel: 0, mReserved: 0)
        let cookie = esds(config)
        var format: CMAudioFormatDescription?
        let status = cookie.withUnsafeBytes { bytes in
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                                           magicCookieSize: bytes.count, magicCookie: bytes.baseAddress,
                                           extensions: nil, formatDescriptionOut: &format)
        }
        return status == noErr ? format : nil
    }

    static func sourceFormat(_ track: Matroska.Track) -> AVAudioFormat? {
        let channels = AVAudioChannelCount(max(track.channels, 1))
        let layout = layout(track)
        if track.codec.hasPrefix("A_PCM/") {
            let float = track.codec == "A_PCM/FLOAT/IEEE"
            let big = track.codec == "A_PCM/INT/BIG"
            let bits = UInt32(track.bitDepth > 0 ? track.bitDepth : 16)
            guard [16, 24, 32].contains(bits) || (float && bits == 64) else { return nil }
            var flags: AudioFormatFlags = kAudioFormatFlagIsPacked
            flags |= float ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger
            if big { flags |= kAudioFormatFlagIsBigEndian }
            var description = AudioStreamBasicDescription(
                mSampleRate: track.sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
                mBytesPerPacket: bits / 8 * channels, mFramesPerPacket: 1, mBytesPerFrame: bits / 8 * channels,
                mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0)
            return layout.flatMap { AVAudioFormat(streamDescription: &description, channelLayout: $0) }
                ?? AVAudioFormat(streamDescription: &description)
        }
        let (id, frames): (AudioFormatID, UInt32) = switch track.codec {
        case let codec where codec.hasPrefix("A_AAC"): (kAudioFormatMPEG4AAC, 1024)
        case "A_AC3": (kAudioFormatAC3, 1536)
        case "A_EAC3": (kAudioFormatEnhancedAC3, 1536)
        case "A_MPEG/L3": (kAudioFormatMPEGLayer3, 1152)
        case "A_MPEG/L2": (kAudioFormatMPEGLayer2, 1152)
        case "A_OPUS": (kAudioFormatOpus, 960)
        case "A_FLAC": (kAudioFormatFLAC, flacBlockSize(track))
        default: (0, 0)
        }
        guard id != 0 else { return nil }
        var description = AudioStreamBasicDescription(
            mSampleRate: track.codec == "A_OPUS" ? 48_000 : track.sampleRate, mFormatID: id, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: frames, mBytesPerFrame: 0, mChannelsPerFrame: channels,
            mBitsPerChannel: 0, mReserved: 0)
        return layout.flatMap { AVAudioFormat(streamDescription: &description, channelLayout: $0) }
            ?? AVAudioFormat(streamDescription: &description)
    }

    /// The largest block in the stream, from STREAMINFO; the decoder won't start
    /// without a packet size.
    static func flacBlockSize(_ track: Matroska.Track) -> UInt32 {
        guard var info = track.codecPrivate.map({ Data($0) }) else { return 4096 }
        if info.starts(with: Array("fLaC".utf8)) { info = Data(info.dropFirst(4)) }
        // A 4-byte block header, then the minimum and maximum block sizes.
        guard info.count >= 8, info[0] & 0x7F == 0 else { return 4096 }
        let largest = UInt32(info[6]) << 8 | UInt32(info[7])
        return largest > 0 ? largest : 4096
    }

    /// Which speaker each channel is for, in the order the codec stores them: Opus and
    /// Vorbis put the centre second and the LFE last; the rest follow WAVE's order.
    /// Without it, more than two channels can't be mixed down to stereo (they come out
    /// silent).
    static func layout(_ track: Matroska.Track) -> AVAudioChannelLayout? {
        let count = track.channels
        guard (3...8).contains(count) else { return nil }
        let (l, r, c) = (kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center)
        let (lfe, ls, rs) = (kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround,
                             kAudioChannelLabel_RightSurround)
        let (cs, rls, rrs) = (kAudioChannelLabel_CenterSurround, kAudioChannelLabel_RearSurroundLeft,
                              kAudioChannelLabel_RearSurroundRight)
        let vorbis = track.codec == "A_OPUS" || track.codec == "A_VORBIS"
        let orders: [[AudioChannelLabel]] = vorbis
            ? [[l, c, r], [l, r, ls, rs], [l, c, r, ls, rs], [l, c, r, ls, rs, lfe], [l, c, r, ls, rs, cs, lfe],
               [l, c, r, ls, rs, rls, rrs, lfe]]
            : [[l, r, c], [l, r, ls, rs], [l, r, c, ls, rs], [l, r, c, lfe, ls, rs], [l, r, c, lfe, cs, ls, rs],
               [l, r, c, lfe, rls, rrs, ls, rs]]
        let labels = orders[count - 3]
        let size = MemoryLayout<AudioChannelLayout>.size
            + (labels.count - 1) * MemoryLayout<AudioChannelDescription>.stride
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        layout.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
        layout.pointee.mNumberChannelDescriptions = UInt32(labels.count)
        withUnsafeMutablePointer(to: &layout.pointee.mChannelDescriptions) { first in
            let descriptions = UnsafeMutableRawPointer(first).assumingMemoryBound(to: AudioChannelDescription.self)
            for (index, label) in labels.enumerated() { descriptions[index].mChannelLabel = label }
        }
        return AVAudioChannelLayout(layout: layout)
    }

    /// Decoder set-up data, in the shape Core Audio expects.
    static func cookie(_ track: Matroska.Track) -> Data? {
        if track.codec.hasPrefix("A_AAC") {
            return (track.codecPrivate ?? audioSpecificConfig(track)).flatMap { $0.count <= 64 ? esds($0) : nil }
        }
        guard let config = track.codecPrivate else { return nil }
        switch track.codec {
        case "A_OPUS":
            return config
        case "A_FLAC":
            // Matroska keeps "fLaC" and the metadata blocks; Core Audio wants the
            // MP4 'dfLa' box's contents: version and flags, then the blocks.
            let blocks = config.starts(with: Array("fLaC".utf8)) ? config.dropFirst(4) : config[...]
            return Data([0, 0, 0, 0]) + blocks
        default:
            return nil
        }
    }

    /// For old files that name the AAC profile in the codec ID instead of storing its
    /// configuration.
    static func audioSpecificConfig(_ track: Matroska.Track) -> Data? {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        guard let index = rates.firstIndex(of: track.sampleRate), (1...6).contains(track.channels) else { return nil }
        // Plain AAC (LC, or Main): HE-AAC's longer configuration isn't rebuilt here;
        // its core still plays.
        let objectType: UInt16 = track.codec.contains("MAIN") ? 1 : 2
        let value = objectType << 11 | UInt16(index) << 7 | UInt16(track.channels) << 3
        return Data([UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// An MPEG-4 ES descriptor wrapping the AAC configuration: Core Audio's form of
    /// the AAC "magic cookie".
    static func esds(_ config: Data) -> Data {
        func descriptor(_ tag: UInt8, _ body: Data) -> Data {
            Data([tag, 0x80, 0x80, 0x80, UInt8(body.count)]) + body
        }
        let decoderConfig = Data([0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) + descriptor(0x05, config)
        let body = Data([0, 0, 0]) + descriptor(0x04, decoderConfig) + descriptor(0x06, Data([0x02]))
        return descriptor(0x03, body)
    }
}
