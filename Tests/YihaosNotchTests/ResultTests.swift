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
        /// The service may ask for these after the test has gone.
        private final class Time {
            var binned: [URL] = []
            var now = Date(timeIntervalSince1970: 1_800_000_000)
        }
        private let time = Time()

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

        /// Looks at a result, once let.
        private final class Looks: @unchecked Sendable {
            private let lock = NSLock()
            private var gate: Gate?
            func hold(_ gate: Gate?) { lock.withLock { self.gate = gate } }
            /// Sees what's there first, or only once it's let go.
            var seesFirst = true
            func look(at output: ConvertOutput) async -> ConvertOutput.Changes {
                let gate = lock.withLock { self.gate }
                if !seesFirst { await gate?.pass() }
                let changes = await ConvertOutput.look(at: output)
                if seesFirst { await gate?.pass() }
                return changes
            }
        }
        private let looks = Looks()

        private func service() -> ConvertService {
            ConvertService(settings: settings, recycle: { @MainActor [time] in time.binned += $0 }, sizer: { _ in 1 },
                           looker: { [looks] in await looks.look(at: $0) }, now: { [time] in time.now })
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
            #expect(convert.output?.changesText?.contains("in2.jpg was replaced or saved again by another app since, so it's left out.") == true)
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

        private func replace(_ url: URL) async throws {
            try FileManager.default.removeItem(at: url)
            try await Task.sleep(for: .milliseconds(20))
            try Data("someone else's".utf8).write(to: url)
        }

        /// Whatever is dragged goes into a message or an upload: never a folder with something in
        /// it that wasn't made here, however often it's tried, right away or from the tray.
        @Test(arguments: [false, true]) func aFolderWithSomeoneElsesFileIsntHandedOver(fromTray: Bool) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(6))
            let batch = try #require(convert.results.first)
            if fromTray {
                convert.panelClosed()
                convert.panelOpened()
                convert.showLast(true)
            }
            var output: ConvertOutput? { fromTray ? convert.last : convert.output }
            let id = try #require(output?.id)
            let extra = batch.appendingPathComponent("private.txt")
            try Data("mine".utf8).write(to: extra)
            for _ in 1...3 { #expect(await convert.filesToDrag(id).isEmpty) }
            #expect(output?.dragLabel == nil && output?.available == [] && output?.there == [batch])
            #expect(output?.changesText
                == "“Converted to JPEG” now has files that weren't made here. Drag what you need from Finder.")
            // Taken out again: the next look finds it as it was.
            try FileManager.default.removeItem(at: extra)
            _ = await convert.filesToDrag(id)
            #expect(await convert.filesToDrag(id) == [batch])
            #expect(output?.changesText == nil && output?.dragLabel == "Drag folder")
            try await replace(batch.appendingPathComponent("in3.jpg"))
            for _ in 1...3 { #expect(await convert.filesToDrag(id).isEmpty) }
            #expect(output?.changes.inside[batch]?.replaced == ["in3.jpg"])
        }

        /// One missing file for another is as many as before, but not what was said.
        @Test func whatsMissingGoesByNameNotByCount() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(6))
            let batch = try #require(convert.results.first)
            let one = batch.appendingPathComponent("in1.jpg"), two = batch.appendingPathComponent("in2.jpg")
            let aside = folder.appendingPathComponent("aside.jpg")
            try FileManager.default.moveItem(at: one, to: aside)
            #expect(try await dragged(convert).isEmpty)
            try FileManager.default.moveItem(at: aside, to: one)
            try FileManager.default.removeItem(at: two)
            #expect(try await dragged(convert).isEmpty)
            #expect(convert.output?.changes.inside[batch]?.missing == ["in2.jpg"])
            #expect(try await dragged(convert).count == 1)
        }

        /// Files made in one go have dates as close as an edited file's, or the very same: the
        /// number alone gives another one away, and the rest can still be taken.
        @Test(arguments: [0, 100_000]) func aFileMadeAtTheSameMomentIsntPassedOff(nanoseconds: Int) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(3))
            let made = convert.results
            let writing = try FileHandle(forWritingTo: made[1])
            try writing.write(contentsOf: Data("edited".utf8))
            try writing.close()
            #expect(try await dragged(convert).map(\.lastPathComponent) == ["in1.jpg", "in2.jpg", "in3.jpg"])
            try swap(made[1], nanoseconds: nanoseconds)
            #expect(try await dragged(convert).isEmpty)
            #expect(convert.output?.changes == .init(replaced: [made[1]]))
            #expect(convert.output?.changesText == "in2.jpg was replaced or saved again by another app since, so it's left out.")
            for _ in 1...2 { #expect(try await dragged(convert).map(\.lastPathComponent) == ["in1.jpg", "in3.jpg"]) }
            #expect(await convert.filesToShow(try #require(convert.output)) == [made[0], made[2]])
            try swap(made[0], nanoseconds: nanoseconds)
            #expect(try await dragged(convert).isEmpty)
            #expect(try await dragged(convert).map(\.lastPathComponent) == ["in3.jpg"])
            #expect(convert.output?.dragLabel == "Drag the other one")
            // Nor are they put in the Bin.
            convert.undo()
            #expect(try await eventually { !self.time.binned.isEmpty })
            #expect(time.binned == [made[2]])
        }

        @Test(arguments: [0, 100_000]) func aSingleResultSwappedIsntPassedOff(nanoseconds: Int) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let made = try #require(convert.results.first)
            #expect(try await dragged(convert).count == 1)
            try swap(made, nanoseconds: nanoseconds)
            // From the tray as well.
            convert.panelClosed()
            convert.panelOpened()
            convert.showLast(true)
            let id = try #require(convert.last?.id)
            for _ in 1...3 { #expect(await convert.filesToDrag(id).isEmpty) }
            #expect(convert.last?.changes.replaced == [made] && convert.last?.dragLabel == nil)
            // Gone altogether, there's nothing to point at.
            try FileManager.default.removeItem(at: made)
            #expect(await convert.filesToShow(try #require(convert.last)).isEmpty)
            #expect(convert.last?.toShow == [])
        }

        /// As an app saves that writes a new file and gives it the old one's date.
        @Test func aResultSavedAgainByAnAppIsLeftOut() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let made = try #require(convert.results.first)
            let new = folder.appendingPathComponent("new.jpg")
            try Data("edited".utf8).write(to: new)
            _ = try FileManager.default.replaceItemAt(made, withItemAt: new)
            for _ in 1...2 { #expect(try await dragged(convert).isEmpty) }
            // It's pointed at where it is, as it may well be the user's own work.
            let output = try #require(convert.output)
            #expect(output.toShow == [made] && output.available.isEmpty)
            #expect(await convert.filesToShow(output) == [made])
            #expect(convert.output?.changesText == "in1.jpg was replaced or saved again by another app since, so it can't be dragged from here.")
        }

        @Test(arguments: [0, 100_000]) func aFolderWithASwappedFileIsntHandedOver(nanoseconds: Int) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(6))
            let batch = try #require(convert.results.first)
            #expect(try await dragged(convert).count == 1)
            try swap(batch.appendingPathComponent("in3.jpg"), nanoseconds: nanoseconds)
            for _ in 1...3 { #expect(try await dragged(convert).isEmpty) }
            #expect(convert.output?.changes == .init(inside: [batch: .init(replaced: ["in3.jpg"])]))
            #expect(convert.output?.changesText == "“Converted to JPEG” now has files that were replaced or saved again by another app since. "
                + "Drag what you need from Finder.")
            // It's still the folder that was saved.
            #expect(convert.output?.there == [batch])
        }

        private func swap(_ url: URL, nanoseconds: Int) throws { try swapForAnother(url, nanoseconds: nanoseconds) }

        /// Another file took a result's place right as it was saved, before the app had noted
        /// which one is its own: that one is neither offered nor put in the Bin.
        @Test(arguments: [0, 100_000, 20_000_000], [2, 6])
        func whatTookItsPlaceAsItWasSavedStays(nanoseconds: Int, count: Int) async throws {
            defer { cleanUp() }
            let convert = ConvertService(settings: settings, recycle: { @MainActor [time] in time.binned += $0 }, sizer: { _ in 1 },
                                         placer: { made, original, destination, folder in
                let placed = try ConvertService.livePlacer(made, original, destination, folder)
                let first = placed.url.lastPathComponent == "in1.jpg" ? placed.url : placed.url.appendingPathComponent("in1.jpg")
                if FileManager.default.fileExists(atPath: first.path) { try swapForAnother(first, nanoseconds: nanoseconds) }
                return placed
            })
            convert.panelOpened()
            convert.stage(try pictures(count))
            convert.convert(to: .jpeg)
            await convert.job?.value
            let made = convert.results, id = try #require(convert.output?.id)
            // Said first, however it's found.
            _ = await convert.filesToDrag(id)
            for _ in 1...2 { #expect(await convert.filesToDrag(id) == (count == 2 ? [made[1]] : [])) }
            #expect(convert.output?.changesText == (count == 2
                ? "in1.jpg may have been replaced as it was saved, so it's left out."
                : "“Converted to JPEG” now has files that weren't made here. Drag what you need from Finder."))
            convert.undo()
            #expect(try await eventually { !self.time.binned.isEmpty })
            #expect(Set(time.binned.map(\.lastPathComponent)) == Set((2...count).map { "in\($0).jpg" }))
            let first = count == 2 ? made[0] : made[0].appendingPathComponent("in1.jpg")
            #expect(try String(contentsOf: first, encoding: .utf8) == "someone else's")
        }

        // MARK: Copy text

        private func clipboard() -> NSPasteboard {
            let pasteboard = NSPasteboard.withUniqueName()
            pasteboard.clearContents()
            pasteboard.setString("before", forType: .string)
            return pasteboard
        }

        @Test func copyingTakesOnlyTheTextThatWasMade() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let made = try #require(convert.results.first), id = try #require(convert.output?.id)
            let pasteboard = clipboard()
            defer { pasteboard.releaseGlobally() }
            #expect(await convert.copyText(id, to: pasteboard, read: { _ in nil }) == false)
            #expect(pasteboard.string(forType: .string) == "before")
            #expect(await convert.copyText(id, to: pasteboard, read: { _ in "made" }) == true)
            #expect(pasteboard.string(forType: .string) == "made")
            // Replaced since the button was drawn.
            try await replace(made)
            #expect(await convert.copyText(id, to: pasteboard) == nil)
            #expect(pasteboard.string(forType: .string) == "made")
            #expect(convert.output?.changesText == "in1.jpg was replaced or saved again by another app since, so it can't be dragged from here.")
        }

        enum Interruption: CaseIterable { case replaced, undone, dismissed, another, panelClosed, copiedElsewhere }

        @Test(arguments: Interruption.allCases)
        func aSlowReadCopiesNothingOnceThingsHaveChanged(_ what: Interruption) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let made = try #require(convert.results.first), id = try #require(convert.output?.id)
            let other = try picture("other.png")
            let pasteboard = clipboard()
            defer { pasteboard.releaseGlobally() }
            let gate = Gate()
            let copy = Task { await convert.copyText(id, to: pasteboard, read: { _ in await gate.pass(); return "late" }) }
            await gate.reached()
            var expected = "before"
            switch what {
            case .replaced: try await replace(made)
            case .undone: convert.undo()
            case .dismissed: convert.dismiss()
            case .panelClosed: convert.panelClosed()
            case .another:
                convert.stage([other])
                convert.convert(to: .jpeg)
                await convert.job?.value
            case .copiedElsewhere:
                pasteboard.clearContents()
                expected = "newer"
                pasteboard.setString(expected, forType: .string)
            }
            gate.open()
            #expect(await copy.value == nil)
            #expect(pasteboard.string(forType: .string) == expected)
        }

        /// Before the click, or while the text is being read.
        @Test(arguments: [0, 100_000], [false, true])
        func copyingNeverTakesAFileMadeAtTheSameMoment(nanoseconds: Int, whileReading: Bool) async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let made = try #require(convert.results.first), id = try #require(convert.output?.id)
            // Looked at already, so that only what's found next can stop it.
            #expect(await convert.filesToDrag(id) == [made])
            let pasteboard = clipboard()
            defer { pasteboard.releaseGlobally() }
            let copies = pasteboard.changeCount
            if !whileReading { try swap(made, nanoseconds: nanoseconds) }
            let gate = Gate()
            let copy = Task {
                await convert.copyText(id, to: pasteboard, read: { file in
                    await gate.pass()
                    return await ConvertService.text(of: file)
                })
            }
            if whileReading {
                await gate.reached()
                try swap(made, nanoseconds: nanoseconds)
            }
            gate.open()
            #expect(await copy.value == nil)
            #expect(pasteboard.changeCount == copies && pasteboard.string(forType: .string) == "before")
            #expect(convert.output?.changes.replaced == [made])
        }

        /// Something else was copied while the file was still being looked for.
        @Test func aSlowFirstLookLeavesANewerCopyAlone() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let id = try #require(convert.output?.id)
            _ = await convert.filesToDrag(id)
            let pasteboard = clipboard()
            defer { pasteboard.releaseGlobally() }
            let gate = Gate()
            looks.seesFirst = false
            looks.hold(gate)
            let copy = Task { await convert.copyText(id, to: pasteboard, read: { _ in "late" }) }
            await gate.reached()
            pasteboard.clearContents()
            pasteboard.setString("newer", forType: .string)
            looks.hold(nil)
            gate.open()
            #expect(await copy.value == nil)
            #expect(pasteboard.string(forType: .string) == "newer")
        }

        /// A look that began before a file was replaced ends after one that saw it.
        @Test func aLateLookDoesntTakeBackWhatWasFound() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            let made = try #require(convert.results.first), id = try #require(convert.output?.id)
            _ = await convert.filesToDrag(id)
            let gate = Gate()
            looks.hold(gate)
            let early = Task { await convert.filesToDrag(id) }
            await gate.reached()
            looks.hold(nil)
            try await replace(made)
            #expect(await convert.filesToDrag(id).isEmpty)
            gate.open()
            #expect(await early.value.isEmpty)
            #expect(convert.output?.changes.replaced == [made])
        }

        /// Looked at as it's clicked, not as it was when the panel last did.
        @Test func finderShowsOnlyWhatIsStillThere() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(2))
            let made = convert.results, output = try #require(convert.output)
            #expect(await convert.filesToShow(output) == made)
            try await replace(made[0])
            #expect(await convert.filesToShow(output) == [made[1]])
            #expect(convert.output?.changes.replaced == [made[0]])
            // Dismissed meanwhile: it was still asked for.
            convert.dismiss()
            #expect(await convert.filesToShow(output) == [made[1]])
        }

        /// A slow look saw the file from before; a later one has seen that it was replaced.
        @Test func finderDoesntShowWhatALaterLookFoundReplaced() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(2))
            let made = convert.results[0], other = convert.results[1], output = try #require(convert.output)
            _ = await convert.filesToDrag(output.id)
            let gate = Gate()
            looks.hold(gate)
            let early = Task { await convert.filesToShow(output) }
            await gate.reached()
            looks.hold(nil)
            try await replace(made)
            #expect(await convert.filesToDrag(output.id).isEmpty)
            gate.open()
            #expect(await early.value == [other])
            #expect(convert.output?.changes.replaced == [made])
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

        // MARK: The last conversion

        private func names(_ output: ConvertOutput?) -> [String]? { output?.urls.map(\.lastPathComponent) }

        @Test func aResultStaysInTheTrayAfterItsBeenSeen() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(3))
            #expect(convert.last == nil)
            convert.panelClosed()
            #expect(convert.phase == .idle && convert.results.isEmpty)
            #expect(names(convert.last) == ["in1.jpg", "in2.jpg", "in3.jpg"])
            // Opened again: the usual cards, until the tray is clicked.
            time.now += 60
            convert.panelOpened()
            #expect(convert.phase == .idle && !convert.showingLast)
            convert.showLast(true)
            #expect(convert.showingLast)
            let last = try #require(convert.last)
            #expect(try received(await convert.filesToDrag(last.id)).count == 3)
            convert.panelClosed()
            #expect(!convert.showingLast && convert.last != nil)
            // Undo went with the result's own view.
            #expect(time.binned.isEmpty)
            convert.dismissLast()
            #expect(convert.last == nil)
        }

        /// Going by the date, so five minutes asleep are five minutes.
        @Test func itGoesFiveMinutesAfterItWasSeen() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            convert.panelClosed()
            time.now += 299
            convert.panelOpened()
            #expect(convert.last != nil)
            // Never while it's being looked at or dragged.
            convert.showLast(true)
            time.now += 60
            convert.panelOpened()
            #expect(convert.showingLast)
            convert.panelClosed()
            #expect(convert.last == nil)
        }

        /// Made while the panel was closed: shown when it opens, and the five minutes start then.
        @Test func anUnseenResultIsShownFirst() async throws {
            defer { cleanUp() }
            let convert = service()
            convert.stage(try pictures(1))
            convert.convert(to: .jpeg)
            await convert.job?.value
            convert.panelClosed()
            time.now += 3600
            convert.panelOpened()
            #expect(convert.phase == .finished && convert.last == nil)
            convert.panelClosed()
            time.now += 200
            convert.panelOpened()
            #expect(convert.last != nil)
        }

        /// Files dropped over a result hold only themselves, and it's still in the tray.
        @Test func newFilesNeverPickUpTheLastOnes() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(2))
            let made = convert.results
            let next = try picture("next.png"), bad = try broken("bad.png")
            convert.stage([next])
            #expect(convert.files == [next] && names(convert.last) == ["in1.jpg", "in2.jpg"])
            convert.showLast(true)
            convert.stage([try picture("another.png")])
            #expect(!convert.showingLast && convert.files.count == 2)
            #expect(Set(convert.files).isDisjoint(with: made))
            convert.dismiss()
            #expect(convert.phase == .idle && convert.last != nil)
            // One that fails doesn't take its place; one that works does, for good.
            convert.stage([bad])
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(names(convert.last) == ["in1.jpg", "in2.jpg"])
            convert.dismiss()
            convert.stage([next])
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished && convert.last == nil)
            convert.undo()
            #expect(convert.last == nil && convert.files == [next])
        }

        @Test func closingAResultWithItsButtonIsForGood() async throws {
            defer { cleanUp() }
            let convert = try await convert(try pictures(1))
            convert.dismiss()
            #expect(convert.phase == .idle && convert.last == nil)
        }

        @Test func aPartialResultStaysWhileTheRestIsTriedAgain() async throws {
            defer { cleanUp() }
            let good = try picture("good.png"), bad = try broken("bad.png")
            let convert = try await convert([good, bad])
            convert.retryUnconverted()
            #expect(convert.files == [bad])
            #expect(names(convert.last) == ["good.jpg"])
            #expect(convert.last?.report.title == "1 of 2 converted")
            // The camera or timer opening keeps both.
            convert.makeWay()
            #expect(convert.files == [bad] && convert.last != nil)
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
