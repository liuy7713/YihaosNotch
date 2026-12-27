import AVFoundation
import Foundation
import Observation
import Testing
@testable import YihaosNotch

extension MeasureTests {
    /// What saying how far a conversion has got costs the main thread.
    @MainActor
    @Suite(.serialized) struct ProgressTests {
        private let settings = AppSettings.shared
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeasureProgress-\(UUID().uuidString)")

        /// With results saved in `folder`, which is deleted afterwards.
        private func saving(_ work: (_ out: URL) async throws -> Void) async throws {
            let before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            let out = folder.appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = (.folder, out.path, true)
            defer {
                (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
                try? FileManager.default.removeItem(at: folder)
            }
            try await work(out)
        }

        /// Half an hour of sound (silence, mono), read in about 1,200 pieces.
        @Test func halfAnHourOfSoundToWAV() async throws {
            try await saving { _ in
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
        }

        /// Stop half a second into making a PDF of 60 pictures smaller, which is one write that
        /// can't be interrupted: how long until the formats are back, and until it has ended.
        @Test func stopWhileAPDFIsMadeSmaller() async throws {
            try await saving { out in
                let input = folder.appendingPathComponent("pictures.pdf")
                try Self.pictures(60, to: input)
                let convert = ConvertService(settings: settings, recycle: { _ in })
                convert.stage([input])
                convert.convert(to: .smallerPDF)
                try await Task.sleep(for: .milliseconds(500))
                #expect(convert.isConverting)
                let start = ContinuousClock.now
                convert.stop()
                while convert.isConverting { try await Task.sleep(for: .milliseconds(1)) }
                let back = (ContinuousClock.now - start) / .milliseconds(1)
                while convert.isWorking { try await Task.sleep(for: .milliseconds(1)) }
                Measure.report("progress.stop.formatsBack", back, "ms")
                Measure.report("progress.stop.ended", (ContinuousClock.now - start) / .milliseconds(1), "ms")
                #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
            }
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

        /// A PDF with a picture of its own on each page, of noise, which is slow to compress.
        private static func pictures(_ count: Int, to url: URL) throws {
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            var noise = SystemRandomNumberGenerator()
            for _ in 0..<count {
                let side = 1_200
                var bytes = [UInt8](repeating: 0, count: side * side * 4)
                for index in stride(from: 0, to: bytes.count, by: 8) {
                    withUnsafeBytes(of: noise.next()) { bytes.replaceSubrange(index..<index + 8, with: $0) }
                }
                let picture = try #require(CGImage(
                    width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                    intent: .defaultIntent))
                pdf.beginPDFPage(nil)
                pdf.draw(picture, in: box)
                pdf.endPDFPage()
            }
            pdf.closePDF()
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
