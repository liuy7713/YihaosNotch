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

        @Test func aFileThatHasGoneIsTakenOut() throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.stage([a, b])
            convert.panelClosed()
            try FileManager.default.removeItem(at: a)
            convert.panelOpened()
            #expect(convert.files == [b])
            #expect(convert.notice == "a.pdf has moved or gone, so it was taken out.")
            convert.panelClosed()
            try FileManager.default.removeItem(at: b)
            convert.panelOpened()
            #expect(convert.phase == .idle)
            // Gone while the next one was being fetched: only the new one is held.
            let c = try pdf("c", widths: [300]), d = try pdf("d", widths: [400])
            convert.stage([c])
            convert.panelClosed()
            try FileManager.default.removeItem(at: c)
            convert.stage([d])
            #expect(convert.files == [d])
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
