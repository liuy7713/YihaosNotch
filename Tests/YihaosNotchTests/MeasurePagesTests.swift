import AppKit
import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

extension MeasureTests {
    /// Picking pages of a scan, about a megabyte a page, and opening one of them.
    @Suite(.serialized) struct PagesTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "measure-\(UUID().uuidString)")

        init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        /// Pages of noise, which doesn't get any smaller.
        private func writeScan(_ pages: Int) throws -> URL {
            let url = folder.appending(path: "Scan.pdf"), side = 1100
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            var random = SystemRandomNumberGenerator()
            for _ in 0..<pages {
                try autoreleasepool {
                    let noise = Data((0..<side * side / 8).flatMap { _ in withUnsafeBytes(of: random.next(), Array.init) })
                    let provider = try #require(CGDataProvider(data: noise as CFData))
                    let image = try #require(CGImage(
                        width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                        shouldInterpolate: false, intent: .defaultIntent))
                    context.beginPDFPage(nil)
                    context.draw(image, in: box.insetBy(dx: 40, dy: 40))
                    context.endPDFPage()
                }
            }
            context.closePDF()
            return url
        }

        @Test(arguments: [20, 200]) func ofAScan(pages: Int) async throws {
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = try writeScan(pages)
            let size = try Double(#require(input.resourceValues(forKeys: [.fileSizeKey]).fileSize)) / 1_000_000
            Measure.report("\(pages)-page scan, size", size, "MB")

            var revision: FileRevision?
            let counting = try await Measure.memory {
                let counted = try await Converters.countPages(of: input) { try await Converters.pageCount(of: $0) }
                revision = counted.revision
                #expect(counted.count == pages)
            }
            let (count, _) = try await Measure.time(runs: 3) {
                _ = try await Converters.countPages(of: input) { try await Converters.pageCount(of: $0) }
            }
            let known = try #require(revision)
            let (again, _) = await Measure.time { _ = await known.isCurrent(input) }
            Measure.report("\(pages)-page scan, counted, peak", counting.peak, "MB")
            Measure.report("\(pages)-page scan, counted, time", count, "ms")
            Measure.report("\(pages)-page scan, looked at again, time", again, "ms")

            let clock = ContinuousClock(), began = clock.now
            let taking = try await Measure.memory {
                let options = Converters.Options(pages: try PageSelection("\(pages / 2)-1", last: pages), pagesFrom: known)
                _ = try await Converters.convert(input, to: .somePages, options: options, into: folder) { _ in }
            }
            Measure.report("\(pages)-page scan, half its pages, peak", taking.peak, "MB")
            Measure.report("\(pages)-page scan, half its pages, kept", taking.kept, "MB")
            Measure.report("\(pages)-page scan, half its pages, time", (clock.now - began) / .milliseconds(1), "ms")

            var shown: PDFDocument?
            let showing = try await Measure.memory {
                shown = PDFDocument(data: try #require(await AskService.contents(of: input)).data)
                _ = try #require(shown?.page(at: pages / 2)).thumbnail(of: CGSize(width: 600, height: 800), for: .mediaBox)
            }
            #expect(shown?.pageCount == pages)
            Measure.report("\(pages)-page scan, a page shown, peak", showing.peak, "MB")
            Measure.report("\(pages)-page scan, a page shown, kept", showing.kept, "MB")
            #expect(counting.peak < 100 && taking.peak < 100 && showing.peak < 100)
        }
    }
}
