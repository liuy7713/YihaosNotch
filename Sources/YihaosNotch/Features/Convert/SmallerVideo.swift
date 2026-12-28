import AVFoundation
import VideoToolbox
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// A video at a size meant for sending: at most 1080p, in HEVC, at a bit rate that still
/// looks good. macOS's own export presets aim much higher, and leave an ordinary 1080p
/// recording as large as it was.
enum SmallerVideo {
    struct Plan: Equatable {
        let width: Int
        let height: Int
        /// Of the picture, a second.
        let bitRate: Int
    }

    /// What to make of a picture `size` at `fps` that takes `bitRate` now. Nil when it
    /// wouldn't come out clearly smaller without looking worse.
    static func plan(size: CGSize, fps: Double, bitRate: Double) -> Plan? {
        let long = max(size.width, size.height), short = min(size.width, size.height)
        guard long.isFinite, short >= 2, long <= 32_000 else { return nil }
        let scale = min(1, 1920 / long, 1080 / short)
        // Encoders want even sides.
        func side(_ length: CGFloat) -> Int { max(2, Int((length * scale / 2).rounded()) * 2) }
        let width = side(size.width), height = side(size.height)
        // Twice the frames don't need twice the bits: each differs less from the last.
        let rate = min(max(Double(frameRate(fps)), 10), 60)
        let frames = rate <= 30 ? rate : 30 + (rate - 30) / 2
        let target = Int(Double(width * height) * frames * 0.065)
        // Unknown (0) is worth a try; the result is checked anyway.
        if bitRate > 0, Double(target) > bitRate * 0.8 { return nil }
        return Plan(width: width, height: height, bitRate: target)
    }

    /// Whole frames a second; 30 when a file doesn't say, or says something impossible.
    static func frameRate(_ fps: Double) -> Int {
        fps.isFinite && fps > 0 ? Int(min(max(fps, 1), 1000).rounded()) : 30
    }

    /// Returns a note if it has subtitles, which aren't in what's made.
    @concurrent @discardableResult
    static func make(_ input: URL, out: URL, name: String, stripLocation: Bool,
                     progress: @escaping Converters.Progress) async throws -> ConvertNote? {
        let asset = AVURLAsset(url: input)
        do {
            try await write(asset, out: out, name: name, stripLocation: stripLocation, progress: progress)
            return try await hasSubtitles(asset) ? .init(kind: .leftOut, text: "Left out: the subtitles.") : nil
        } catch let error as ConvertError {
            throw error
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            log.error("smaller video failed: \(error.localizedDescription, privacy: .private)")
            throw ConvertError.failed(name)
        }
    }

    private static func hasSubtitles(_ asset: AVURLAsset) async throws -> Bool {
        for type in [AVMediaType.subtitle, .closedCaption] where try await !asset.loadTracks(withMediaType: type).isEmpty { return true }
        // Chapters' names are kept as text as well, in a track that isn't on.
        for track in try await asset.loadTracks(withMediaType: .text) where try await track.load(.isEnabled) {
            return try await asset.load(.availableChapterLocales).isEmpty
        }
        return false
    }

    private static func write(_ asset: AVURLAsset, out: URL, name: String, stripLocation: Bool,
                              progress: @escaping Converters.Progress) async throws {
        var picture: AVAssetTrack?
        for track in try await asset.loadTracks(withMediaType: .video) where picture == nil {
            if try await track.load(.isEnabled) { picture = track }
        }
        guard let picture else { throw ConvertError.noPicture(name) }
        let (size, fps, bitRate, transform, formats) = try await picture.load(
            .naturalSize, .nominalFrameRate, .estimatedDataRate, .preferredTransform, .formatDescriptions)
        let duration = try await asset.load(.duration).seconds
        guard let plan = plan(size: size, fps: Double(fps), bitRate: Double(bitRate)) else {
            throw ConvertError.notSmaller(name)
        }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        // So it starts playing before all of it has arrived.
        writer.shouldOptimizeForNetworkUse = true
        // Only the whole file's: what single tracks say isn't in what's made here.
        writer.metadata = try await asset.load(.metadata).filter { !stripLocation || !VideoLocation.isLocation($0) }

        // HDR stays HDR, which takes 10 bits; the rest is 8.
        let hdr = formats.first.flatMap(hdrTransfer)
        let pixels = hdr == nil ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let frames = AVAssetReaderTrackOutput(track: picture, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixels,
        ])
        frames.alwaysCopiesSampleData = false
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.width, AVVideoHeightKey: plan.height,
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: plan.bitRate,
                AVVideoExpectedSourceFrameRateKey: frameRate(Double(fps)),
                AVVideoProfileLevelKey: (hdr == nil ? kVTProfileLevel_HEVC_Main_AutoLevel
                                         : kVTProfileLevel_HEVC_Main10_AutoLevel) as String,
            ] as [String: Any],
        ]
        if let hdr {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: hdr,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.transform = transform
        guard reader.canAdd(frames), writer.canAdd(video) else { throw ConvertError.failed(name) }
        reader.add(frames)
        writer.add(video)
        var pumps = [Pump(output: frames, input: video, label: "video")]

        // All the sound that would play, mixed as it would be.
        var sounds: [AVAssetTrack] = []
        for track in try await asset.loadTracks(withMediaType: .audio) where try await track.load(.isEnabled) {
            sounds.append(track)
        }
        if !sounds.isEmpty {
            let mix = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            guard reader.canAdd(mix), writer.canAdd(audio) else { throw ConvertError.failed(name) }
            reader.add(mix)
            writer.add(audio)
            pumps.append(Pump(output: mix, input: audio, label: "audio"))
        }

        guard writer.startWriting() else { throw writer.error ?? ConvertError.failed(name) }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? ConvertError.failed(name)
        }
        writer.startSession(atSourceTime: .zero)
        let running = pumps
        await withTaskCancellationHandler {
            await withTaskGroup(of: Bool.self) { group in
                for (index, pump) in running.enumerated() {
                    group.addTask {
                        await pump.run { time in
                            if index == 0, duration > 0 { progress(min(max(time / duration, 0), 1)) }
                        }
                    }
                }
                for await complete in group where !complete { running.forEach { $0.stop() } }
            }
        } onCancel: {
            running.forEach { $0.stop() }
        }
        guard !Task.isCancelled, reader.status == .completed, writer.status == .writing else {
            let error = reader.error ?? writer.error
            reader.cancelReading()
            writer.cancelWriting()
            try Task.checkCancellation()
            throw error ?? ConvertError.failed(name)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ConvertError.failed(name) }

        let before = (try? asset.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let after = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        if Double(after) > Double(before) * 0.95 {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError.notSmaller(name)
        }
    }

    /// How an HDR picture's brightness is stored (HLG or PQ); nil when it isn't HDR.
    private static func hdrTransfer(_ format: CMFormatDescription) -> String? {
        let transfer = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return AVVideoTransferFunction_ITU_R_2100_HLG }
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String {
            return AVVideoTransferFunction_SMPTE_ST_2084_PQ
        }
        return nil
    }

    /// Moves one track from the reader to the writer as the writer asks for it. Each has
    /// a queue of its own, as the writer holds one back until the other catches up.
    /// Only that queue touches what's in here once it runs.
    private final class Pump: @unchecked Sendable {
        private let output: AVAssetReaderOutput
        private let input: AVAssetWriterInput
        private let queue: DispatchQueue
        private var ended = false
        private var waiting: CheckedContinuation<Void, Never>?

        init(output: AVAssetReaderOutput, input: AVAssetWriterInput, label: String) {
            self.output = output
            self.input = input
            input.expectsMediaDataInRealTime = false
            queue = DispatchQueue(label: "com.yihao.YihaosNotch.smaller-video.\(label)", qos: .userInitiated)
        }

        /// Until the track ends or `stop()`. False when the writer wouldn't take any more.
        func run(_ reached: @escaping @Sendable (Double) -> Void) async -> Bool {
            let refused = OSAllocatedUnfairLock(initialState: false)
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    waiting = continuation
                    guard !ended else { return resume() }
                    input.requestMediaDataWhenReady(on: queue) { [self] in
                        while !ended, input.isReadyForMoreMediaData {
                            guard let sample = output.copyNextSampleBuffer() else { return end() }
                            guard input.append(sample) else {
                                refused.withLock { $0 = true }
                                return end()
                            }
                            reached(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                        }
                    }
                }
            }
            return !refused.withLock { $0 }
        }

        /// The writer may never ask again (the user stopped it, or the disk is full), so
        /// this doesn't wait to be asked.
        func stop() { queue.async { self.end() } }

        private func end() {
            guard !ended else { return }
            ended = true
            input.markAsFinished()
            resume()
        }

        private func resume() {
            waiting?.resume()
            waiting = nil
        }
    }
}
