import AVFoundation
import CoreMedia

/// The picture, copied frame by frame. Matroska stores only when each frame is shown;
/// MP4 also wants when it's decoded, which for H.264/HEVC with B-frames is earlier.
/// Those times come from the same set of times, in order, held back by the largest
/// reordering.
struct MatroskaVideoRoute {
    let track: UInt64
    let input: AVAssetWriterInput
    let format: CMVideoFormatDescription
    let decodeTimes: [Int64]
    let presentationTimes: [Int64]
    let keyframes: [Bool]
    let duration: Int64

    init?(track: Matroska.Track, frames: [Matroska.Frame]) {
        guard let config = track.codecPrivate, track.width > 0, track.height > 0, !frames.isEmpty else { return nil }
        let hevc = track.codec == "V_MPEGH/ISO/HEVC"
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [hevc ? "hvcC" : "avcC": config],
        ]
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil,
                                             codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                             width: Int32(track.width), height: Int32(track.height),
                                             extensions: extensions as CFDictionary,
                                             formatDescriptionOut: &format) == noErr, let format
        else { return nil }
        self.track = track.number
        self.format = format
        input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        input.transform = Self.transform(roll: track.roll, width: track.width, height: track.height)

        presentationTimes = frames.map(\.time)
        decodeTimes = Self.decodeTimes(presentation: presentationTimes)
        keyframes = frames.map(\.keyframe)
        duration = Self.frameDuration(presentation: presentationTimes, defaultDuration: track.defaultDuration)
    }

    /// Turned as the file says, if that's by quarters (all that players of an MP4 follow), and
    /// moved back to where it was.
    static func transform(roll: Double, width: Int, height: Int) -> CGAffineTransform {
        guard roll.isFinite, abs(roll) <= 360 else { return .identity }
        let turned: CGAffineTransform
        switch (Int(roll.rounded()) + 360) % 360 {
        case 90: turned = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case 180: turned = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 270: turned = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        default: return .identity
        }
        let place = CGRect(x: 0, y: 0, width: width, height: height).applying(turned)
        return turned.concatenating(CGAffineTransform(translationX: -place.minX, y: -place.minY))
    }

    /// When each frame (in the order stored) is decoded: the shown times sorted, held
    /// back by the largest reordering, so no frame is decoded after it's shown.
    static func decodeTimes(presentation times: [Int64]) -> [Int64] {
        let sorted = times.sorted()
        var shift: Int64 = 0
        for index in times.indices { shift = max(shift, sorted[index] - times[index]) }
        return sorted.map { $0 - shift }
    }

    /// How long each frame shows: the track's own figure, or the average gap between
    /// frames, or a 30 fps frame.
    static func frameDuration(presentation times: [Int64], defaultDuration: UInt64) -> Int64 {
        if defaultDuration > 0 { return Int64(clamping: defaultDuration) }
        guard times.count > 1, let first = times.min(), let last = times.max() else { return 33_333_333 }
        return max((last - first) / Int64(times.count - 1), 1)
    }

    func sample(_ bytes: Data, index: Int) -> CMSampleBuffer? {
        let scale: Int32 = 1_000_000_000
        var timing = CMSampleTimingInfo(duration: CMTime(value: duration, timescale: scale),
                                        presentationTimeStamp: CMTime(value: presentationTimes[index], timescale: scale),
                                        decodeTimeStamp: CMTime(value: decodeTimes[index], timescale: scale))
        guard let block = blockBuffer(bytes) else { return nil }
        var size = bytes.count
        var buffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &buffer) == noErr, let buffer
        else { return nil }
        if !keyframes[index],
           let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return buffer
    }
}
