import AppKit
import Foundation
import PDFKit
import Synchronization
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

        /// Again: what was still being written as the test ended may have made it anew.
        deinit { try? FileManager.default.removeItem(at: folder) }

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

        // MARK: Dragging out again

        @Test func aHeldFileCanBeDraggedOutAndStaysHeld() async throws {
            defer { cleanUp() }
            let convert = service()
            let files = [try pdf("a", widths: [100]), try pdf("b", widths: [200])]
            convert.stage(files)
            for file in files + files { #expect(await convert.heldToDrag(file) == [file]) }
            #expect(convert.files == files)
            // One on its own.
            convert.remove(files[0])
            #expect(await convert.heldToDrag(files[1]) == [files[1]])
            #expect(await convert.heldToDrag(files[0]).isEmpty)
        }

        /// The one offered is always the one that was dropped.
        @Test func aHeldFileThatIsntTheSameIsntDraggedOut() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200]), c = try pdf("c", widths: [300])
            convert.stage([a, b, c])
            await convert.check?.value
            // Another file in its place.
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: a)
            _ = try pdf("a", widths: [111])
            #expect(await convert.heldToDrag(a).isEmpty)
            await convert.check?.value
            #expect(convert.news.replaced[a] != nil)
            // Nor any other while that waits for an OK.
            #expect(await convert.heldToDrag(b).isEmpty)
            convert.acknowledge()
            #expect(await convert.heldToDrag(a) == [a])
            // Gone.
            try FileManager.default.removeItem(at: b)
            #expect(await convert.heldToDrag(b).isEmpty)
            await convert.check?.value
            #expect(convert.news.gone == [b])
            #expect(convert.files == [a, c])
        }

        @Test func nothingIsDraggedOutWhileOthersAreDraggedIn() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.stage([a])
            convert.hover([b])
            #expect(await convert.heldToDrag(a).isEmpty)
            convert.endHover()
            // Dragged out and back over the panel: not a new drop.
            convert.isDraggingOut = true
            convert.hover([a])
            #expect(convert.phase == .choosing)
            convert.stage([a])
            #expect(convert.files == [a])
            #expect(convert.notice == nil)
        }

        /// A drag of one held file, from the mouse's movements. The movements are handed to the
        /// view, never posted, and macOS isn't given anything.
        @MainActor
        private final class Drag {
            let view = DragOutView()
            var taken: [[URL]] = []
            var looks = 0

            init(_ file: URL, from convert: ConvertService) {
                view.files = { [unowned self] in
                    looks += 1
                    return await convert.heldToDrag(file)
                }
                view.begin = { [unowned self] files, _ in taken.append(files) }
            }

            func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 0), modifierFlags: [], timestamp: 0,
                                                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            func press() throws { view.mouseDown(with: try mouse(.leftMouseDown, 0)) }
            func move(_ x: CGFloat) throws { view.mouseDragged(with: try mouse(.leftMouseDragged, x)) }
            func release() throws { view.mouseUp(with: try mouse(.leftMouseUp, 0)) }
        }

        /// Pressing looks at nothing: what's taken is what's there as the drag starts.
        @Test func aFileReplacedBetweenPressAndMovementIsntTaken() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100])
            convert.stage([a])
            await convert.check?.value
            let drag = Drag(a, from: convert)
            try drag.press()
            try drag.move(2)
            #expect(drag.view.lookup == nil)
            // Swapped in one go, as an app saving over it does.
            try await Task.sleep(for: .milliseconds(20))
            let other = try pdf("b", widths: [111])
            #expect(rename(other.path, a.path) == 0)
            try drag.move(9)
            await drag.view.lookup?.value
            #expect(drag.looks == 1 && drag.taken.isEmpty)
            await convert.check?.value
            #expect(convert.news.replaced[a] != nil)
            // More movement takes nothing either; once it's agreed to, a new drag does.
            try drag.move(20)
            await drag.view.lookup?.value
            #expect(drag.taken.isEmpty)
            try drag.release()
            convert.acknowledge()
            try drag.press()
            try drag.move(9)
            try drag.move(12)
            await drag.view.lookup?.value
            #expect(drag.taken == [[a]])
            #expect(drag.looks == 2)
        }

        /// Which file each path leads to, for a look that never goes to the disk.
        private final class Disk: Sendable {
            let files: Mutex<[URL: FileIdentity]>
            init(_ files: [URL: FileIdentity]) { self.files = Mutex(files) }
            func put(_ identity: FileIdentity, at file: URL) { files.withLock { $0[file] = identity } }
            func check(_ inputs: [URL], _ known: [URL: FileIdentity]) -> HeldCheck {
                var check = HeldCheck()
                for file in inputs {
                    check.found[file] = files.withLock { $0[file] }
                    if let now = check.found[file], known[file]?.isReplaced(by: now) == true { check.replaced.insert(file) }
                }
                return check
            }
        }

        /// Files made in one go have dates as close as an edited file's: a tenth of a
        /// millisecond apart here. Another number is enough to ask before it leaves the notch.
        @Test func aFileMadeAtTheSameMomentIsAskedAbout() async throws {
            defer { cleanUp() }
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            func identity(_ inode: UInt64, _ nanoseconds: Int = 0) -> FileIdentity {
                FileIdentity(volume: "A", device: 1, inode: inode, born: 1000, bornNanoseconds: 500_000_000 + nanoseconds)
            }
            let disk = Disk([a: identity(10), b: identity(20)])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 },
                                         checker: { files, known in disk.check(files, known) })
            convert.stage([a, b])
            await convert.check?.value
            // As it was dropped, and written to in place.
            #expect(await convert.heldToDrag(a) == [a])
            disk.put(identity(10), at: a)
            #expect(await convert.heldToDrag(a) == [a])

            for inode: UInt64 in [11, 12] {
                let other = identity(inode, 100_000 * Int(inode - 10))
                disk.put(other, at: a)
                // Everywhere else that's an edit, as before.
                convert.panelOpened()
                await convert.check?.value
                #expect(!convert.news.needsOK)
                #expect(await convert.heldToDrag(a).isEmpty)
                await convert.check?.value
                #expect(convert.news.replaced == [a: other])
                #expect(convert.notice?.contains("was replaced") == true)
                // Looking again doesn't take the question back, and nothing leaves meanwhile.
                convert.panelOpened()
                await convert.check?.value
                #expect(convert.news.replaced == [a: other])
                #expect(await convert.heldToDrag(a).isEmpty)
                #expect(await convert.heldToDrag(b).isEmpty)
                convert.acknowledge()
                #expect(await convert.heldToDrag(a) == [a])
                #expect(await convert.heldToDrag(b) == [b])
                #expect(!convert.news.needsOK)
            }

            // Replaced once more after the question: OK was to the one before.
            disk.put(identity(13, 300_000), at: a)
            #expect(await convert.heldToDrag(a).isEmpty)
            await convert.check?.value
            disk.put(identity(14, 400_000), at: a)
            convert.acknowledge()
            #expect(await convert.heldToDrag(a).isEmpty)
            await convert.check?.value
            #expect(convert.news.replaced[a]?.inode == 14)
            // Dropped again, it's the one that's meant.
            convert.stage([a])
            #expect(await convert.heldToDrag(a) == [a])
        }

        /// The same with real files, from the mouse's movements: what's taken is never the other's.
        @Test func aFileMadeAtTheSameMomentIsntTaken() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = folder.appendingPathComponent("a.md"), b = folder.appendingPathComponent("b.md")
            try Data("first".utf8).write(to: a)
            try Data("second".utf8).write(to: b)
            // As close as can be, however slow this Mac is.
            let date = try #require(try FileManager.default.attributesOfItem(atPath: a.path)[.creationDate] as? Date)
            try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: b.path)
            convert.stage([a])
            await convert.check?.value
            // Edited in place: still the same file.
            let writing = try FileHandle(forWritingTo: a)
            try writing.write(contentsOf: Data("edited".utf8))
            try writing.close()
            let drag = Drag(a, from: convert)
            func pull() async throws {
                try drag.press()
                try drag.move(11)
                await drag.view.lookup?.value
                await convert.check?.value
                try drag.release()
            }
            try await pull()
            #expect(drag.taken == [[a]])
            try drag.press()
            #expect(rename(b.path, a.path) == 0)
            try drag.move(11)
            await drag.view.lookup?.value
            await convert.check?.value
            try drag.release()
            #expect(drag.taken.count == 1)
            #expect(convert.news.replaced[a] != nil)
            convert.acknowledge()
            try await pull()
            #expect(drag.taken == [[a], [a]])
        }

        /// The look at the file was still going on.
        @Test func aDragThatEndsFirstTakesNothing() async throws {
            defer { cleanUp() }
            let convert = service()
            let files = [try pdf("a", widths: [100]), try pdf("b", widths: [200])]
            convert.stage(files)
            let drag = Drag(files[0], from: convert)
            // Let go.
            try drag.press()
            try drag.move(9)
            var look = drag.view.lookup
            try drag.release()
            await look?.value
            // The panel shows something else.
            try drag.press()
            try drag.move(9)
            look = drag.view.lookup
            DragOutArea.dismantleNSView(drag.view, coordinator: ())
            await look?.value
            // Taken out of the notch.
            try drag.press()
            try drag.move(9)
            convert.remove(files[0])
            await drag.view.lookup?.value
            #expect(drag.looks == 3 && drag.taken.isEmpty)
        }

        /// However it ends, and whatever the panel shows by then, the panel hears of it:
        /// it would stay open and take no more files otherwise.
        @Test(arguments: [NSDragOperation.copy, []])
        func theEndOfADragIsAlwaysHeard(_ operation: NSDragOperation) {
            let view = DragOutView()
            var dragging = true
            view.dragging = { dragging = $0 }
            DragOutArea.dismantleNSView(view, coordinator: ())
            view.draggingSession(NSDraggingSession(), endedAt: .zero, operation: operation)
            #expect(!dragging)
        }

        /// An original leaves only as a copy: moving it, or putting it in the Bin, is never
        /// offered, whichever app it's let go over.
        @Test(arguments: [NSDraggingContext.withinApplication, .outsideApplication])
        func onlyACopyIsOffered(_ context: NSDraggingContext) {
            #expect(DragOutView().draggingSession(NSDraggingSession(), sourceOperationMaskFor: context) == .copy)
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

        /// Files of one kind can need different apps, whichever comes first.
        @Test func theresASampleOfEveryExtension() {
            let files = ["a.txt", "b.TXT", "c.rtf", "d.png", "e.rtf"].map { URL(fileURLWithPath: "/tmp/\($0)") }
            #expect(HeldTraits(files: files, targets: []).samples == [files[0], files[2], files[3]])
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
            // Closing isn't agreeing: it's said until the OK.
            convert.panelClosed()
            #expect(convert.news.gone == [a])
            convert.acknowledge()
            #expect(convert.notice == nil)
            #expect(convert.files == [b])
            // The last one: nothing is held, and the panel says why rather than just being empty.
            try FileManager.default.removeItem(at: b)
            convert.panelOpened()
            await convert.check?.value
            #expect(!convert.isHolding)
            #expect(convert.phase == .refused(.init(title: "b.pdf has moved or gone",
                                                    detail: "Drop it again from where it is now.")))
            convert.panelClosed()
            #expect(convert.phase != .idle)
            convert.acknowledge()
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
            // Not without an OK, however often it's asked for.
            convert.convert(to: .pdf)
            #expect(convert.phase == .choosing)
            convert.acknowledge()
            #expect(convert.notice == nil)
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .finished)
            #expect(try widths(convert) == [100, 222])
        }

        /// Two PDFs held, with `change` made to the second while `looking` at something else
        /// in the open panel, which then closes.
        private func change(_ change: (URL) throws -> Void, looking: (ConvertService) -> Void) async throws -> (ConvertService, a: URL, b: URL) {
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.panelOpened()
            convert.stage([a, b])
            await convert.check?.value
            convert.tuck(true)
            convert.panelClosed()
            try await Task.sleep(for: .milliseconds(20))
            try change(b)
            looking(convert)
            await convert.check?.value
            convert.panelClosed()
            return (convert, a, b)
        }

        /// Always the same answer, so that only the file can make it go.
        private struct Same: AskModel {
            let limit = 4096
            func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { $0.yield("One."); $0.finish() }
            }
        }

        /// Asked about, then another file put in its place: what was said goes as soon as
        /// that's found, and doesn't come back with the OK. The same when it's dropped again.
        @Test(arguments: [false, true])
        func anAnswerAboutAReplacedFileGoes(droppedAgain: Bool) async throws {
            defer { cleanUp() }
            let convert = service()
            let ask = AskService(findModel: { Same() }, read: { _, _ in FileText(pages: ["One. Two."]) })
            convert.onFilesChanged = { ask.filesChanged($0) }
            convert.onFilesReplaced = { ask.fileReplaced() }
            let a = try pdf("a", widths: [100])
            convert.panelOpened()
            convert.stage([a])
            await convert.check?.value
            ask.summarise()
            await ask.job?.value
            #expect(ask.copyable == "• One.")
            // Looking again at the same file keeps it.
            convert.panelClosed()
            convert.panelOpened()
            await convert.check?.value
            #expect(ask.copyable == "• One.")
            convert.panelClosed()
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: a)
            _ = try pdf("a", widths: [222])
            if droppedAgain {
                convert.stage([a])
                #expect(ask.phase == .closed && ask.copyable == nil)
            } else {
                convert.panelOpened()
                await convert.check?.value
                #expect(convert.news.needsOK && ask.phase == .closed)
                // Even one asked for before the OK.
                ask.summarise()
                await ask.job?.value
                convert.acknowledge()
            }
            #expect(ask.phase == .closed && ask.copyable == nil && ask.isOffered)
        }

        /// The ways the panel opens without the held files showing: on the usual cards, on
        /// the camera or timer, or for a drag that passes by.
        private static let elsewhere: [@MainActor @Sendable (ConvertService) -> Void] = [
            { $0.panelOpened() },
            { $0.panelOpened(); $0.makeWay() },
            { $0.hover([URL(fileURLWithPath: "/tmp/other.pdf")]); $0.panelOpened() },
        ]

        @Test(arguments: 0..<3)
        func aReplacementFoundOutOfSightWaitsForAnOK(way: Int) async throws {
            defer { cleanUp() }
            let (convert, a, b) = try await change({ b in
                try FileManager.default.removeItem(at: b)
                _ = try pdf("b", widths: [222])
            }, looking: Self.elsewhere[way])
            let told = "b.pdf was replaced since you dropped it; the new one will be used."
            #expect(convert.notice == told)
            // Opening and closing again, any number of times, doesn't agree to it either.
            for _ in 0..<2 {
                convert.panelOpened()
                await convert.check?.value
                convert.panelClosed()
                #expect(convert.notice == told)
            }
            convert.panelOpened()
            convert.tuck(false)
            convert.convert(to: .pdf)
            #expect(convert.phase == .choosing)
            convert.acknowledge()
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .finished)
            #expect(convert.files == [a, b])
            #expect(try widths(convert) == [100, 222])
        }

        @Test(arguments: 0..<3)
        func aFileFoundGoneOutOfSightWaitsForAnOK(way: Int) async throws {
            defer { cleanUp() }
            let (convert, a, b) = try await change({ try FileManager.default.removeItem(at: $0) }, looking: Self.elsewhere[way])
            #expect(convert.files == [a])
            #expect(convert.news.gone == [b])
            #expect(convert.notice == "b.pdf has moved or gone, so it was taken out.")
            convert.convert(to: .png)
            #expect(convert.phase == .choosing)
            convert.acknowledge()
            #expect(!convert.news.needsOK)
            convert.convert(to: .png)
            await convert.job?.value
            #expect(convert.phase == .finished)
        }

        @Test func anOKIsOnlyToWhatWasSaid() async throws {
            defer { cleanUp() }
            func replace() async throws {
                try await Task.sleep(for: .milliseconds(20))
                try FileManager.default.removeItem(at: b)
                _ = try pdf("b", widths: [222])
            }
            let convert = service()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.panelOpened()
            convert.stage([a, b])
            await convert.check?.value
            try await replace()
            convert.panelOpened()
            await convert.check?.value
            // Replaced once more after it was said.
            try await replace()
            convert.acknowledge()
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.news.needsOK)
            // Taking the file out, or dropping it again, settles it too.
            convert.stage([b])
            #expect(!convert.news.needsOK)
            await convert.check?.value
            #expect(convert.notice == "Already here.")
            try await replace()
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.news.needsOK)
            convert.remove(b)
            #expect(convert.notice == nil)
            #expect(convert.files == [a])
        }

        @Test func aFileThatCameBackAsItWasNeedsNoOK() async throws {
            defer { cleanUp() }
            let convert = service()
            let a = try pdf("a", widths: [100]), aside = folder.appendingPathComponent("aside.pdf")
            convert.stage([a])
            await convert.check?.value
            try FileManager.default.moveItem(at: a, to: aside)
            try await Task.sleep(for: .milliseconds(20))
            _ = try pdf("a", widths: [111])
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.news.needsOK)
            try FileManager.default.removeItem(at: a)
            try FileManager.default.moveItem(at: aside, to: a)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.notice == nil)
        }

        /// Converting straight after the drop, on a disk so slow that noting which files
        /// were dropped hasn't finished: it waits, and catches one replaced meanwhile.
        @Test func convertingWaitsToKnowTheFilesThatWereDropped() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                let found = await HeldCheck.run(files, known: known)
                await gate.pass()
                return found
            })
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            convert.panelOpened()
            convert.stage([a, b])
            // Other looks at them start and are given up meanwhile.
            convert.hover([a])
            convert.endHover()
            convert.panelOpened()
            try await gate.reached(by: 2)
            convert.convert(to: .pdf)
            #expect(convert.isConverting)
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: b)
            _ = try pdf("b", widths: [222])
            await gate.open()
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.news.replaced.keys.map(\.lastPathComponent) == ["b.pdf"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        }

        private actor Attempts {
            private var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }

        @Test func anUnknownOriginalNeedsApprovalBeforeWriting() async throws {
            defer { cleanUp() }
            let a = try pdf("a", widths: [100])
            let attempts = Attempts()
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                if await attempts.next() == 1 { return HeldCheck(unreachable: [a]) }
                return await HeldCheck.run(files, known: known)
            })
            convert.stage([a])
            convert.convert(to: .png)
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.news.unverified[a] != nil)
            #expect(convert.news.needsOK)
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
            convert.acknowledge()
            convert.convert(to: .png)
            await convert.job?.value
            #expect(convert.phase == .finished)
        }

        /// Replaced after the drop but before the first look at it, which is all the notch
        /// would otherwise ever know.
        @Test func aFileReplacedBeforeTheFirstLookNeedsAnOK() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                await gate.pass()
                return await HeldCheck.run(files, known: known)
            })
            convert.panelOpened()
            convert.stage([a])
            try await gate.reached()
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: a)
            _ = try pdf("a", widths: [222])
            await gate.open()
            convert.convert(to: .png)
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.news.needsOK)
            #expect(convert.notice == "Nothing was converted yet. a.pdf may have changed as you dropped it; what's there now will be used.")
            convert.acknowledge()
            convert.convert(to: .png)
            await convert.job?.value
            #expect(convert.phase == .finished)
        }

        /// Turned away for not fitting with a file that turns out to have gone, and
        /// replaced before it's taken after all: by a new file, or by an older one.
        @Test(arguments: [false, true])
        func aFileReplacedWhileTurnedAwayNeedsAnOK(withOlder: Bool) async throws {
            defer { cleanUp() }
            let gate = Gate(), looks = FirstLooks()
            let song = try file("song.wav"), older = try pdf("older", widths: [222])
            try await Task.sleep(for: .milliseconds(20))
            let a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                let found = await HeldCheck.run(files, known: known)
                if known.isEmpty { await looks.note(files) }
                // The look at the song that finds it gone takes its time.
                if files == [song], !known.isEmpty { await gate.pass() }
                return found
            })
            convert.panelOpened()
            convert.stage([song])
            try await looks.had(at: song)
            try FileManager.default.removeItem(at: song)
            convert.stage([a])
            #expect(convert.files == [song])
            try await looks.had(at: a)
            try await gate.reached()
            // One made within a millisecond of the first would pass for the same file, saved again.
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: a)
            if withOlder { try FileManager.default.moveItem(at: older, to: a) } else { _ = try pdf("a", widths: [222]) }
            await gate.open()
            // The song's check, then the one for what took its place.
            #expect(try await eventually { !convert.news.replaced.isEmpty })
            #expect(convert.files == [a])
            #expect(convert.news.replaced.keys.map(\.lastPathComponent) == ["a.pdf"])
            #expect(convert.news.needsOK)
            convert.convert(to: .png)
            #expect(convert.phase == .choosing)
        }

        /// macOS tags files as they're dropped on an app, which must not look like a change.
        @Test func beingTaggedAsItsDroppedIsNoChange() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                await gate.pass()
                return await HeldCheck.run(files, known: known)
            })
            convert.stage([a])
            try await gate.reached()
            try await Task.sleep(for: .milliseconds(20))
            #expect(setxattr(a.path, "com.example.tag", "x", 1, 0, 0) == 0)
            await gate.open()
            await convert.check?.value
            #expect(convert.notice == nil)
        }

        @Test func aFileThatTurnsUpAfterTheDropNeedsAnOK() async throws {
            defer { cleanUp() }
            let gate = Gate(), attempts = Attempts()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            try FileManager.default.removeItem(at: b)
            // Not there for the first look at each; there by the next.
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                let found = await HeldCheck.run(files, known: known)
                if await attempts.next() > 2 { await gate.pass() }
                return files.count > 1 ? await HeldCheck.run(files, known: known) : found
            })
            convert.stage([a, b])
            try await gate.reached()
            _ = try pdf("b", widths: [222])
            await gate.open()
            await convert.check?.value
            #expect(convert.files == [a, b])
            #expect(convert.news.unverified.keys.map(\.lastPathComponent) == ["b.pdf"])
            #expect(convert.news.needsOK)
        }

        @Test func warningsTellFilesOfTheSameNameApart() async throws {
            defer { cleanUp() }
            func report(_ place: String, _ width: CGFloat) throws -> URL {
                let url = folder.appendingPathComponent("\(place)/Report.pdf")
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: url)
                try FileManager.default.copyItem(at: try pdf("made \(width)", widths: [width]), to: url)
                return url
            }
            let convert = service()
            let university = try report("University", 100), work = try report("Work", 200)
            convert.stage([university, work])
            await convert.check?.value
            try await Task.sleep(for: .milliseconds(20))
            #expect(try report("Work", 222) == work)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.notice == "Report.pdf in Work was replaced since you dropped it; the new one will be used.")
            convert.acknowledge()
            // Taken out, it's still told apart from the one that's left.
            try FileManager.default.removeItem(at: university)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.notice == "Report.pdf in University has moved or gone, so it was taken out.")
            #expect(convert.files == [work])
        }

        @Test func namesCarryAsMuchFolderAsTheyNeed() {
            func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
            let held = [url("/A/2026/Report.pdf"), url("/B/2026/Report.pdf"), url("/C/Notes.pdf")]
            #expect(HeldNames(held).name(of: held[2]) == "Notes.pdf")
            #expect(HeldNames(held).name(of: held[0]) == "Report.pdf in /A/2026")
            #expect(HeldNames([held[0], url("/C/Report.pdf")]).name(of: held[0]) == "Report.pdf in 2026")
        }

        /// The rule said plainly, one file compared with every other: what the sorted names
        /// have to come to for any files at all.
        private func plainName(_ url: URL, among others: [URL]) -> String {
            let name = url.lastPathComponent
            let namesakes = others.filter { $0 != url && $0.lastPathComponent == name }
            guard !namesakes.isEmpty else { return name }
            let folder = url.deletingLastPathComponent()
            let clear = !namesakes.contains { $0.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent }
            return "\(name) in \(clear ? folder.lastPathComponent : (folder.path as NSString).abbreviatingWithTildeInPath)"
        }

        /// Few names and folders, so that they clash in every way: files there twice, ones
        /// that aren't among the rest, folders inside others of the same name, names that
        /// differ only in case or in how an accent is written, and the same file written
        /// another way.
        @Test func namesAreTheSameAsComparingEachWithEveryOther() {
            var random = SystemRandomNumberGenerator()
            let names = ["a.pdf", "A.pdf", "b c.pdf", "caf\u{e9}.pdf", "cafe\u{301}.pdf", "100%.pdf"]
            let folders = ["", "2026", "2026/2026", "Work", "Work/2026", "Work/./2026", "caf\u{e9}"]
            let roots = ["/A", "/B", NSHomeDirectory()]
            for _ in 0..<2_000 {
                let some = (0..<Int.random(in: 1...14, using: &random)).map { _ in
                    let path = [roots, folders, names].map { $0.randomElement(using: &random)! }.joined(separator: "/")
                    return URL(fileURLWithPath: path, isDirectory: Int.random(in: 0..<20, using: &random) == 0)
                }
                let among = Array(some.dropFirst(Int.random(in: 0...1, using: &random)))
                let sorted = HeldNames(among)
                for url in some {
                    #expect(sorted.name(of: url) == plainName(url, among: among), "\(url.path) among \(among.map(\.path))")
                }
            }
        }

        /// Drawing the panel again doesn't work the warning out again, but anything that
        /// changes what it says does.
        @Test func theWarningFollowsWhatHappens() async throws {
            defer { cleanUp() }
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, _ in
                HeldCheck(unreachable: Set(files))
            })
            func report(_ place: String) -> URL { folder.appendingPathComponent("\(place)/Report.pdf") }
            let work = report("Work"), home = report("Home")
            convert.stage([work, home])
            await convert.check?.value
            #expect(convert.notice == "2 files can't be reached right now: Report.pdf in Home, Report.pdf in Work.")
            #expect(convert.notice == "2 files can't be reached right now: Report.pdf in Home, Report.pdf in Work.")
            convert.remove(home)
            // At once, with the file it was told apart from gone.
            #expect(convert.notice == "Report.pdf can't be reached right now.")
            convert.dismiss()
            #expect(convert.notice == nil)
        }

        @Test func anUnreachableInputCannotSlipPastTheLastCheck() async throws {
            defer { cleanUp() }
            let a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                if !known.isEmpty { return HeldCheck(unreachable: [a]) }
                return await HeldCheck.run(files, known: known)
            })
            convert.stage([a])
            convert.convert(to: .png)
            await convert.job?.value
            #expect(convert.phase == .choosing)
            #expect(convert.files == [a])
            #expect(convert.news.unreachable == [a])
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        }

        @Test func removingASlowFileLetsTheOtherFinish() async throws {
            defer { cleanUp() }
            let slow = try pdf("slow", widths: [100]), local = try pdf("local", widths: [200])
            let gate = Gate()
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                if files.contains(slow) { await gate.pass() }
                return await HeldCheck.run(files, known: known)
            })
            convert.stage([slow, local])
            try await gate.reached()
            convert.remove(slow)
            convert.convert(to: .png)
            // The gate gives up before this does, and says so.
            _ = try await eventually { !convert.isConverting }
            let beforeOpening = convert.phase
            await gate.open()
            await convert.job?.value
            #expect(beforeOpening == .finished)
            #expect(convert.files == [local])
        }

        /// Which files are being looked at, how many of them at once, and what lets them go on.
        private final class Looking: @unchecked Sendable {
            private let lock = NSLock()
            private var now = 0, mostAtOnce = 0, looked: [URL] = []
            let first = DispatchSemaphore(value: 0)
            var most: Int { lock.withLock { mostAtOnce } }
            var files: [URL] { lock.withLock { looked } }
            func begin(_ file: URL) {
                lock.withLock {
                    now += 1
                    mostAtOnce = max(mostAtOnce, now)
                    looked.append(file)
                }
                first.signal()
            }
            func end() { lock.withLock { now -= 1 } }
        }

        private func many(_ count: Int) throws -> [URL] { try (0..<count).map { try file("many \($0).png") } }

        /// Each look at a disk that's asleep keeps a thread waiting, so a big drop mustn't take
        /// them all. In the order they came, and every one of them known in the end.
        @Test func aBigDropIsLookedAtAFewFilesAtATime() async throws {
            defer { cleanUp() }
            let looking = Looking(), gate = Gate(), files = try many(60)
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                guard files.count == 1 else { return await HeldCheck.run(files, known: known) }
                looking.begin(files[0])
                await gate.pass()
                defer { looking.end() }
                return await HeldCheck.run(files, known: known)
            })
            convert.stage(files)
            try await gate.reached(by: DropLook.atOnce)
            // Long enough for more to have begun, if they were going to.
            try await Task.sleep(for: .milliseconds(50))
            #expect(Set(looking.files) == Set(files.prefix(DropLook.atOnce)))
            await gate.open()
            await convert.check?.value
            #expect(looking.most == DropLook.atOnce)
            #expect(looking.files.count == files.count && Set(looking.files) == Set(files))
            #expect(convert.files == files && convert.notice == nil)
        }

        /// Before the panel has been drawn, however long that takes.
        @Test func droppedFilesAreLookedAtAtOnce() throws {
            defer { cleanUp() }
            let looking = Looking(), a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                looking.begin(files[0])
                defer { looking.end() }
                return await HeldCheck.run(files, known: known)
            })
            convert.stage([a])
            // The main thread does nothing else meanwhile.
            #expect(looking.first.wait(timeout: .now() + 60) == .success)
        }

        /// Files that have been let go of aren't looked at any more.
        @Test func closingABigDropEndsTheLooks() async throws {
            defer { cleanUp() }
            let looking = Looking(), first = Gate(), second = Gate(), files = try many(60)
            let early = Set(files.prefix(DropLook.atOnce))
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                looking.begin(files[0])
                defer { looking.end() }
                await (early.contains(files[0]) ? first : second).pass()
                return HeldCheck()
            })
            convert.stage(files)
            try await first.reached(by: DropLook.atOnce)
            let check = convert.check
            convert.dismiss()
            await first.open()
            await check?.value
            // A finished task lets go of what it held a moment after it says so.
            try await Task.sleep(for: .milliseconds(50))
            await second.open()
            try await Task.sleep(for: .milliseconds(50))
            #expect(looking.files.count <= 2 * DropLook.atOnce)
            #expect(convert.phase == .idle && convert.files.isEmpty)
        }

        /// Taken out while it was still being looked at, replaced, and dropped again: what the
        /// first look finds in the end isn't what was dropped the second time.
        @Test func aLateLookSaysNothingAboutAFileDroppedAgain() async throws {
            defer { cleanUp() }
            let gate = Gate(), attempts = Attempts()
            let a = try pdf("a", widths: [100]), b = try pdf("b", widths: [200])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                let found = await HeldCheck.run(files, known: known)
                if files == [a], known.isEmpty, await attempts.next() == 1 { await gate.pass() }
                return found
            })
            convert.stage([a, b])
            try await gate.reached()
            convert.remove(a)
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: a)
            _ = try pdf("a", widths: [222])
            convert.stage([a])
            await gate.open()
            await convert.check?.value
            #expect(convert.files == [b, a])
            #expect(convert.notice == nil)
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(try widths(convert) == [200, 222])
        }

        @Test func stopWhileCheckingReturnsBeforeTheDiskDoes() async throws {
            defer { cleanUp() }
            let gate = Gate()
            let a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                if !known.isEmpty { await gate.pass() }
                return await HeldCheck.run(files, known: known)
            })
            convert.stage([a])
            convert.convert(to: .png)
            let job = convert.job
            try await gate.reached()
            convert.stop()
            #expect(convert.phase == .choosing)
            #expect(!convert.isWorking)
            await gate.open()
            await job?.value
            #expect(convert.phase == .choosing)
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        }

        @Test func anOldCheckCannotRestoreAnAcknowledgedWarning() async throws {
            defer { cleanUp() }
            let gate = Gate(), attempts = Attempts()
            let a = try pdf("a", widths: [100])
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, checker: { files, known in
                let attempt = await attempts.next()
                var result = await HeldCheck.run(files, known: known)
                if attempt == 1 { result.found[a]?.born -= 10 }
                if attempt == 3 { await gate.pass() }
                return result
            })
            convert.stage([a])
            await convert.check?.value
            #expect(convert.news.replaced[a] != nil)
            convert.panelOpened()
            let stale = convert.check
            try await gate.reached()
            convert.acknowledge()
            await gate.open()
            await stale?.value
            #expect(convert.notice == nil)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.notice == nil)
        }

        private actor Gate {
            private(set) var waiting = 0
            private var isOpen = false
            func open() { isOpen = true }
            /// Waits until it's opened, or whoever is waiting is cancelled; never for ever,
            /// should the test end before it opens it.
            func pass() async {
                waiting += 1
                do {
                    if try await !eventually({ isOpen }) { Issue.record("the gate was never opened") }
                } catch {}
            }
            /// Waits until something is at the gate, though not for ever.
            func reached(by count: Int = 1) async throws {
                try #require(await eventually { waiting >= count }, "nothing reached the gate")
            }
        }

        /// Which files have had the look that notes what they were when they were dropped.
        private actor FirstLooks {
            private var files: Set<URL> = []
            func note(_ seen: [URL]) { files.formUnion(seen) }
            /// Waits until it's been had at `file`, though not for ever.
            func had(at file: URL) async throws {
                try #require(await eventually { files.contains(file) }, "\(file.lastPathComponent) was never looked at")
            }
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
            #expect(convert.output?.report.title == "1 of 2 converted")
            #expect(convert.output?.report.details == ["Couldn't read broken.png. It's still held."])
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
            #expect(convert.files == [a, broken] && convert.output == nil)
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
            #expect(convert.output?.place == "to in b")
        }

        @Test func aMergedPDFNeverTakesANameThatsInUse() async throws {
            defer { cleanUp() }
            let a = try pdf("Report", widths: [100]), b = try pdf("b", widths: [200])
            for name in ["Report.pdf", "Report 2.pdf", "Report 3.pdf"] { try Data("mine".utf8).write(to: out.appendingPathComponent(name)) }
            let convert = service()
            convert.panelOpened()
            convert.stage([a, b])
            convert.convert(to: .pdf)
            await convert.job?.value
            #expect(convert.results.map(\.lastPathComponent) == ["Report 4.pdf"])
            for name in ["Report.pdf", "Report 2.pdf", "Report 3.pdf"] {
                #expect(try Data(contentsOf: out.appendingPathComponent(name)) == Data("mine".utf8))
            }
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
            _ = try await eventually { convert.filesSize != nil }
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

/// When a file at the same place counts as another one.
struct FileIdentityTests {
    private let file = FileIdentity(volume: "A", device: 1, inode: 10, born: 1000, bornNanoseconds: 500_000_000)

    private func replaced(_ change: (inout FileIdentity) -> Void) -> Bool {
        var other = file
        change(&other)
        // The same from either side.
        #expect(file.isReplaced(by: other) == other.isReplaced(by: file))
        return file.isReplaced(by: other)
    }

    @Test func editsAreTheSameFile() {
        #expect(!replaced { _ in })
        // Saved as a new file with the old one's date, a few nanoseconds out.
        #expect(!replaced { $0.inode = 11; $0.bornNanoseconds += 48 })
        // The same disk, connected again.
        #expect(!replaced { $0.device = 2 })
    }

    @Test func otherFilesAreNot() {
        #expect(replaced { $0.inode = 11; $0.born += 5 })
        // A new file given a deleted one's number.
        #expect(replaced { $0.born += 5 })
        // Another disk, even with everything else alike.
        #expect(replaced { $0.volume = "B" })
        #expect(replaced { $0.volume = "B"; $0.device = 2; $0.inode = 11 })
    }

    @Test func disksWithoutAnIdentifierGoByEverythingElse() {
        var server = file
        server.volume = nil
        var again = server
        again.device = 2
        #expect(!server.isReplaced(by: again))
        // Matching dates across two disks aren't enough.
        again.inode = 11
        #expect(server.isReplaced(by: again))
    }

    @Test func datesToTheSecondArentEnough() {
        var coarse = file
        coarse.bornNanoseconds = 0
        var other = coarse
        other.inode = 11
        #expect(coarse.isReplaced(by: other))
        #expect(!coarse.isReplaced(by: coarse))
    }

    @Test func theDiskIsIdentified() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .found(let identity) = FileIdentity.lookup(url) else {
            Issue.record("not found")
            return
        }
        #expect(identity.volume != nil)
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
