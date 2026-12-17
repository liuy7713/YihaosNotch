import AppKit
import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

extension ConvertServiceSuites {
    /// Files held in the notch between drops: adding, turning away, taking out, reordering,
    /// and merging in the order shown.
    @MainActor
    @Suite(.serialized)
    final class HeldFilesTests {
        private let folder: URL
        private let out: URL
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("HeldFiles-\(UUID().uuidString)")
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
            ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
        }

        /// A PDF in a folder of its own, with a page `width` points wide for each number, so
        /// a merged one shows where its pages came from.
        private func pdf(_ name: String, widths: [CGFloat]) throws -> URL {
            let place = folder.appendingPathComponent("from-\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let url = place.appendingPathComponent("\(name).pdf")
            let context = try #require(CGContext(url as CFURL, mediaBox: nil, nil))
            for width in widths {
                var box = CGRect(x: 0, y: 0, width: width, height: 300)
                context.beginPage(mediaBox: &box)
                context.endPage()
            }
            context.closePDF()
            return url
        }

        private func file(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            return url
        }

        @Test func filesFromTwoFoldersAreHeldBetweenDrops() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            // Dragged onto the closed notch, dropped, and the pointer leaves.
            convert.hover([a])
            convert.panelOpened()
            convert.stage([a])
            convert.panelClosed()
            #expect(convert.phase == .choosing)
            #expect(convert.files == [a])
            #expect(convert.takeJustDropped())
            #expect(!convert.takeJustDropped())
            // The second, from another folder.
            convert.hover([b])
            convert.panelOpened()
            #expect(convert.phase == .hovering)
            #expect(convert.isHolding)
            #expect(convert.files == [a])
            convert.stage([b])
            convert.panelClosed()
            #expect(convert.files == [a, b])
            #expect(convert.mergesInOrder)
            #expect(convert.targets.first == .pdf)
        }

        @Test func aDragPassingOverLeavesHeldFilesAlone() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.stage([a])
            convert.tuck(true)
            convert.hover([b])
            convert.endHover()
            #expect(convert.phase == .choosing)
            #expect(convert.files == [a])
            #expect(convert.tucked)
            // Esc over the panel, then it closes.
            convert.hover([b])
            convert.panelClosed()
            #expect(convert.files == [a])
            #expect(convert.phase == .choosing)
        }

        @Test func theSameFileIsHeldOnce() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100])
            convert.stage([a, a])
            #expect(convert.files == [a])
            convert.stage([a])
            #expect(convert.files == [a])
            #expect(convert.notice == "Already here.")
        }

        @Test func filesThatDontFitAreTurnedAwayAndTheRestStay() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            let song = try file("song.wav"), zip = try file("stuff.zip")
            convert.stage([a, b])
            convert.hover([song])
            #expect(convert.refusal?.title == "Can't add song.wav")
            convert.stage([song])
            #expect(convert.files == [a, b])
            #expect(convert.phase == .choosing)
            #expect(convert.notice == "Can't add song.wav. It needs a different format from what's here.")
            // One that can't be converted at all says so itself.
            convert.stage([zip])
            #expect(convert.files == [a, b])
            #expect(convert.notice == "ZIP files aren't supported yet. Unzip it and drop the files inside.")
            convert.panelClosed()
            #expect(convert.notice == nil)
            #expect(convert.files == [a, b])
        }

        @Test func filesRefusedOnTheirOwnArentHeld() throws {
            defer { cleanUp() }
            let convert = service()
            let zip = try file("stuff.zip"), a = try pdf("a", widths: [100])
            convert.stage([zip])
            #expect(!convert.isHolding)
            // The next drop starts afresh rather than joining it.
            convert.stage([a])
            #expect(convert.files == [a])
            convert.stage([])
            convert.dismiss()
            convert.stage([zip])
            convert.panelClosed()
            #expect(convert.phase == .idle)
            #expect(!convert.takeJustDropped())
        }

        @Test func takingFilesOut() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.stage([a, b])
            convert.remove(a)
            #expect(convert.files == [b])
            // One PDF on its own: the formats are its own again.
            #expect(convert.targets.contains(.smallerPDF))
            #expect(!convert.mergesInOrder)
            convert.remove(b)
            #expect(convert.phase == .idle)
            #expect(!convert.isHolding)
            #expect(FileManager.default.fileExists(atPath: a.path))
        }

        @Test func movingAFile() throws {
            defer { cleanUp() }
            let convert = service()
            let files = try (1...4).map { try pdf("\($0)", widths: [100]) }
            convert.stage(files)
            convert.move(files[3], to: 0)
            #expect(convert.files == [files[3], files[0], files[1], files[2]])
            convert.move(files[3], to: 2)
            #expect(convert.files == [files[0], files[1], files[3], files[2]])
            // Past either end stops there.
            convert.move(files[0], to: 99)
            #expect(convert.files.last == files[0])
            convert.move(files[0], to: -5)
            #expect(convert.files.first == files[0])
            convert.move(try pdf("other", widths: [1]), to: 0)
            #expect(convert.files.count == 4)
        }

        @Test func aPhotoMovedBeforeAPDFLeavesTheFormatsWhereTheyWere() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100])
            let photo = folder.appendingPathComponent("photo.png")
            try writePNG(photo)
            convert.stage([a, photo])
            let targets = convert.targets
            convert.move(photo, to: 0)
            #expect(convert.files == [photo, a])
            #expect(convert.targets == targets)
        }

        @Test func mergesInTheOrderShown() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100, 110]), b = try pdf("b", widths: [200]), c = try pdf("c", widths: [300])
            convert.panelOpened()
            convert.stage([a])
            convert.stage([b])
            convert.stage([c])
            convert.move(c, to: 0)
            convert.move(a, to: 2)
            #expect(convert.files == [c, b, a])
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .finished)
            let merged = try #require(convert.results.first.flatMap { PDFDocument(url: $0) })
            let widths = (0..<merged.pageCount).compactMap { merged.page(at: $0)?.bounds(for: .mediaBox).width }
            #expect(widths == [300, 200, 100, 110])
            // Done and seen: nothing is held any more.
            #expect(!convert.isHolding)
            convert.panelClosed()
            #expect(convert.phase == .idle)
            #expect(convert.files.isEmpty)
        }

        @Test func undoHoldsTheFilesAgainInTheirOrder() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.panelOpened()
            convert.stage([a, b])
            convert.move(b, to: 0)
            convert.convert(to: .pdf)
            await convert.job?.value
            convert.undo()
            #expect(convert.files == [b, a])
            convert.panelClosed()
            #expect(convert.isHolding)
        }

        @Test func aDropOntoAResultStartsAfresh() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200]), c = try pdf("c", widths: [300])
            convert.panelOpened()
            convert.stage([a, b])
            convert.convert(to: .pdf)
            await convert.job?.value
            convert.stage([c])
            #expect(convert.files == [c])
        }

        @Test func aFileThatHasGoneIsTakenOut() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.stage([a, b])
            #expect(!convert.targets.contains(.smallerPDF))
            convert.panelClosed()
            try FileManager.default.removeItem(at: a)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.files == [b])
            #expect(convert.notice == "a.pdf has moved or gone, so it was taken out.")
            expectFormatsMatch(convert)
            convert.panelClosed()
            #expect(convert.notice == nil)
            // The last one: nothing is held, and the panel says why rather than just being empty.
            try FileManager.default.removeItem(at: b)
            convert.panelOpened()
            await convert.check?.value
            #expect(!convert.isHolding)
            #expect(convert.phase == .refused(.init(title: "b.pdf has moved or gone",
                                                    detail: "Drop it again from where it is now.")))
            convert.panelClosed()
            #expect(convert.phase == .idle)
        }

        /// The formats, sizes and the rest are those of the files held now.
        private func expectFormatsMatch(_ convert: ConvertService) {
            let targets = ConvertCatalog.targets(for: convert.files)
            #expect(convert.targets == targets)
            #expect(convert.preferred.map(targets.contains) == true)
            #expect(convert.traits == HeldTraits(files: convert.files, targets: targets))
        }

        /// One of two held files goes while the panel is closed, then `next` is dropped
        /// straight onto the closed notch.
        private func dropAfterOneGoes(_ next: (_ kept: URL) throws -> URL, hoverFirst: Bool) async throws -> (ConvertService, kept: URL, next: URL) {
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.stage([a, b])
            await convert.check?.value
            convert.panelClosed()
            try FileManager.default.removeItem(at: a)
            let c = try next(b)
            if hoverFirst {
                convert.hover([c])
                convert.panelOpened()
                await convert.check?.value
                #expect(convert.phase == .hovering)
                #expect(convert.files == [b])
            }
            convert.stage([c])
            convert.panelOpened()
            await convert.check?.value
            return (convert, b, c)
        }

        @Test(arguments: [true, false])
        func aFileThatWentIsSaidWhenAnotherJoins(hoverFirst: Bool) async throws {
            defer { cleanUp() }
            let (convert, b, c) = try await dropAfterOneGoes({ _ in try pdf("c", widths: [300]) }, hoverFirst: hoverFirst)
            #expect(convert.files == [b, c])
            #expect(convert.notice == "a.pdf has moved or gone, so it was taken out.")
            expectFormatsMatch(convert)
        }

        @Test(arguments: [true, false])
        func aFileThatWentIsSaidWhenAnotherIsTurnedAway(hoverFirst: Bool) async throws {
            defer { cleanUp() }
            let (convert, b, _) = try await dropAfterOneGoes({ _ in try file("song.wav") }, hoverFirst: hoverFirst)
            #expect(convert.files == [b])
            #expect(convert.notice == "a.pdf has moved or gone, so it was taken out. "
                    + "Can't add song.wav. It needs a different format from what's here.")
            // One PDF now, with a single PDF's formats.
            #expect(convert.targets.contains(.smallerPDF))
            #expect(!convert.mergesInOrder)
            expectFormatsMatch(convert)
        }

        @Test(arguments: [true, false])
        func aFileThatWentIsSaidWhenAnotherIsHereAlready(hoverFirst: Bool) async throws {
            defer { cleanUp() }
            let (convert, b, _) = try await dropAfterOneGoes({ $0 }, hoverFirst: hoverFirst)
            #expect(convert.files == [b])
            #expect(convert.notice == "a.pdf has moved or gone, so it was taken out. Already here.")
            expectFormatsMatch(convert)
        }

        @Test func aDropTurnedAwayForAFileThatHadGoneIsTaken() async throws {
            defer { cleanUp() }
            let convert = service()
            let song = try file("song.wav"), a = try pdf("a", widths: [100])
            convert.stage([song])
            convert.panelClosed()
            try FileManager.default.removeItem(at: song)
            convert.stage([a])
            // Until it's known that the song has gone, the PDF doesn't fit with it.
            #expect(convert.files == [song])
            await convert.check?.value
            #expect(convert.files == [a])
            #expect(convert.phase == .choosing)
            #expect(convert.notice == "song.wav has moved or gone, so it was taken out.")
            expectFormatsMatch(convert)
        }

        @Test func theOnlyFileGoingWhileOthersAreDraggedOver() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), c = try pdf("c", widths: [300])
            convert.stage([a])
            convert.panelClosed()
            try FileManager.default.removeItem(at: a)
            convert.hover([c])
            await convert.check?.value
            #expect(convert.phase == .hovering)
            #expect(convert.joinable.isEmpty)
            convert.stage([c])
            #expect(convert.files == [c])
            #expect(convert.notice == "a.pdf has moved or gone, so it was taken out.")
        }

        @Test func aFileOutOfReachIsStillHeld() async throws {
            defer { cleanUp() }
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, _ in
                HeldCheck(unreachable: [files[0]])
            })
            convert.stage([a, b])
            await convert.check?.value
            #expect(convert.files == [a, b])
            #expect(convert.notice == "a.pdf can't be reached right now.")
            // An ejected disk isn't a deleted file.
            let onDisk = URL(fileURLWithPath: "/Volumes/No Such Disk \(UUID().uuidString)/a.pdf")
            #expect(FileIdentity.lookup(onDisk) == .unreachable)
            #expect(!FileIdentity.isOnMissingDisk(onDisk, exists: { _ in true }))
            #expect(FileIdentity.lookup(folder.appendingPathComponent("never.pdf")) == .gone)
        }

        @Test func aReplacedFileIsSaidBeforeItsConverted() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.panelOpened()
            convert.stage([a, b])
            await convert.check?.value
            #expect(convert.notice == nil)
            // Another file in its place.
            try FileManager.default.removeItem(at: b)
            try await Task.sleep(for: .milliseconds(20))
            #expect(try pdf("b", widths: [222]) == b)
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.results.isEmpty)
            #expect(convert.notice == "Nothing was converted yet. b.pdf was replaced since you dropped it; the new one will be used.")
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
            // Asked for again, knowing: it goes ahead.
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .finished)
            #expect(try widths(convert) == [100, 222])
        }

        @Test func aFileThatGoesJustBeforeConvertingStopsIt() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200]), c = try pdf("c", widths: [300])
            convert.panelOpened()
            convert.stage([a, b, c])
            await convert.check?.value
            try FileManager.default.removeItem(at: b)
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.files == [a, c])
            #expect(convert.notice == "Nothing was converted yet. b.pdf has moved or gone, so it was taken out.")
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        }

        @Test func anEditedFileIsTheSameFile() async throws {
            defer { cleanUp() }
            let convert = service()
            let note = try file("note.txt")
            convert.stage([note])
            await convert.check?.value
            // Written in place, then as documents are saved: a new file that takes over the old
            // one's place and dates.
            let handle = try FileHandle(forWritingTo: note)
            try handle.write(contentsOf: Data("more".utf8))
            try handle.close()
            let fresh = folder.appendingPathComponent("fresh.txt")
            try Data("saved".utf8).write(to: fresh)
            _ = try FileManager.default.replaceItemAt(note, withItemAt: fresh)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.files == [note])
            #expect(convert.notice == nil)
        }

        @Test func whatCouldntBeConvertedIsStillHeld() async throws {
            defer { cleanUp() }
            let convert = service()
            let good = folder.appendingPathComponent("good.png"), broken = folder.appendingPathComponent("broken.png")
            let fixed = folder.appendingPathComponent("later.png")
            try writePNG(good)
            try writePNG(fixed)
            try Data("not a picture".utf8).write(to: broken)
            convert.panelOpened()
            convert.stage([good, broken])
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished)
            #expect(convert.unconverted == [broken])
            #expect(convert.notes.first == "Converted 1 of 2. Couldn't read broken.png. It's still held.")
            convert.panelClosed()
            #expect(convert.phase == .choosing)
            #expect(convert.files == [broken])
            #expect(convert.isHolding)
            expectFormatsMatch(convert)
            // Closing the result with the ✕ does the same; then the ✕ lets it go.
            convert.panelOpened()
            convert.stage([good])
            convert.convert(to: .jpeg)
            await convert.job?.value
            convert.dismiss()
            #expect(convert.files == [broken])
            convert.dismiss()
            #expect(convert.phase == .idle)
            // Undo still brings them all back, and a drop onto the result joins what's left.
            convert.stage([good, broken])
            convert.convert(to: .jpeg)
            await convert.job?.value
            convert.undo()
            #expect(convert.files == [good, broken])
            convert.convert(to: .jpeg)
            await convert.job?.value
            convert.stage([fixed])
            #expect(convert.files == [broken, fixed])
        }

        @Test func photosAndPDFsMergePageByPage() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100, 110, 120]), b = try pdf("b", widths: [200, 210])
            let photo = folder.appendingPathComponent("photo.png")
            try writePNG(photo)
            convert.panelOpened()
            convert.stage([photo, a, b])
            convert.move(b, to: 0)
            convert.convert(to: .pdf)
            await convert.job?.value
            // The photo's page is 842 points along its longer side.
            #expect(try widths(convert) == [200, 210, 842, 100, 110, 120])
        }

        @Test func aMergeWithAFileThatCantBeReadMakesNothing() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), broken = try file("broken.pdf")
            convert.panelOpened()
            convert.stage([a, broken])
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .failed("Couldn't read broken.pdf."))
            #expect(convert.files == [a, broken])
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        }

        /// The first file decides where a merged PDF goes and its name: the caption has to
        /// agree with where it lands.
        @Test func reorderingChangesWhereAMergedPDFGoes() async throws {
            defer { cleanUp() }
            // Not in the temporary folder: nothing is saved beside originals there.
            let home = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/YihaosNotch/tests-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: home) }
            func placed(_ name: String) throws -> URL {
                let place = home.appendingPathComponent("in \(name)", isDirectory: true)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                let url = place.appendingPathComponent("\(name).pdf")
                try FileManager.default.copyItem(at: try pdf(name, widths: [100]), to: url)
                return url
            }
            let a = try placed("a"), b = try placed("b")
            settings.convertSaveLocation = .original
            let convert = service()
            convert.panelOpened()
            convert.stage([a, b])
            func said() throws -> URL {
                let output = ConvertService.mergedOutput(first: try #require(convert.files.first), destination: .original, folder: "")
                return output.folder.appendingPathComponent(output.name)
            }
            #expect(try said().path.hasSuffix("in a/a 2.pdf"))
            convert.move(b, to: 0)
            #expect(try said().path.hasSuffix("in b/b 2.pdf"))
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.results.map(\.path) == [try said().path])
            #expect(convert.savedDescription == "to in b")
        }

        @Test func aLargeCollectionKeepsUpWithQuickChanges() async throws {
            defer { cleanUp() }
            let convert = service()
            let files = try (0..<300).map { index in
                let url = folder.appendingPathComponent("\(index).png")
                try Data().write(to: url)
                return url
            }
            for start in stride(from: 0, to: 300, by: 30) { convert.stage(Array(files[start..<start + 30])) }
            #expect(convert.files == files)
            for file in files where file != files[7] && file != files[8] { convert.remove(file) }
            convert.stage([files[0]])
            try FileManager.default.removeItem(at: files[7])
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.files == [files[8], files[0]])
            #expect(convert.notice == "7.png has moved or gone, so it was taken out.")
            expectFormatsMatch(convert)
            for _ in 0..<100 where convert.filesSize == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(convert.filesSize == 1)
        }

        private func widths(_ convert: ConvertService) throws -> [CGFloat] {
            let merged = try #require(convert.results.first.flatMap { PDFDocument(url: $0) })
            return (0..<merged.pageCount).compactMap { merged.page(at: $0)?.bounds(for: .mediaBox).width }
        }

        @Test func tuckingAwayLastsUntilMoreArrive() throws {
            defer { cleanUp() }
            let convert = service()
            convert.tuck(true)
            #expect(!convert.tucked)
            convert.stage([try pdf("a", widths: [100])])
            convert.tuck(true)
            convert.panelClosed()
            convert.panelOpened()
            #expect(convert.tucked)
            convert.stage([try pdf("b", widths: [200])])
            #expect(!convert.tucked)
            // The camera or timer opening keeps them too.
            convert.makeWay()
            #expect(convert.files.count == 2)
            convert.dismiss()
            #expect(convert.phase == .idle)
        }

        @Test func theUsualCardsShowOverTuckedFiles() {
            func cards(camera: Bool = false, timer: Bool = false, holding: Bool = true, tucked: Bool = false) -> Bool {
                NotchViewModel.showsCards(convertIdle: false, converting: false, showingCamera: camera,
                                          showingTimer: timer, holding: holding, tucked: tucked)
            }
            #expect(!cards())
            #expect(cards(tucked: true))
            #expect(cards(camera: true))
            #expect(cards(timer: true))
            // A result isn't held.
            #expect(!cards(camera: true, holding: false, tucked: true))
        }
    }
}

/// Where files sit in the strip and where a dragged one lands.
struct StripGeometryTests {
    private let strip = StripGeometry(count: 5, tile: 76, gap: 10, inset: 22)

    @Test func placesAndBack() {
        for index in 0..<5 { #expect(strip.index(at: strip.x(of: index)) == index) }
        // Over halfway to the next place takes it.
        #expect(strip.index(at: strip.x(of: 1) + 42) == 1)
        #expect(strip.index(at: strip.x(of: 1) + 44) == 2)
        #expect(strip.index(at: -500) == 0)
        #expect(strip.index(at: 5000) == 4)
        #expect(StripGeometry(count: 0).index(at: 50) == 0)
        #expect(strip.width == 464)
    }

    @Test func onlyWhatsNearTheViewIsDrawn() {
        #expect(strip.visible(offset: 0, viewport: 640) == 0...4)
        let many = StripGeometry(count: 300)
        #expect(many.visible(offset: 0, viewport: 640).count < 12)
        let middle = many.visible(offset: many.x(of: 100), viewport: 640)
        #expect(middle.contains(100) && middle.contains(106) && middle.count < 12)
        #expect(many.visible(offset: 99999, viewport: 640) == 299...299)
        #expect(many.visible(offset: -80, viewport: 640).lowerBound == 0)
    }

    @Test func scrollsOnlyNearAnEdge() {
        #expect(StripGeometry.scrollStep(at: 320, viewport: 640) == 0)
        #expect(StripGeometry.scrollStep(at: 10, viewport: 640) < 0)
        #expect(StripGeometry.scrollStep(at: 630, viewport: 640) > 0)
        // Past the edge is no faster than at it.
        #expect(StripGeometry.scrollStep(at: 900, viewport: 640) == 9)
    }
}
