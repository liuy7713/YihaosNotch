import AppKit
import Foundation
import Testing
@testable import YihaosNotch

extension ConvertServiceSuites {
    /// What can be done with a result: dragging every file of it, trying what failed again,
    /// and Undo once things have changed.
    @MainActor
    @Suite(.serialized)
    final class ResultTests {
        private let folder: URL
        private let out: URL
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)
        private var binned: [URL] = []

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("Result-\(UUID().uuidString)")
            out = folder.appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            settings.convertSaveLocation = .folder
            settings.convertFolder = out.path
            settings.convertDropEnabled = true
        }

        private func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
        }

        private func service() -> ConvertService {
            ConvertService(settings: settings, recycle: { [unowned self] in binned += $0 }, sizer: { _ in 1 })
        }

        private func picture(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            try #require(image?.representation(using: .png, properties: [:])).write(to: url)
            return url
        }

        private func broken(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("not a picture".utf8).write(to: url)
            return url
        }

        private func convert(_ files: [URL], to target: ConvertTarget = .jpeg) async throws -> ConvertService {
            let convert = service()
            convert.panelOpened()
            convert.stage(files)
            convert.convert(to: target)
            await convert.job?.value
            #expect(convert.phase == .finished)
            return convert
        }

        private func pictures(_ count: Int) throws -> [URL] { try (1...count).map { try picture("in\($0).png") } }

        /// What an app gets when these are dropped on it.
        private func received(_ urls: [URL]) throws -> [URL] {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let items = DragOutView.items(for: urls, at: .zero).compactMap { $0.item as? NSPasteboardWriting }
            pasteboard.clearContents()
            #expect(pasteboard.writeObjects(items))
            #expect(pasteboard.pasteboardItems?.count == urls.count)
            return try #require(pasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL])
        }

        private func dragged(_ convert: ConvertService) async throws -> [URL] {
            let output = try #require(convert.output)
            let urls = await convert.filesToDrag(output.id)
            return urls.isEmpty ? [] : try received(urls)
        }

        @Test(arguments: [(1, "Drag it anywhere"), (2, "Drag all 2"), (5, "Drag all 5")])
        func aDragTakesEveryFileInOrder(count: Int, label: String) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(count))
            #expect(convert.output?.dragLabel == label)
            #expect(try await dragged(convert).map(\.lastPathComponent) == (1...count).map { "in\($0).jpg" })
        }

        @Test func sixMakeOneFolderAndADragTakesIt() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(6))
            #expect(convert.output?.dragLabel == "Drag folder")
            #expect(convert.output?.report.title == "6 JPEGs saved")
            let got = try await dragged(convert)
            #expect(got.map(\.lastPathComponent) == ["Converted to JPEG"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: got[0].path).count == 6)
        }

        @Test func aMergeIsOnePDF() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(3), to: .pdf)
            #expect(convert.output?.dragLabel == "Drag PDF")
            #expect(convert.output?.report.title == "PDF saved")
            #expect(try await dragged(convert).map(\.lastPathComponent) == ["in1.pdf"])
        }

        /// One that has gone or been replaced is said first; only the next drag takes the rest.
        @Test func aSmallerDragIsExplainedFirst() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(3))
            let results = convert.results
            try FileManager.default.removeItem(at: results[0])
            #expect(try await dragged(convert).isEmpty)
            #expect(convert.output?.changesText == "in1.jpg has moved or gone since it was saved.")
            #expect(convert.output?.dragLabel == "Drag the other 2")
            #expect(try await dragged(convert).map(\.lastPathComponent) == ["in2.jpg", "in3.jpg"])
            // Another file under a result's name is never passed off as it.
            try FileManager.default.removeItem(at: results[1])
            try await Task.sleep(for: .milliseconds(20))
            try Data("someone else's".utf8).write(to: results[1])
            #expect(try await dragged(convert).isEmpty)
            #expect(convert.output?.changes.replaced == [results[1]])
            #expect(convert.output?.dragLabel == "Drag the other one")
            #expect(try await dragged(convert).map(\.lastPathComponent) == ["in3.jpg"])
            try FileManager.default.removeItem(at: results[2])
            #expect(try await dragged(convert).isEmpty)
            #expect(convert.output?.dragLabel == nil)
            #expect(try await dragged(convert).isEmpty)
        }

        @Test func aFileMissingFromTheFolderIsSaid() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(6))
            let batch = try #require(convert.results.first)
            try FileManager.default.removeItem(at: batch.appendingPathComponent("in2.jpg"))
            #expect(try await dragged(convert).isEmpty)
            #expect(convert.output?.changesText == "A file has moved out of the folder since.")
            #expect(try await dragged(convert) .count == 1)
        }

        @Test func aResultDraggedBackIsNotANewDrop() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(2))
            let results = convert.results
            convert.isDraggingOut = true
            #expect(!convert.reacts(to: results))
            convert.hover(results)
            #expect(convert.phase == .finished)
            convert.stage(results)
            #expect(convert.phase == .finished && convert.results == results)
            convert.isDraggingOut = false
            #expect(convert.reacts(to: results))
        }

        @Test func whatFailedCanBeTriedAgain() async throws {
            defer { cleanUp() }
            var heard: (Int, Int, Bool)?
            let good = try picture("good.png"), bad = try broken("bad.png")
            let convert = service()
            convert.onFinish = { heard = ($0, $1, $2) }
            convert.panelOpened()
            convert.stage([good, bad])
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(heard.map { $0 == (1, 2, true) } == true)
            #expect(convert.output?.report.title == "1 of 2 converted")
            #expect(try await dragged(convert).map(\.lastPathComponent) == ["good.jpg"])
            convert.retryUnconverted()
            #expect(convert.phase == .choosing && convert.files == [bad])
            // Every reason is given when nothing could be made.
            convert.stage([try broken("worse.png")])
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .failed("Couldn't read bad.png. Couldn't read worse.png."))
        }

        /// All of a merge or none of it.
        @Test func aMergeWithABadFileMakesNothing() async throws {
            defer { cleanUp() }
            let convert = service()
            convert.panelOpened()
            convert.stage([try picture("good.png"), try broken("bad.png")])
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .failed("Couldn't read bad.png."))
            #expect(convert.output == nil && convert.files.count == 2)
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        }

        @Test func aFallbackSaysWhereItWent() async throws {
            defer { cleanUp() }
            // A folder that isn't there any more.
            settings.convertFolder = folder.appendingPathComponent("gone").path
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            var outcome = ConvertService.Outcome()
            outcome.converted = 1
            outcome.made = [downloads.appendingPathComponent("made up.jpg")]
            outcome.sources = [folder.appendingPathComponent("in.png")]
            outcome.notes = ["Your chosen folder is gone."]
            let output = ConvertOutput(outcome, target: .jpeg)
            #expect(output.report.title == "Saved to Downloads" && output.report.needsLook)
            #expect(output.report.details == ["Your chosen folder is gone."])
            // Not said twice.
            #expect(!output.line.contains("Downloads"))
        }
    }
}
