import Foundation
import Testing
@testable import YihaosNotch

extension MeasureTests {
    /// Long text files and web pages, up to the size that's still converted. For memory, run
    /// one test at a time.
    @Suite(.serialized) struct TextFilesTests {
        private func measure(_ name: String, _ data: Data, _ ending: String, to target: ConvertTarget) async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeasureText-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("long.\(ending)"), out = folder.appendingPathComponent("out")
            try data.write(to: file)
            let work = { _ = try await Documents.convert(file, to: target, useWord: false, out: out) }
            // First: later runs use the memory of earlier ones again.
            let (peak, _) = try await Measure.memory(work)
            let (median, _) = try await Measure.time(runs: 3, work)
            Measure.report("\(name), \(data.count / 1_000_000) MB, median", median, "ms")
            Measure.report("\(name), \(data.count / 1_000_000) MB, peak", peak, "MB")
            #expect(peak < 60 + 12 * Double(data.count) / 1_000_000)
        }

        private let line = "Les clés sont rendues à la réception après l’été, et le café ouvre à six heures.\n"

        @Test func textInUTF8() async throws {
            let text = String(repeating: line, count: 20_000_000 / line.utf8.count)
            try await measure("text in UTF-8", Data(text.utf8), "txt", to: .text)
        }

        @Test func textInWindows1252() async throws {
            let text = String(repeating: line, count: 20_000_000 / line.utf8.count)
            try await measure("text in Windows-1252", try #require(text.data(using: .windowsCP1252)), "txt", to: .text)
        }

        @Test func markdown() async throws {
            let text = String(repeating: "- " + line, count: 1_000_000 / line.utf8.count)
            try await measure("Markdown in UTF-8", Data(text.utf8), "md", to: .html)
        }

        /// How long the notch can't answer while a page is converted that's nearly all taken out,
        /// so without macOS's reading of what's left, which needs the main thread.
        @Test func pageHoldUp() async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeasureText-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("long.html"), out = folder.appendingPathComponent("out.txt")
            let row = #"<script src="http://web.test/a.js">let a = "<p>\#(line)</p>"</script><img src="http://web.test/a.png">"#
            try Data(("<p>Words</p>" + String(repeating: row, count: 20_000_000 / row.utf8.count)).utf8).write(to: file)
            var longest: [Double] = []
            for _ in 0..<5 {
                longest.append(try await Measure.longestHoldUp { _ = try await Documents.convert(file, to: .text, useWord: false, out: out) })
            }
            longest.sort()
            Measure.report("a 20 MB page, main thread held up, median", longest[2], "ms")
            Measure.report("a 20 MB page, main thread held up, longest", longest[4], "ms")
        }

        /// What's taken out of a page, without the reading of it, which takes much longer.
        @Test func pages() async throws {
            let row = #"<p class="x" style="color: red; background: url(http://web.test/b.png)">\#(line)<img src="http://web.test/a.png"><a href="http://link.test/">x</a></p>"#
            let page = String(repeating: row, count: 20_000_000 / row.utf8.count)
            let work = { _ = TextSystem.offline(page) }
            let (peak, _) = await Measure.memory(work)
            let (median, _) = await Measure.time(runs: 3, work)
            Measure.report("what a page would load, 20 MB, median", median, "ms")
            Measure.report("what a page would load, 20 MB, peak", peak, "MB")
            #expect(peak < 150)
        }
    }
}
