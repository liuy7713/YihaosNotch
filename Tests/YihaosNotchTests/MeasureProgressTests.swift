import AVFoundation
import Foundation
import Observation
import Testing
@testable import YihaosNotch

extension MeasureTests {
    /// What saying how far a conversion has got costs the main thread.
    @MainActor
    @Suite(.serialized) struct ProgressTests {
        /// Half an hour of sound (silence, mono), read in about 1,200 pieces.
        @Test func halfAnHourOfSoundToWAV() async throws {
            let settings = AppSettings.shared
            let before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeasureProgress-\(UUID().uuidString)")
            let out = folder.appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            defer {
                (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
                try? FileManager.default.removeItem(at: folder)
            }
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = (.folder, out.path, true)
            let input = folder.appendingPathComponent("sound.aiff")
            try Self.silence(seconds: 30 * 60, to: input)

            let convert = ConvertService(settings: settings, recycle: { _ in })
            let changes = Changes(of: convert)
            convert.stage([input])
            convert.convert(to: .wav)
            let start = ContinuousClock.now
            changes.follow()
            await convert.job?.value
            let took = (ContinuousClock.now - start) / .seconds(1)
            #expect(convert.phase == .finished)
            Measure.report("progress.wav.panelUpdates", Double(changes.count), "updates")
            Measure.report("progress.wav.time", took * 1000, "ms")
            // Ten a second, the start, the file's end and the result.
            #expect(Double(changes.count) <= took * 10 + 5)
        }

        /// Counts what the panel would be drawn again for.
        private final class Changes: @unchecked Sendable {
            private let convert: ConvertService
            private(set) var count = 0
            init(of convert: ConvertService) { self.convert = convert }

            @MainActor func follow() {
                withObservationTracking { _ = convert.phase } onChange: { [self] in
                    // Only ever changed on the main actor.
                    MainActor.assumeIsolated {
                        count += 1
                        follow()
                    }
                }
            }
        }

        private static func silence(seconds: Int, to url: URL) throws {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: true,
            ]
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let second = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100))
            second.frameLength = 44_100
            for _ in 0..<seconds { try file.write(from: second) }
        }
    }
}
