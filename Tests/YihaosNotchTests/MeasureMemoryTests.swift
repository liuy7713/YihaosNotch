import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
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
    }
}
