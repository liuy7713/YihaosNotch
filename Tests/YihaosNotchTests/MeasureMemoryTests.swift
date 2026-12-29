import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

extension MeasureTests {
    /// Jobs whose memory once grew with the length of the file.
    @Suite(.serialized) struct MemoryTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "measure-\(UUID().uuidString)")

        init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        // MARK: Agents' histories

        /// A Claude Code and a Codex session, each with a history of `megabytes`.
        private func writeHistories(_ megabytes: Int, now: Date) throws {
            func write(_ path: String, _ first: String, _ lines: [String] = []) throws {
                let file = folder.appending(path: path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: file.path, contents: Data(first.utf8))
                guard !lines.isEmpty else { return }
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                // About a megabyte at a time.
                let block = Data(lines.joined().utf8)
                for _ in 0..<(megabytes * 1_000_000 / block.count) { try handle.write(contentsOf: block) }
                try handle.close()
            }
            let began = Int((now.timeIntervalSince1970 - 600) * 1000), said = String(repeating: "word ", count: 380)
            try write(".claude/sessions/42.json", """
                {"pid":42,"sessionId":"long","cwd":"/work/site","status":"busy","startedAt":\(began),"statusUpdatedAt":\(began + 60_000)}
                """)
            try write(".claude/projects/site/long.jsonl", "", (0..<500).map { index in
                index % 4 == 0
                    ? #"{"message":{"id":"m\#(index)","usage":{"input_tokens":3,"output_tokens":40},"content":"\#(said)"}}"# + "\n"
                    : #"{"message":{"content":"\#(said)"}}"# + "\n"
            })
            let stamp = now.addingTimeInterval(-300).formatted(.iso8601)
            try write(".codex/sessions/2026/12/26/rollout-long.jsonl", #"{"type":"session_meta","payload":{"id":"codex","cwd":"/work/site"}}"# + "\n"
                + #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"task_started"}}"# + "\n", (0..<500).map { index in
                index % 4 == 0
                    ? #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"output_tokens":\#(index)}}}}"# + "\n"
                    : #"{"type":"response_item","payload":{"type":"message","text":"\#(said)"}}"# + "\n"
            })
        }

        @Test(arguments: [10, 200]) func agentHistories(megabytes: Int) async throws {
            defer { try? FileManager.default.removeItem(at: folder) }
            let now = Date.now
            try writeHistories(megabytes, now: now)
            let reader = AgentSessionReader(home: folder, isRunning: { _, _ in true }, isLocked: { _ in true })
            var found: [AgentSession] = []
            let clock = ContinuousClock(), began = clock.now
            let (peak, kept) = await Measure.memory { found = await reader.sessions(now: now) }
            let took = (clock.now - began) / .milliseconds(1)
            #expect(found.count == 2 && found.allSatisfy { ($0.tokens?.total ?? 0) > 0 })
            Measure.report("agent histories, 2 × \(megabytes) MB, first read, peak", peak, "MB")
            Measure.report("agent histories, 2 × \(megabytes) MB, first read, kept", kept, "MB")
            Measure.report("agent histories, 2 × \(megabytes) MB, first read, time", took, "ms")
            #expect(peak < 60)
            let (again, _) = await Measure.time { _ = await reader.sessions(now: now) }
            Measure.report("agent histories, 2 × \(megabytes) MB, read again, time", again, "ms")
        }

        // MARK: PDFs

        /// A scan of A4 at 300 dpi, of its own size and with a point for each pixel, which took
        /// about 700 MB. The second time, as the first loads what macOS reads with.
        @Test(arguments: [false, true]) func readingAScan(aPointAPixel: Bool) async throws {
            defer { try? FileManager.default.removeItem(at: folder) }
            let page = MadePage.prose(9), url = folder.appending(path: "Scan.pdf")
            try page.pdf(aPointAPixel: aPointAPixel).write(to: url)
            _ = try await TextReading.pages(of: url) { _ in }
            var text = ""
            let (peak, kept) = try await Measure.memory { text = try await TextReading.pages(of: url) { _ in }.pages[0] }
            let name = "reading a scan \(aPointAPixel ? "with a point a pixel" : "of A4")"
            Measure.report("\(name), peak", peak, "MB")
            Measure.report("\(name), kept", kept, "MB")
            #expect(page.wordsRead(in: text) >= 0.95)
            #expect(peak < 400)
        }

        /// A4 pages of small text.
        private func writePDF(_ pages: Int) throws -> URL {
            let url = folder.appending(path: "Report.pdf")
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            for page in 1...pages {
                context.beginPDFPage(nil)
                let text = (1...45).map { "Page \(page), line \($0): the quick brown fox jumps over the lazy dog, again and again." }
                let words = NSAttributedString(string: text.joined(separator: "\n"), attributes: [.font: NSFont.systemFont(ofSize: 11)])
                let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(words), CFRange(),
                                                     CGPath(rect: box.insetBy(dx: 50, dy: 50), transform: nil), nil)
                CTFrameDraw(frame, context)
                context.endPDFPage()
            }
            context.closePDF()
            return url
        }

        @Test(arguments: [(30, ConvertTarget.png), (300, .png), (30, .jpeg), (300, .jpeg)])
        func pagesToPictures(pages: Int, target: ConvertTarget) async throws {
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = try writePDF(pages)
            var made: URL?
            let clock = ContinuousClock(), began = clock.now
            let (peak, kept) = try await Measure.memory {
                made = try await Converters.pdfPages(input, to: target, folder: folder, base: "Pages") { _ in }
            }
            let took = (clock.now - began) / .milliseconds(1)
            let names = try FileManager.default.contentsOfDirectory(atPath: #require(made).path)
            #expect(Set(names) == Set((1...pages).map { "Pages \($0).\(target.fileExtension)" }))
            Measure.report("\(pages)-page PDF to \(target.rawValue), peak", peak, "MB")
            Measure.report("\(pages)-page PDF to \(target.rawValue), kept", kept, "MB")
            Measure.report("\(pages)-page PDF to \(target.rawValue), time", took, "ms")
            #expect(peak < 200)
        }

        /// Photos of 12 megapixels, each its own: smooth colours with fine noise.
        private func writePhotos(_ count: Int, _ type: UTType) throws -> [URL] {
            let width = 4032, height = 3024
            return try (0..<count).map { number in
                let url = folder.appending(path: "Photo \(number).\(type.preferredFilenameExtension ?? "")")
                try autoreleasepool {
                    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                         space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
                    var seed = UInt32(number + 7)
                    for y in 0..<height { for x in 0..<width {
                        seed = seed &* 1664525 &+ 1013904223
                        let noise = Int(seed >> 28), at = (y * width + x) * 4
                        bytes[at] = UInt8(x * 200 / width + noise)
                        bytes[at + 1] = UInt8(y * 200 / height + noise)
                        bytes[at + 2] = UInt8((x + y) * 200 / (width + height) + noise)
                    } }
                    let to = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(to, try #require(context.makeImage()), [
                        kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 0.85,
                    ] as CFDictionary)
                    try #require(CGImageDestinationFinalize(to))
                }
                return url
            }
        }

        @Test(arguments: PhotoTests.writesHEIC ? [UTType.jpeg, .heic] : [.jpeg])
        func photosToOnePDF(type: UTType) async throws {
            defer { try? FileManager.default.removeItem(at: folder) }
            let photos = try writePhotos(120, type), out = folder.appending(path: "Photos.pdf")
            let clock = ContinuousClock(), began = clock.now
            let (peak, kept) = try await Measure.memory {
                try await Converters.combinedPDF(photos, out: out, stripLocation: true)
            }
            let took = (clock.now - began) / .milliseconds(1), name = "120 photos (\(type.preferredFilenameExtension ?? "")) to one PDF"
            Measure.report("\(name), peak", peak, "MB")
            Measure.report("\(name), kept", kept, "MB")
            Measure.report("\(name), time", took, "ms")
            // As much as two photos being made ready, however many there are.
            #expect(peak < 350)
        }

        /// What's in a picture with clear parts: one colour with a soft edge, a photo with one, or
        /// fine noise all over, which can't be packed, in how clear it is too.
        enum Clear: String { case flat, cutOut = "cut out", noise }

        private func writeClear(_ count: Int, megapixels: Int, _ kind: Clear) throws -> [URL] {
            let height = Int((Double(megapixels) * 1_000_000 * 3 / 4).squareRoot()), width = height * 4 / 3
            return try (0..<count).map { number in
                let url = folder.appending(path: "Clear \(number).png")
                try autoreleasepool {
                    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
                    var seed = UInt32(number + 7)
                    for y in 0..<height { for x in 0..<width {
                        seed = seed &* 1664525 &+ 1013904223
                        let at = (y * width + x) * 4, noise = Int(seed >> 28)
                        let across = Double(x) / Double(width) - 0.5, down = Double(y) / Double(height) - 0.5
                        let edge = (0.16 - across * across - down * down) * 60
                        let clear = kind == .noise ? Int(seed >> 8 & 255) : Int(max(0, min(1, edge)) * 255)
                        let colour: (Int, Int, Int) = switch kind {
                        case .flat: (200, 120, 60)
                        case .cutOut: (x * 200 / width + noise, y * 200 / height + noise, (x + y) * 200 / (width + height) + noise)
                        case .noise: (Int(seed >> 24), Int(seed >> 16 & 255), Int(seed >> 12 & 255))
                        }
                        bytes[at] = UInt8(colour.0 * clear / 255)
                        bytes[at + 1] = UInt8(colour.1 * clear / 255)
                        bytes[at + 2] = UInt8(colour.2 * clear / 255)
                        bytes[at + 3] = UInt8(clear)
                    } }
                    let to = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(to, try #require(context.makeImage()), nil)
                    try #require(CGImageDestinationFinalize(to))
                }
                return url
            }
        }

        /// Little more than the picture's pixels, twice: as macOS reads them, and drawn afresh.
        @Test(arguments: [(1, 12, Clear.flat), (10, 12, .flat), (1, 12, .cutOut), (10, 12, .cutOut), (1, 12, .noise), (10, 12, .noise),
                          (1, 48, .flat), (1, 48, .cutOut), (1, 48, .noise)])
        func clearPicturesToOnePDF(count: Int, megapixels: Int, kind: Clear) async throws {
            defer { try? FileManager.default.removeItem(at: folder) }
            let pictures = try writeClear(count, megapixels: megapixels, kind), out = folder.appending(path: "Clear.pdf")
            let clock = ContinuousClock(), began = clock.now
            let (peak, kept) = try await Measure.memory {
                try await Converters.combinedPDF(pictures, out: out, stripLocation: true)
            }
            let took = (clock.now - began) / .milliseconds(1)
            let name = "\(count) see-through of \(megapixels) MP (\(kind.rawValue)) to a PDF"
            Measure.report("\(name), peak", peak, "MB")
            Measure.report("\(name), kept", kept, "MB")
            Measure.report("\(name), time", took, "ms")
            #expect(peak < (megapixels == 48 ? 480 : 300))
            Measure.report("\(name), file", Double(try Data(contentsOf: out, options: .mappedIfSafe).count) / 1_000_000, "MB")
        }
    }
}
