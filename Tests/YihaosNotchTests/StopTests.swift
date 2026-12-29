import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

extension ConvertServiceSuites {
    /// Stop while something goes on that can't be interrupted, as writing a smaller PDF can't:
    /// a converter that's deaf to it until the test lets it go.
    @MainActor
    @Suite(.serialized)
    final class StopTests {
        private let folder: URL
        private let out: URL
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)
        private var binned: [URL] = []
        private var binFails = false
        private let deaf = Deaf()

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("Stop-\(UUID().uuidString)")
            out = folder.appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            settings.convertSaveLocation = .folder
            settings.convertFolder = out.path
            settings.convertDropEnabled = true
        }

        /// Every test ends with this.
        private func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
        }

        /// Holds the turns it's told to, and remembers where each worked.
        private actor Deaf {
            private var held: Set<Int> = []
            private(set) var turns: [URL] = []
            private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
            private(set) var working = 0
            private(set) var mostAtOnce = 0

            func hold(_ turns: Int...) { held.formUnion(turns) }
            func work(in scratch: URL) async {
                turns.append(scratch)
                let turn = turns.count
                working += 1
                mostAtOnce = max(mostAtOnce, working)
                if held.contains(turn) { await withCheckedContinuation { waiting[turn] = $0 } }
                working -= 1
            }
            func letGo(_ turn: Int) {
                held.remove(turn)
                waiting.removeValue(forKey: turn)?.resume()
            }
            func reached(_ turn: Int) async throws {
                try #require(await eventually { turns.count >= turn && (waiting[turn] != nil || !held.contains(turn)) })
            }
        }

        private func recycle(_ urls: [URL]) async throws {
            binned += urls
            if binFails { throw CocoaError(.fileWriteNoPermission) }
        }

        private func service() -> ConvertService {
            ConvertService(settings: settings, recycle: { [unowned self] in try await recycle($0) }, sizer: { _ in 1 }, converter: { [deaf] input, target, _, scratch, progress in
                progress(0.1)
                await deaf.work(in: scratch)
                progress(0.9)
                let made = scratch.appendingPathComponent(input.deletingPathExtension().lastPathComponent)
                    .appendingPathExtension(target.fileExtension)
                try Data("made".utf8).write(to: made)
                return (made, nil)
            })
        }

        private func pngs(_ names: String...) throws -> [URL] {
            try names.map { name in
                let url = folder.appendingPathComponent("\(name).png")
                try writePNG(url)
                return url
            }
        }

        private var saved: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted() }

        private func ended(_ convert: ConvertService) async throws {
            #expect(try await eventually { !convert.isWorking })
        }

        @Test func stopIsBackAtOnceAndNothingLands() async throws {
            defer { cleanUp() }
            await deaf.hold(1)
            let convert = service()
            convert.stage(try pngs("a"))
            convert.convert(to: .jpeg)
            try await deaf.reached(1)
            convert.stop()
            #expect(convert.phase == .choosing && convert.job == nil)
            // An update waits for it all the same.
            #expect(convert.isWorking)
            let scratch = try #require(await deaf.turns.first)
            #expect(FileManager.default.fileExists(atPath: scratch.path))

            await deaf.letGo(1)
            try await ended(convert)
            #expect(convert.phase == .choosing && convert.results.isEmpty)
            #expect(saved.isEmpty && binned.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: scratch.deletingLastPathComponent().path))
        }

        @Test func startingAgainAtOnceIsLeftAlone() async throws {
            defer { cleanUp() }
            await deaf.hold(1, 2)
            let convert = service()
            convert.stage(try pngs("a"))
            convert.convert(to: .jpeg)
            try await deaf.reached(1)
            convert.stop()
            convert.convert(to: .heic)
            try await deaf.reached(2)
            #expect(try await eventually {
                convert.phase == .converting(target: .heic, done: 0, total: 1, fraction: 0.1)
            })
            // The old one says how far it is and ends, while the new one is still at it.
            await deaf.letGo(1)
            let first = try #require(await deaf.turns.first)
            #expect(try await eventually { !FileManager.default.fileExists(atPath: first.path) })
            try await Task.sleep(for: .milliseconds(150))
            #expect(convert.phase == .converting(target: .heic, done: 0, total: 1, fraction: 0.1))
            #expect(saved.isEmpty)

            await deaf.letGo(2)
            await convert.job?.value
            #expect(convert.phase == .finished && convert.results.map(\.lastPathComponent) == ["a.heic"])
            #expect(saved == ["a.heic"] && binned.isEmpty)
            #expect(!convert.isWorking)
        }

        @Test func theNewOneCanEndFirst() async throws {
            defer { cleanUp() }
            await deaf.hold(1)
            let convert = service()
            convert.stage(try pngs("a"))
            convert.convert(to: .jpeg)
            try await deaf.reached(1)
            convert.stop()
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished && convert.isWorking)
            await deaf.letGo(1)
            try await ended(convert)
            #expect(convert.phase == .finished && convert.results.map(\.lastPathComponent) == ["a.jpg"])
            #expect(saved == ["a.jpg"] && binned.isEmpty)
        }

        /// The first file is in its place already, and someone saves over the second.
        @Test func whatHadLandedGoesToTheBinIfItsStillThat() async throws {
            defer { cleanUp() }
            await deaf.hold(3)
            let convert = service()
            convert.stage(try pngs("a", "b", "c"))
            convert.convert(to: .jpeg)
            try await deaf.reached(3)
            #expect(saved == ["a.jpg", "b.jpg"])
            let b = out.appendingPathComponent("b.jpg")
            try FileManager.default.removeItem(at: b)
            try Data("mine".utf8).write(to: b)
            convert.stop()
            #expect(convert.phase == .choosing && binned.isEmpty)
            await deaf.letGo(3)
            try await ended(convert)
            #expect(binned.map(\.lastPathComponent) == ["a.jpg"])
            #expect(saved == ["a.jpg", "b.jpg"])
        }

        /// Stop at all moments from the click to the result, so also as the files are being put
        /// in their place: whatever had landed, and nothing else, goes to the Bin.
        @Test func stopAtAnyMomentKeepsNothing() async throws {
            defer { cleanUp() }
            let convert = service()
            convert.stage(try pngs("a", "b", "c"))
            for round in stride(from: 0, to: 60, by: everyCase ? 1 : 2) {
                binned = []
                convert.convert(to: .jpeg)
                let start = ContinuousClock.now
                while ContinuousClock.now - start < .microseconds(round * 150) { await Task.yield() }
                if convert.isConverting { convert.stop() } else { convert.undo() }
                #expect(convert.phase == .choosing)
                try await ended(convert)
                // (The Bin here leaves them where they are.)
                #expect(binned.map(\.lastPathComponent).sorted() == saved)
                for name in saved { try FileManager.default.removeItem(at: out.appendingPathComponent(name)) }
            }
        }

        @Test func stoppingTwiceIsStoppingOnce() async throws {
            defer { cleanUp() }
            await deaf.hold(1, 2)
            let convert = service()
            convert.stage(try pngs("a"))
            convert.convert(to: .jpeg)
            try await deaf.reached(1)
            convert.stop()
            convert.stop()
            #expect(convert.phase == .choosing)
            convert.convert(to: .jpeg)
            try await deaf.reached(2)
            convert.stop()
            convert.stop()
            await deaf.letGo(2)
            let second = try #require(await deaf.turns.last)
            #expect(try await eventually { !FileManager.default.fileExists(atPath: second.path) })
            #expect(convert.isWorking)
            await deaf.letGo(1)
            try await ended(convert)
            #expect(convert.phase == .choosing && saved.isEmpty && binned.isEmpty)
            // And none of that is in the way of the next.
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished && saved == ["a.jpg"])
        }

        @Test(arguments: [false, true]) func closingAfterStopStaysClosed(binRefuses: Bool) async throws {
            defer { cleanUp() }
            binFails = binRefuses
            await deaf.hold(2)
            let convert = service()
            convert.stage(try pngs("a", "b"))
            convert.convert(to: .jpeg)
            try await deaf.reached(2)
            convert.stop()
            convert.dismiss()
            #expect(convert.phase == .idle)
            await deaf.letGo(2)
            try await ended(convert)
            #expect(binned.map(\.lastPathComponent) == ["a.jpg"])
            // Unless something was left where it was saved: said once.
            #expect(convert.files.map(\.lastPathComponent) == (binRefuses ? ["a.jpg"] : []))
            convert.panelOpened()
            convert.panelClosed()
            #expect(convert.phase == .idle && convert.files.isEmpty && convert.leftover == nil)
        }

        /// Beside other files a Bin that refuses is mentioned once, in the way of nothing.
        @Test func otherFilesDroppedMeanwhileStayInFront() async throws {
            defer { cleanUp() }
            binFails = true
            await deaf.hold(2)
            let convert = service()
            convert.stage(try pngs("a", "b"))
            convert.convert(to: .jpeg)
            try await deaf.reached(2)
            convert.stop()
            convert.dismiss()
            let other = try pngs("other")
            convert.stage(other)
            await deaf.letGo(2)
            try await ended(convert)
            #expect(convert.phase == .choosing && convert.files == other && convert.notice == convert.leftover)
            #expect(convert.leftover?.hasPrefix("Couldn't move “a.jpg” to the Bin.") == true)
            #expect(binned.map(\.lastPathComponent) == ["a.jpg"])
            convert.panelOpened()
            convert.panelClosed()
            #expect(convert.notice == nil && convert.files == other)
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.results.map(\.lastPathComponent) == ["other.jpg"])
        }

        @Test func aBinThatRefusesIsStillMentioned() async throws {
            defer { cleanUp() }
            binFails = true
            await deaf.hold(2)
            let convert = service()
            convert.stage(try pngs("a", "b"))
            convert.convert(to: .jpeg)
            try await deaf.reached(2)
            convert.stop()
            await deaf.letGo(2)
            try await ended(convert)
            #expect(convert.phase == .failed("Couldn't move the new file to the Bin; it's where it was saved."))
        }

        /// Two at once would take twice the memory.
        @Test func oneSmallerPDFAtATime() async throws {
            defer { cleanUp() }
            await deaf.hold(1)
            let page = try #require(PDFPage(image: NSImage(size: NSSize(width: 50, height: 50), flipped: false) { _ in true }))
            let document = PDFDocument()
            document.insert(page, at: 0)
            let pdf = folder.appendingPathComponent("a.pdf")
            #expect(document.write(to: pdf))
            let convert = service()
            convert.stage([pdf])
            convert.convert(to: .smallerPDF)
            try await deaf.reached(1)
            convert.stop()
            // Stopped while it waits for the first: that never starts.
            convert.convert(to: .smallerPDF)
            convert.stop()
            convert.convert(to: .smallerPDF)
            #expect(convert.isConverting)
            try await Task.sleep(for: .milliseconds(50))
            #expect(await deaf.turns.count == 1)
            await deaf.letGo(1)
            await convert.job?.value
            #expect(convert.phase == .finished)
            #expect(await deaf.turns.count == 2)
            #expect(await deaf.mostAtOnce == 1)
            #expect(saved == ["a.pdf"] && binned.isEmpty && !convert.isWorking)
        }
    }
}
