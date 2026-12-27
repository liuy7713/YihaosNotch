import AppKit
import Foundation
import Testing
@testable import YihaosNotch

extension MeasureTests {
    /// Dropping, checking and undoing many files: how long the main thread, and so a hover
    /// or a click, has to wait.
    @MainActor
    @Suite(.serialized)
    final class DropTests {
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeasureDrops-\(UUID().uuidString)")
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)

        init() throws {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("out"), withIntermediateDirectories: true)
            before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            settings.convertSaveLocation = .folder
            settings.convertFolder = folder.appendingPathComponent("out").path
            settings.convertDropEnabled = true
        }

        private func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
        }

        /// Small files, a hundred to a folder.
        private func files(_ count: Int, _ ext: String) throws -> [URL] {
            try (0..<count).map { index in
                let place = folder.appendingPathComponent("in \(index / 100)", isDirectory: true)
                if index % 100 == 0 { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
                let url = place.appendingPathComponent("Holiday \(index).\(ext)")
                try Data("# One\n\nTwo.\n".utf8).write(to: url)
                return url
            }
        }

        private func milliseconds(_ work: () throws -> Void) rethrows -> Double {
            try ContinuousClock().measure(work) / .milliseconds(1)
        }

        @Test func sayingWhatHappenedToManyFiles() async {
            defer { cleanUp() }
            for count in [500, 1_000, 2_000] {
                let apart = (0..<count).map { URL(fileURLWithPath: "/Volumes/Photos/2026/Holiday \($0).png") }
                let alike = (0..<count).map { URL(fileURLWithPath: "/Volumes/Photos/\($0)/scans/Page.png") }
                for (what, urls) in [("different names", apart), ("one name", alike)] {
                    let news = HeldNews(unreachable: urls)
                    let (median, _) = await Measure.time(runs: 3) { #expect(news.text(among: urls) != nil) }
                    Measure.report("text about \(count) files, \(what)", median, "ms")
                }
            }
        }

        /// What dropping them and the look that follows hold up, when that look finds
        /// nothing, that none can be reached, or that none can be told from another.
        @Test func droppingManyFiles() async throws {
            defer { cleanUp() }
            let files = try files(2_000, "png")
            let gone: ConvertService.Checker = { files, _ in HeldCheck(unreachable: Set(files)) }
            let unknown: ConvertService.Checker = { files, known in
                known.isEmpty && files.count == 1 ? HeldCheck() : await HeldCheck.run(files, known: known)
            }
            let real: ConvertService.Checker = { await HeldCheck.run($0, known: $1) }
            for (what, checker) in [("as they were", real), ("unreachable", gone), ("unknown", unknown)] {
                let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: checker)
                convert.panelOpened()
                var hover = 0.0, stage = 0.0, checked = 0.0, redraw = 0.0
                let longest = await Measure.longestHoldUp {
                    hover = milliseconds { convert.hover(files) }
                    await Task.yield()
                    let start = ContinuousClock.now
                    stage = milliseconds { convert.stage(files) }
                    await convert.check?.value
                    checked = (ContinuousClock.now - start) / .milliseconds(1)
                    redraw = milliseconds { for _ in 0..<4 { _ = convert.notice } }
                }
                #expect(convert.files.count == 2_000)
                Measure.report("2,000 files \(what): hover", hover, "ms")
                Measure.report("2,000 files \(what): drop", stage, "ms")
                Measure.report("2,000 files \(what): drop until checked", checked, "ms")
                Measure.report("2,000 files \(what): one redraw's text", redraw, "ms")
                Measure.report("2,000 files \(what): longest hold-up", longest, "ms")
                let again = await Measure.longestHoldUp {
                    convert.panelOpened()
                    await convert.check?.value
                }
                Measure.report("2,000 files \(what): looked at again, longest hold-up", again, "ms")
            }
        }

        /// Gone, then dropped again from where they were put back.
        @Test func droppingLostFilesAgain() async throws {
            defer { cleanUp() }
            let files = try files(2_001, "png")
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            convert.panelOpened()
            convert.stage(files)
            await convert.check?.value
            for file in files.dropFirst() { try FileManager.default.removeItem(at: file) }
            let lost = await Measure.longestHoldUp {
                convert.panelOpened()
                await convert.check?.value
                _ = convert.notice
            }
            #expect(convert.files.count == 1 && convert.news.gone.count == 2_000)
            Measure.report("2,000 files gone: longest hold-up", lost, "ms")
            for file in files.dropFirst() { try Data("x".utf8).write(to: file) }
            let again = await Measure.longestHoldUp {
                convert.stage(files)
                await convert.check?.value
            }
            #expect(convert.files.count == 2_001 && convert.news.gone.isEmpty)
            Measure.report("2,000 files gone and dropped again: longest hold-up", again, "ms")
        }

        /// The parts of a drop, to see where its time goes.
        @Test func partsOfADrop() async throws {
            defer { cleanUp() }
            for ext in ["png", "docx", "key"] {
                let files = try files(2_000, ext)
                let targets = ConvertCatalog.targets(for: files)
                var parts: [(String, Double)] = []
                parts.append(("kinds", await Measure.time { _ = files.map(ConvertCatalog.kind(of:)) }.median))
                parts.append(("targets", await Measure.time { _ = ConvertCatalog.targets(for: files) }.median))
                parts.append(("traits", await Measure.time { _ = HeldTraits(files: files, targets: targets) }.median))
                parts.append(("describe", await Measure.time { _ = ConvertCatalog.describe(files) }.median))
                parts.append(("refusal", await Measure.time { _ = ConvertCatalog.refusal(for: files) }.median))
                for (part, took) in parts { Measure.report("2,000 .\(ext): \(part)", took, "ms") }
            }
            let files = try files(2_000, "png")
            // One that doesn't go with the rest: why not, and how many.
            let stray = files.dropLast() + [folder.appendingPathComponent("stuff.zip")]
            Measure.report("2,000 with one unknown: refusal",
                           await Measure.time { #expect(ConvertCatalog.refusal(for: Array(stray)) != nil) }.median, "ms")
            Measure.report("2,000 standardized", await Measure.time { _ = Set(files.map(\.standardizedFileURL)) }.median, "ms")
            let board = NSPasteboard(name: .init("MeasureDrops-\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            board.clearContents()
            board.writeObjects(files as [NSURL])
            let read = await Measure.time {
                let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                #expect(urls?.count == 2_000)
            }
            Measure.report("2,000 read from a pasteboard", read.median, "ms")
            let convert = ConvertService(settings: settings)
            Measure.report("where they're saved, 1,000 times",
                           milliseconds { for _ in 0..<1_000 { _ = convert.destinationDescription } }, "ms")
            Measure.report("a place in the strip, 1,000 times", milliseconds {
                for index in 0..<1_000 { #expect(StripGeometry.scrollStep(at: CGFloat(100 + index % 400), viewport: 640) == 0) }
            }, "ms")
        }

        /// A big batch, saved as one folder, then looked at and undone.
        @Test func undoingAFolderOfFiveThousand() async throws {
            defer { cleanUp() }
            let binned = Binned()
            let convert = ConvertService(settings: settings, recycle: { await binned.add($0) }, sizer: { _ in 1 })
            convert.panelOpened()
            convert.stage(try files(5_000, "md"))
            convert.convert(to: .html)
            await convert.job?.value
            let output = try #require(convert.output)
            #expect(output.count == 5_000 && output.urls.count == 1)
            Measure.report("a look at a folder of 5,000", await Measure.time { _ = await ConvertOutput.look(at: output) }.median, "ms")
            var took = 0.0
            let longest = try await Measure.longestHoldUp {
                let start = ContinuousClock.now
                convert.undo()
                while convert.isWorking { try await Task.sleep(for: .milliseconds(1)) }
                took = (ContinuousClock.now - start) / .milliseconds(1)
            }
            #expect(await binned.urls == output.urls)
            Measure.report("undoing a folder of 5,000: until it's done", took, "ms")
            Measure.report("undoing a folder of 5,000: longest hold-up", longest, "ms")
        }

        private actor Binned {
            private(set) var urls: [URL] = []
            func add(_ more: [URL]) { urls += more }
        }
    }
}
