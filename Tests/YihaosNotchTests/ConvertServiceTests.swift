import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// What the finished panel says under the result.
struct ConvertSummaryTests {
    private func outcome(_ made: Int, failures: [ConvertError] = [], notes: [ConvertNote] = [],
                         fallback: [String] = []) -> ConvertService.Outcome {
        var outcome = ConvertService.Outcome()
        outcome.converted = made
        outcome.failures = failures
        outcome.failedInputs = failures.indices.map { URL(fileURLWithPath: "/tmp/\($0)") }
        outcome.warnings = notes.enumerated().map { .init(file: made > 1 ? "\($0.offset).mkv" : nil, note: $0.element) }
        outcome.notes = fallback
        return outcome
    }

    private let silent = ConvertNote(kind: .noSound, text: "No sound: its DTS audio can't be converted.")
    private let scanned = ConvertNote(kind: .readFromPictures, text: TextReading.reminder)

    private func title(_ outcome: ConvertService.Outcome, _ target: ConvertTarget) -> (String, Bool) {
        let report = ConvertReport(outcome, target: target, place: "to Downloads")
        return (report.title, report.needsLook)
    }

    @Test func theTitleSaysHowItWent() {
        #expect(title(outcome(3), .jpeg) == ("3 JPEGs saved", false))
        #expect(title(outcome(1), .pdf) == ("PDF saved", false))
        #expect(title(outcome(1), .cutout) == ("Cut-out saved", false))
        #expect(title(outcome(2, failures: [.failed("c.png")]), .jpeg) == ("2 of 3 converted", true))
        #expect(title(outcome(1, notes: [silent]), .mp4) == ("Video saved without audio", true))
        #expect(title(outcome(3, notes: [silent]), .mp4) == ("3 videos saved, 1 without audio", true))
        #expect(title(outcome(1, fallback: ["The folder is gone."]), .jpeg) == ("Saved to Downloads", true))
        // A scan's words always come from pictures: worth saying, but nothing went wrong.
        #expect(title(outcome(1, notes: [scanned]), .text) == ("Text file saved", false))
        // Nor when hidden sheets stay behind.
        let hidden = ConvertNote(kind: .leftOut, text: "1 hidden sheet was left out.")
        #expect(title(outcome(1, notes: [hidden]), .csv) == ("CSV file saved", false))
        var pages = outcome(1)
        pages.madeFolders = 1
        #expect(title(pages, .png) == ("Folder of PNGs saved", false))
    }

    /// What's missing leads, whatever else happened, and nothing else is lost.
    @Test func everyMaterialLineIsKeptMostImportantFirst() {
        let all = outcome(2, failures: [.failed("c.mov"), .tooLarge("d.mov")], notes: [silent],
                          fallback: ["Your chosen folder couldn't be saved to."])
        let report = ConvertReport(all, target: .mp4, place: "to Downloads")
        #expect(report.title == "2 of 4 converted")
        #expect(report.needsLook)
        #expect(report.details == [
            "Couldn't convert c.mov.",
            "d.mov is too large to convert here. They're still held.",
            "0.mkv – No sound: its DTS audio can't be converted.",
            "Your chosen folder couldn't be saved to.",
        ])
        #expect(ConvertReport(outcome(1), target: .mp4, place: "").details.isEmpty)
    }

    /// The closed notch goes by the same thing as the panel.
    @MainActor @Test func theClosedNotchSaysTheSame() {
        #expect(CompactActivityView.convertedText(count: 3, total: 3) == "3 done")
        #expect(CompactActivityView.convertedText(count: 2, total: 3, needsLook: true) == "2 of 3")
        #expect(CompactActivityView.convertedText(count: 1, total: 1, needsLook: true) == "Check")
        #expect(CompactActivityView.convertedText(count: 0, total: 1, needsLook: true) == "Failed")
    }

    @Test func saysWhereResultsActuallyWent() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let downloads = url("/Users/me/Downloads")
        func said(_ results: [String], _ sources: [String]) -> String {
            ConvertService.savedDescription(of: results.map(url), from: sources.map(url), downloads: downloads)
        }
        #expect(said(["/Users/me/Downloads/a.jpg"], ["/Users/me/Desktop/a.png"]) == "to Downloads")
        #expect(said(["/Users/me/Desktop/a.jpg"], ["/Users/me/Desktop/a.png"]) == "next to the original")
        // One PDF of files from two folders is beside only one of them.
        #expect(said(["/A/a 2.pdf"], ["/A/a.pdf", "/B/b.pdf"]) == "to A")
        #expect(said(["/A/a 2.pdf"], ["/A/a.pdf", "/A/b.pdf"]) == "next to the originals")
        #expect(said(["/Users/me/Exports/a.jpg"], ["/Users/me/Desktop/a.png"]) == "to Exports")
        // A batch beside originals in two folders, and one that partly fell back.
        #expect(said(["/A/a.jpg", "/B/b.jpg"], ["/A/a.png", "/B/b.png"]) == "next to the originals")
        #expect(said(["/A/a.jpg", "/Users/me/Downloads/b.jpg"], ["/A/a.png", "/B/b.png"]) == "to 2 folders")
        // A big batch: the folder holding them.
        #expect(said(["/Users/me/Downloads/Converted to JPEG"], ["/A/a.png", "/A/b.png"]) == "to Downloads")
    }
}

extension ConvertServiceSuites {
    /// The service as the panel drives it, with a fake Bin. Converts PNGs to JPEG into a
    /// temporary folder (the settings are put back afterwards).
    @MainActor
    @Suite(.serialized)
    final class ConvertServiceTests {
        private let folder: URL
        private let out: URL
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)
        private var binned: [[URL]] = []
        private var binFails = false
        /// The fake Bin takes its time while this is set.
        private var binPaused = false
        private var relaunches = 0

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("ConvertService-\(UUID().uuidString)")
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

        /// Sizes come from `sizer` when given.
        private func service(sizer: ConvertService.Sizer? = nil) -> ConvertService {
            let recycle: ConvertService.Recycler = { @MainActor [unowned self] urls in
                binned.append(urls)
                while binPaused { try await Task.sleep(for: .milliseconds(5)) }
                if binFails { throw CocoaError(.fileWriteNoPermission) }
            }
            if let sizer { return ConvertService(settings: settings, recycle: recycle, sizer: sizer) }
            return ConvertService(settings: settings, recycle: recycle)
        }

        /// Waits at `gate` for files named "slow…", saying 111 bytes; 222 for others.
        private func slowSizer(_ gate: Gate) -> ConvertService.Sizer {
            { urls in
                guard urls.contains(where: { $0.lastPathComponent.hasPrefix("slow") }) else { return 222 }
                await gate.arrive()
                await gate.opened()
                return 111
            }
        }

        @Test func anOldSizeNeverReachesANewerDrop() async throws {
            defer { cleanUp() }
            let slow = folder.appendingPathComponent("slow.png")
            let fast = folder.appendingPathComponent("fast.png")
            try writePNG(slow)
            try writePNG(fast)
            let gate = Gate()
            let convert = service(sizer: slowSizer(gate))
            convert.stage([slow])
            #expect(convert.phase == .choosing)
            #expect(convert.filesSize == nil)
            try await gate.arrived()
            convert.stage([fast])
            convert.remove(slow)
            #expect(convert.files == [fast])
            _ = try await eventually { convert.filesSize != nil }
            #expect(convert.filesSize == 222)
            // The old one's answer, late.
            await gate.open()
            try await Task.sleep(for: .milliseconds(100))
            #expect(convert.filesSize == 222)
        }

        @Test func theDropCanBeDismissedWhileItsSizeIsWorkedOut() async throws {
            defer { cleanUp() }
            let slow = folder.appendingPathComponent("slow.png")
            try writePNG(slow)
            let gate = Gate()
            let convert = service(sizer: slowSizer(gate))
            convert.stage([slow])
            try await gate.arrived()
            convert.dismiss()
            #expect(convert.phase == .idle)
            await gate.open()
            try await Task.sleep(for: .milliseconds(100))
            #expect(convert.filesSize == nil)
        }

        @Test func sizesAddUpFoldersInOnePass() async throws {
            defer { cleanUp() }
            let package = folder.appendingPathComponent("Deck.key", isDirectory: true)
            try FileManager.default.createDirectory(at: package.appendingPathComponent("Data"), withIntermediateDirectories: true)
            try Data(count: 1000).write(to: package.appendingPathComponent("Index.zip"))
            try Data(count: 500).write(to: package.appendingPathComponent("Data/a.png"))
            let file = folder.appendingPathComponent("b.txt")
            try Data(count: 24).write(to: file)
            #expect(await ConvertService.measure([package, file]) == 1524)
        }

        private func pngs(_ count: Int) throws -> [URL] {
            try (1...count).map { index in
                let url = folder.appendingPathComponent("in\(index).png")
                try writePNG(url)
                return url
            }
        }

        private func converted(_ count: Int) async throws -> ConvertService {
            let convert = service()
            convert.stage(try pngs(count))
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished)
            return convert
        }

        private func waitForBin() async throws {
            #expect(try await eventually { !binned.isEmpty })
        }

        @Test func undoBinsWhatItMadeButNotWhatReplacedIt() async throws {
            defer { cleanUp() }
            let convert = try await converted(2)
            let results = convert.results
            #expect(results.count == 2)
            try FileManager.default.removeItem(at: results[0])
            try Data("mine".utf8).write(to: results[0])
            convert.undo()
            try await waitForBin()
            #expect(binned == [[results[1]]])
            #expect(convert.phase == .choosing)
        }

        @Test func undoLeavesWhatWasPutInTheBatchFolder() async throws {
            defer { cleanUp() }
            let convert = try await converted(ConvertService.looseLimit + 1)
            let batch = try #require(convert.results.first)
            try Data("mine".utf8).write(to: batch.appendingPathComponent("notes.txt"))
            convert.undo()
            try await waitForBin()
            let names = try #require(binned.first).map(\.lastPathComponent)
            #expect(names.count == ConvertService.looseLimit + 1)
            #expect(names.allSatisfy { $0.hasSuffix(".jpg") })
        }

        private actor Binned {
            private(set) var urls: [URL] = []
            private(set) var onMain = false
            func add(_ more: [URL], onMain: Bool) {
                urls += more
                self.onMain = self.onMain || onMain
            }
        }

        /// Looking through a folder of thousands takes a while, so neither that nor the move
        /// right after it holds up the panel.
        @Test func undoLooksAndMovesOffTheMainThread() async throws {
            defer { cleanUp() }
            let binned = Binned()
            let convert = ConvertService(settings: settings, recycle: { urls in
                let onMain = pthread_main_np() != 0
                await binned.add(urls, onMain: onMain)
            })
            convert.stage(try pngs(ConvertService.looseLimit + 1))
            convert.convert(to: .jpeg)
            await convert.job?.value
            let made = convert.results
            convert.undo()
            // Until it's done: an update's restart waits for it.
            #expect(convert.isWorking && convert.phase == .choosing)
            #expect(try await eventually { !convert.isWorking })
            #expect(await binned.urls == made)
            #expect(await !binned.onMain)
        }

        /// What can have happened to a saved folder by the time Undo looks.
        enum Change: CaseIterable { case savedOver, added, linked, emptied, locked, swapped }

        /// Whatever happens after Undo is clicked, up to the look right before the move, still
        /// keeps what isn't as it was saved out of the Bin.
        @Test(arguments: Change.allCases)
        func undoLeavesWhatChangedAsItWasClicked(_ change: Change) async throws {
            defer { cleanUp() }
            let convert = try await converted(ConvertService.looseLimit + 1)
            let batch = try #require(convert.results.first), files = FileManager.default
            let first = batch.appendingPathComponent("in1.jpg"), aside = folder.appendingPathComponent("aside")
            convert.undo()
            switch change {
            case .savedOver:
                try Data("mine".utf8).write(to: first, options: .atomic)
            case .added:
                try Data("mine".utf8).write(to: batch.appendingPathComponent("notes.txt"))
            case .linked:
                try files.moveItem(at: first, to: aside)
                try files.createSymbolicLink(at: first, withDestinationURL: aside)
            case .emptied:
                try files.removeItem(at: first)
            case .locked:
                try files.setAttributes([.posixPermissions: 0], ofItemAtPath: batch.path)
            case .swapped:
                try files.moveItem(at: batch, to: aside)
                try files.createDirectory(at: batch, withIntermediateDirectories: true)
                try Data("mine".utf8).write(to: first)
            }
            #expect(try await eventually { !convert.isWorking })
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: batch.path)
            let gone = Set(binned.joined().map(\.lastPathComponent))
            #expect(!gone.contains(batch.lastPathComponent))
            switch change {
            case .added: #expect(gone.count == ConvertService.looseLimit + 1 && !gone.contains("notes.txt"))
            case .savedOver, .linked, .emptied: #expect(gone.count == ConvertService.looseLimit && !gone.contains("in1.jpg"))
            case .locked, .swapped: #expect(gone.isEmpty)
            }
        }

        /// The formats are back at once, so the same files can be on their way again before
        /// what was undone has gone.
        @Test func convertingAgainRightAfterUndoKeepsTheNewFiles() async throws {
            defer { cleanUp() }
            let convert = try await converted(2)
            let old = convert.results
            binPaused = true
            convert.undo()
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished)
            // Too late to say anything about the ones before.
            binFails = true
            binPaused = false
            #expect(try await eventually { !convert.isWorking })
            #expect(binned == [old])
            #expect(convert.phase == .finished && Set(convert.results).isDisjoint(with: old))
            #expect(convert.results.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        }

        @Test func aFailureOutOfSightWaitsThroughSleep() async throws {
            defer { cleanUp() }
            let broken = folder.appendingPathComponent("broken.png")
            try Data("not a picture".utf8).write(to: broken)
            let convert = service()
            convert.panelOpened()
            convert.stage([broken])
            let targets = convert.targets
            convert.convert(to: .jpeg)
            convert.panelClosed()
            await convert.job?.value
            guard case .failed = convert.phase else {
                Issue.record("expected a failure, got \(convert.phase)")
                return
            }
            #expect(convert.unseen)
            // The Mac sleeps: the panel is closed again.
            convert.panelClosed()
            #expect(convert.phase.isFailed)
            #expect(convert.targets == targets && convert.files == [broken])
            // Shown, then closed: the message goes, and the file is still held.
            convert.panelOpened()
            #expect(!convert.unseen)
            #expect(convert.phase.isFailed)
            convert.panelClosed()
            #expect(convert.phase == .choosing)
            #expect(convert.files == [broken])
        }

        @Test func theLabelFollowsTheFilesNotASettingChangedMidway() async throws {
            defer { cleanUp() }
            let convert = service()
            convert.stage(try pngs(2))
            convert.convert(to: .jpeg)
            // Changed while it converts: this job still saves where it started to.
            settings.convertSaveLocation = .downloads
            await convert.job?.value
            #expect(convert.results.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == out.standardizedFileURL })
            #expect(convert.output?.place == "to out")
        }

        /// Holds the measuring of what a conversion made until let go, so Stop can be
        /// pressed then.
        private actor Gate {
            private(set) var reached = false
            private(set) var isOpen = false
            func arrive() { reached = true }
            func open() { isOpen = true }
            /// Waits until something has arrived, though not for ever.
            func arrived() async throws {
                try #require(await eventually { reached }, "nothing reached the gate")
            }
            /// Waits until it's open, though not for ever, also in a task that's been cancelled:
            /// measuring goes on when it's stopped. In a task of its own, as a cancelled one
            /// can't sleep, and would keep a processor busy asking.
            nonisolated func opened() async {
                let isOpen = await Task.detached { try? await self.waited() }.value
                if isOpen != true { Issue.record("the gate was never opened") }
            }
            private func waited() async throws -> Bool { try await eventually { isOpen } }
        }

        /// A sizer that waits at `gate` for anything in the output folder.
        private func gated(_ gate: Gate) -> ConvertService.Sizer {
            let out = out.standardizedFileURL
            return { urls in
                guard urls.contains(where: { $0.deletingLastPathComponent().standardizedFileURL == out }) else { return 1 }
                await gate.arrive()
                await gate.opened()
                return 1
            }
        }

        @Test func stopWhileTheResultsAreMeasuredStillStops() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let convert = service(sizer: gated(gate))
            convert.panelOpened()
            convert.stage(try pngs(2))
            convert.convert(to: .jpeg)
            try await gate.arrived()
            let made = [out.appendingPathComponent("in1.jpg"), out.appendingPathComponent("in2.jpg")]
            // Meanwhile one was saved over: that one is the user's now.
            try FileManager.default.removeItem(at: made[0])
            try Data("mine".utf8).write(to: made[0])
            convert.stop()
            await gate.open()
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.results.isEmpty)
            try await waitForBin()
            #expect(binned == [made[1]].map { [$0] })
            #expect(FileManager.default.fileExists(atPath: made[0].path))
        }

        @Test func stopWhileABatchFolderIsMeasuredBinsTheFolder() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let convert = service(sizer: gated(gate))
            convert.panelOpened()
            convert.stage(try pngs(ConvertService.looseLimit + 1))
            convert.convert(to: .jpeg)
            try await gate.arrived()
            convert.stop()
            await gate.open()
            await convert.job?.value
            #expect(convert.phase == .choosing)
            try await waitForBin()
            let binnedNow = try #require(binned.first)
            #expect(binnedNow.count == 1)
            #expect(binnedNow.first?.deletingLastPathComponent().standardizedFileURL == out.standardizedFileURL)
        }

        /// Stop while macOS holds on to an export: nothing asks how far it is any more, the next
        /// conversion hears nothing of it, and it still counts as working until it ends.
        @Test func aStoppedExportThatWontEndIsntAskedAnyMore() async throws {
            defer { cleanUp() }
            let gate = Gate(), asked = Mutex(0), told = Mutex(0)
            let convert = ConvertService(settings: settings, recycle: { _ in }, converter: { file, target, options, folder, progress in
                guard target == .jpeg else { return try await Converters.convert(file, to: target, options: options, into: folder, progress: progress) }
                try await Converters.reporting({ told.withLock { $0 += 1 }; progress($0) }, of: { asked.withLock { $0 += 1 }; return 0.7 }) {
                    // Not in the task that's stopped, so it goes on.
                    await gate.opened()
                }
                try Task.checkCancellation()
                return try await Converters.convert(file, to: target, options: options, into: folder, progress: progress)
            })
            convert.panelOpened()
            convert.stage(try pngs(1))
            convert.convert(to: .jpeg)
            try await waitUntil { told.withLock { $0 } >= 2 }
            convert.stop()
            // One may have been on its way.
            try await Task.sleep(for: .milliseconds(50))
            let (askedAtStop, toldAtStop) = (asked.withLock { $0 }, told.withLock { $0 })
            #expect(convert.phase == .choosing && convert.isWorking)
            convert.convert(to: .heic)
            await convert.job?.value
            #expect(convert.results.count == 1)
            try await Task.sleep(for: .milliseconds(700))
            #expect(asked.withLock { $0 } == askedAtStop && told.withLock { $0 } == toldAtStop)
            #expect(convert.isWorking)

            await gate.open()
            try await waitUntil { !convert.isWorking }
            #expect(convert.results.count == 1)
            #expect(asked.withLock { $0 } == askedAtStop)
        }

        /// It ends with the work as well, done or failed.
        @Test func progressIsAskedOnlyWhileThereIsWork() async throws {
            defer { cleanUp() }
            let asked = [Noted<Double>(), Noted<Double>()]
            let works = zip(asked, [false, true]).map { asked, fails in
                Task {
                    try await Converters.reporting({ _ in }, of: { asked.add(0.5); return 0.5 }) {
                        try await Task.sleep(for: .milliseconds(400))
                        if fails { throw ConvertError.failed("film.mov") }
                    }
                }
            }
            let results = (await works[0].result, await works[1].result)
            #expect((try? results.0.get()) != nil && (try? results.1.get()) == nil)
            let atEnd = asked.map { $0.all.count }
            #expect(atEnd.allSatisfy { $0 >= 1 })
            try await Task.sleep(for: .milliseconds(600))
            #expect(asked.map { $0.all.count } == atEnd)
        }

        /// An updater whose install finishes at once and whose restart is counted, held
        /// by `convert` as the app holds it.
        private func updater(heldBy convert: ConvertService) -> UpdateService {
            let release = Release(version: AppVersion("99.0")!, notes: "", download: URL(string: "https://github.com/x.dmg")!,
                                  sha256: String(repeating: "ab", count: 32))
            let updates = UpdateService(installing: .init(
                obstacle: { nil }, install: { _ in nil },
                relaunch: { [unowned self] _ in
                    relaunches += 1
                    return true
                },
                recheck: .milliseconds(5)), offering: release)
            updates.holdsRestart = { convert.holdsRestart }
            return updates
        }

        private func waitUntil(_ condition: () -> Bool) async throws {
            #expect(try await eventually(condition))
        }

        /// Update installed mid-conversion, the app opened again, then Stop with the Bin
        /// slow to answer: one restart, once the cleanup is done.
        @Test func anUpdateRestartsOnceAfterAStopHasCleanedUp() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let convert = service(sizer: gated(gate))
            convert.panelOpened()
            convert.stage(try pngs(2))
            convert.convert(to: .jpeg)
            try await gate.arrived()
            let updates = updater(heldBy: convert)
            updates.install()
            try await waitUntil { updates.state == .waitingToRestart(AppVersion("99.0")!) }
            #expect(!updates.reopened())

            binPaused = true
            convert.stop()
            await gate.open()
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.isWorking)
            try await Task.sleep(for: .milliseconds(30))
            #expect(relaunches == 0)
            #expect(!updates.reopened())

            binPaused = false
            await updates.installTask?.value
            #expect(!convert.isWorking)
            #expect(binned.count == 1)
            #expect(relaunches == 1)
        }

        /// How something else can come to be where a conversion saved a file.
        enum Replacement: CaseIterable { case anotherFile, savedOver, writtenInto }

        /// Update installed, Stop once the files are saved, one of them replaced, the same files
        /// converted again, and only then the Bin: what's the user's stays, the second conversion
        /// has all of its own, and there's one restart, once everything has ended.
        @Test(arguments: Replacement.allCases, [false, true])
        func convertingAgainWhileAStopCleansUp(_ replacement: Replacement, binRefuses: Bool) async throws {
            defer { cleanUp() }
            let gate = Gate(), mine = Data("mine".utf8), files = FileManager.default
            let originals = try pngs(2), before = try originals.map { try Data(contentsOf: $0) }
            let convert = service(sizer: gated(gate))
            convert.panelOpened()
            convert.stage(originals)
            convert.convert(to: .jpeg)
            try await gate.arrived()
            let first = [out.appendingPathComponent("in1.jpg"), out.appendingPathComponent("in2.jpg")]
            let made = try Data(contentsOf: first[1])
            let updates = updater(heldBy: convert)
            updates.install()
            try await waitUntil { updates.state == .waitingToRestart(AppVersion("99.0")!) }
            #expect(updates.waitingFor == .conversion)

            binPaused = true
            convert.stop()
            try await waitUntil { updates.waitingFor == .cleanup }
            switch replacement {
            case .anotherFile:
                try files.removeItem(at: first[0])
                try mine.write(to: first[0])
            case .savedOver: try mine.write(to: first[0], options: .atomic)
            case .writtenInto: try mine.write(to: first[0])
            }
            convert.convert(to: .jpeg)
            let second = convert.job
            await gate.open()
            await second?.value
            try await waitForBin()
            #expect(convert.phase == .finished && convert.isWorking)
            let results = convert.results
            #expect(Set(results.map(\.lastPathComponent)) == ["in1 2.jpg", "in2 2.jpg"])
            try await Task.sleep(for: .milliseconds(30))
            #expect(relaunches == 0 && !updates.reopened() && updates.waitingFor == .cleanup)

            binFails = binRefuses
            binPaused = false
            if binRefuses {
                // Said beside the newer result, which stays in front, until the panel closes.
                try await waitUntil { updates.waitingFor == .message }
                #expect(convert.phase == .finished && convert.results == results && relaunches == 0)
                #expect(convert.leftover == "Couldn't move “in2.jpg” to the Bin. It was made by an earlier conversion, and is still where it was saved.")
                convert.panelClosed()
                #expect(convert.leftover == nil && convert.last?.urls == results)
            }
            await updates.installTask?.value
            #expect(!convert.isWorking && relaunches == 1 && updates.waitingFor == nil)
            #expect(binned == [[first[1]]])
            #expect(try Data(contentsOf: first[0]) == mine)
            #expect(try Data(contentsOf: first[1]) == made)
            if !binRefuses { #expect(convert.phase == .finished && convert.results == results && convert.leftover == nil) }
            #expect(try results.allSatisfy { try Data(contentsOf: $0).count > mine.count })
            #expect(try originals.map { try Data(contentsOf: $0) } == before)
        }

        /// An update restarts by itself after a clean success. What went wrong is read first, and
        /// files that couldn't be converted aren't lost: they're converted or taken out.
        @Test(arguments: [0, 1, 2]) func anUpdateWaitsForWhatWentWrong(bad: Int) async throws {
            defer { cleanUp() }
            var inputs = try pngs(2)
            for index in 0..<bad { try Data("no picture".utf8).write(to: inputs[index]) }
            let convert = service()
            convert.panelOpened()
            convert.stage(inputs)
            convert.convert(to: .jpeg)
            let updates = updater(heldBy: convert)
            updates.install()
            await convert.job?.value
            guard bad > 0 else {
                await updates.installTask?.value
                #expect(relaunches == 1 && convert.phase == .finished)
                return
            }
            try await waitUntil { updates.waitingFor == .failedFiles }
            #expect(bad == 2 ? convert.phase.isFailed : convert.unconverted == [inputs[0]])
            // Read, and the panel closed.
            convert.panelClosed()
            try await Task.sleep(for: .milliseconds(30))
            #expect(relaunches == 0 && convert.isHolding && convert.files == Array(inputs[..<bad]))
            #expect(!updates.reopened())
            if bad == 1 {
                convert.panelOpened()
                convert.remove(inputs[0])
            } else {
                // Mended, and converted after all.
                inputs = try pngs(2)
                convert.panelOpened()
                await convert.check?.value
                convert.acknowledge()
                convert.convert(to: .jpeg)
                await convert.job?.value
                #expect(convert.phase == .finished)
            }
            await updates.installTask?.value
            #expect(relaunches == 1)
        }

        /// What becomes of a file that couldn't be converted, with an update waiting. Each ends
        /// with one restart, and not before nothing is left to try again or to read.
        enum After: CaseIterable {
            case retryStoppedAtOnce, retryStoppedMidway, retryStoppedWithTheBinRefusing, retryFailsAgain, retryWorks
            case joinedThenRemoved, undoneThenRemoved, undoneWithTheBinRefusing, removed, dismissed
            case gone, goneBesideAnother, wholeBatchFailed
        }

        @Test(arguments: After.allCases) func aRestartWaitsForWhatNeedsAnotherTry(_ after: After) async throws {
            defer { cleanUp() }
            // "bad…" fails until it's mended; "good…" waits at the gate if there is one.
            let mended = Mutex(false), gate = Mutex<Gate?>(nil), noPlace = Mutex(after == .wholeBatchFailed)
            let convert = ConvertService(settings: settings, recycle: { @MainActor [unowned self] urls in
                binned.append(urls)
                if binFails { throw CocoaError(.fileWriteNoPermission) }
            }, sizer: { _ in 1 }, converter: { input, target, _, scratch, _ in
                let name = input.deletingPathExtension().lastPathComponent
                if name.hasPrefix("good"), let gate = gate.withLock(\.self) {
                    await gate.arrive()
                    await gate.opened()
                }
                if name.hasPrefix("bad"), !mended.withLock(\.self) { throw ConvertError.failed(input.lastPathComponent) }
                let made = scratch.appendingPathComponent(name).appendingPathExtension(target.fileExtension)
                try Data(name.utf8).write(to: made)
                return (made, nil)
            }, placer: { made, original, destination, folder in
                if noPlace.withLock(\.self) { throw CocoaError(.fileWriteNoPermission) }
                return try ConvertService.livePlacer(made, original, destination, folder)
            })
            func file(_ name: String) throws -> URL {
                let url = folder.appendingPathComponent("\(name).png")
                try writePNG(url)
                return url
            }
            let bad = try file("bad"), good = try file("good")
            let isPartial = [.undoneThenRemoved, .undoneWithTheBinRefusing, .goneBesideAnother].contains(after)
            let all = after == .wholeBatchFailed ? try (1...7).map { try file("good\($0)") } : isPartial ? [bad, good] : [bad]
            convert.panelOpened()
            convert.stage(all)
            convert.convert(to: .jpeg)
            await convert.job?.value
            let updates = updater(heldBy: convert)
            updates.install()
            func waits(_ reason: UpdateService.Hold) async throws {
                try #require(try await eventually { updates.waitingFor == reason || relaunches > 0 })
                // Several looks later still.
                try await Task.sleep(for: .milliseconds(40))
                #expect(updates.waitingFor == reason && relaunches == 0, "\(after)")
            }
            try await waits(.failedFiles)

            switch after {
            case .retryStoppedAtOnce:
                convert.convert(to: .jpeg)
                convert.stop()
                try await waits(.failedFiles)
                #expect(convert.files == [bad])
                convert.remove(bad)
            case .retryStoppedMidway, .retryStoppedWithTheBinRefusing:
                // With one that works, so that something was saved by then.
                binFails = after == .retryStoppedWithTheBinRefusing
                convert.stage([good])
                mended.withLock { $0 = true }
                let held = Gate()
                gate.withLock { $0 = held }
                convert.convert(to: .jpeg)
                try await held.arrived()
                try await waits(.conversion)
                convert.stop()
                try await waits(.cleanup)
                await held.open()
                try await waits(.failedFiles)
                #expect(convert.files == [bad, good])
                // The one saved by then was sent to the Bin, whether or not it took it.
                let saved = out.appendingPathComponent("bad.jpg")
                #expect(binned.map { $0.map(\.path) } == [[saved.path]])
                if binFails {
                    #expect(FileManager.default.fileExists(atPath: saved.path))
                    #expect(convert.phase.isFailed)
                    // Read, but the file is still held.
                    convert.acknowledge()
                    try await waits(.failedFiles)
                }
                // The other one never failed.
                convert.remove(bad)
                #expect(convert.files == [good])
            case .retryFailsAgain:
                convert.convert(to: .jpeg)
                await convert.job?.value
                try await waits(.failedFiles)
                convert.remove(bad)
            case .retryWorks:
                mended.withLock { $0 = true }
                convert.convert(to: .jpeg)
                await convert.job?.value
                #expect(convert.phase == .finished)
            case .joinedThenRemoved:
                convert.stage([good])
                try await waits(.failedFiles)
                convert.remove(bad)
                #expect(convert.files == [good])
            case .undoneThenRemoved, .undoneWithTheBinRefusing:
                binFails = after == .undoneWithTheBinRefusing
                convert.undo()
                try await waitForBin()
                try await waits(.failedFiles)
                #expect(convert.files == [bad, good])
                if binFails {
                    try await waitUntil { convert.phase.isFailed }
                    // Read, but the file is still held.
                    convert.panelClosed()
                    try await waits(.failedFiles)
                    convert.panelOpened()
                }
                convert.remove(bad)
                #expect(convert.files == [good])
            case .removed:
                convert.remove(bad)
            case .dismissed:
                convert.dismiss()
            case .gone:
                try FileManager.default.removeItem(at: bad)
                convert.panelClosed()
                convert.panelOpened()
                await convert.check?.value
                // It says so first.
                try await waits(.message)
                convert.acknowledge()
                #expect(convert.phase == .idle)
            case .goneBesideAnother:
                convert.undo()
                try await waitForBin()
                try FileManager.default.removeItem(at: bad)
                convert.panelClosed()
                convert.panelOpened()
                await convert.check?.value
                #expect(convert.files == [good])
                try await waits(.message)
                convert.acknowledge()
                #expect(convert.files == [good])
            case .wholeBatchFailed:
                // None of them is to blame, so it's all of them.
                #expect(convert.phase.isFailed && convert.files == all)
                for file in all.dropLast() { convert.remove(file) }
                try await waits(.failedFiles)
                noPlace.withLock { $0 = false }
                convert.convert(to: .jpeg)
                await convert.job?.value
            }
            // Not by waiting for the restart itself, which might never come.
            try await waitUntil { relaunches > 0 }
            try await Task.sleep(for: .milliseconds(40))
            #expect(relaunches == 1 && convert.holdsRestart == nil, "\(after)")
        }

        /// Stopped, and the files let go of: nothing else is there to say it beside.
        @Test func aBinThatRefusesLateIsShownByItself() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let convert = service(sizer: gated(gate))
            convert.panelOpened()
            convert.stage(try pngs(1))
            convert.convert(to: .jpeg)
            try await gate.arrived()
            convert.stop()
            convert.dismiss()
            #expect(convert.phase == .idle)
            convert.panelClosed()
            binFails = true
            await gate.open()
            try await waitUntil { convert.phase != .idle }
            let made = out.appendingPathComponent("in1.jpg")
            #expect(convert.phase == .refused(.init(title: "Couldn't move “in1.jpg” to the Bin",
                                                    detail: "It was made by an earlier conversion, and is still where it was saved.")))
            #expect(convert.files == [made] && convert.unseen && !convert.isHolding && convert.holdsRestart == .message)
            convert.panelOpened()
            convert.panelClosed()
            #expect(convert.phase == .idle && convert.files.isEmpty && convert.holdsRestart == nil)
        }

        /// One the Bin took before it refused, or that's gone since, isn't said to be there.
        @Test func onlyWhatIsStillThereIsMentioned() async throws {
            defer { cleanUp() }
            let convert = try await converted(1)
            let made = try #require(convert.results.first)
            binPaused = true
            binFails = true
            convert.undo()
            try await waitForBin()
            try FileManager.default.removeItem(at: made)
            binPaused = false
            try await waitUntil { !convert.isWorking }
            #expect(convert.phase == .choosing && convert.leftover == nil && convert.holdsRestart == nil)
        }

        @Test func undoSaysWhenTheBinRefuses() async throws {
            defer { cleanUp() }
            let convert = try await converted(1)
            binFails = true
            convert.undo()
            try await waitForBin()
            _ = try await eventually { convert.phase != .finished }
            #expect(convert.phase == .failed("Couldn't move the new file to the Bin; it's where it was saved."))
        }
    }
}

private extension ConvertService.Phase {
    var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}
