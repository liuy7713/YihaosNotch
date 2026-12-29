import AppKit
import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

/// "1, 4-6" and everything else people type.
struct PageSelectionTests {
    private func pages(_ text: String, last: Int = 12) throws(PageSelection.Problem) -> [Int] {
        try PageSelection(text, last: last).pages
    }

    @Test(arguments: [
        ("1, 4-6", [1, 4, 5, 6]), ("3,1", [3, 1]), ("6-4", [6, 5, 4]), (" 4 - 6 ", [4, 5, 6]), ("1 3 5", [1, 3, 5]),
        ("2–3; 7", [2, 3, 7]), ("1，4、6", [1, 4, 6]), ("１，４－６", [1, 4, 5, 6]), ("1, ", [1]), ("5-5", [5]), ("012", [12]),
    ])
    func takesPagesInTheOrderTyped(text: String, expected: [Int]) throws {
        #expect(try pages(text) == expected)
    }

    @Test(arguments: [
        ("", PageSelection.Problem.empty), (" , ", .empty), ("4-", .unfinished), ("1, 4 -", .unfinished),
        ("two", .notAPage("two")), ("-4", .notAPage("-4")), ("1-2-3", .notAPage("1-2-3")), ("4-, 6", .notAPage("4-")),
        ("1.5", .notAPage("1.5")), ("0", .outOfRange("0", last: 12)), ("13", .outOfRange("13", last: 12)),
        ("4-13", .outOfRange("13", last: 12)), ("13-", .outOfRange("13", last: 12)),
        ("1-999999999", .outOfRange("999999999", last: 12)),
        ("99999999999999999999999", .outOfRange("99999999999999999999999", last: 12)),
        ("1-5, 3", .twice(3)), ("2, 2", .twice(2)),
    ])
    func saysWhatIsWrong(text: String, problem: PageSelection.Problem) {
        #expect(throws: problem) { try pages(text) }
    }

    /// Whatever is typed or pasted means what it did before the text was gone through once
    /// instead of with an expression that looked ahead from every space.
    @Test func readsTheSameAsBefore() {
        func before(_ text: String, last: Int) -> Result<[Int], PageSelection.Problem> {
            var plain = ""
            for character in text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text {
                if ",;、､".contains(character) || character.isWhitespace {
                    plain.append(character.isWhitespace ? " " : ",")
                } else {
                    plain.append("-‐‑‒–—−~".contains(character) ? "-" : character)
                }
            }
            plain = plain.replacing(/\ *-\ */, with: "-")
            // Without blanks beside a dash there's nothing left to go wrong in: the rest is shared.
            do { return .success(try PageSelection(plain, last: last).pages) } catch { return .failure(error) }
        }
        let pieces = ["1", "2", "3", "12", "4", "10", "0", "-", "–", "~", " ", "  ", "\n", "\t", "\u{3000}", ",", ";", "、", "，", "－", "４", "x", "\r\n"]
        for _ in 0..<20_000 {
            let text = (0..<Int.random(in: 0...12)).map { _ in pieces.randomElement()! }.joined()
            let now = Result { () throws(PageSelection.Problem) in try PageSelection(text, last: 12).pages }
            #expect(now == before(text, last: 12), "\(text.debugDescription)")
        }
    }

    /// The box is drawn on the main thread, so nothing that can be pasted may hold it up.
    @Test func aLongPasteIsReadAtOnce() {
        let long = [String(repeating: " ", count: 9_990), String(repeating: "- ", count: 4_990), String(repeating: "1-", count: 4_990),
                    String(repeating: "\n", count: 9_990), String(repeating: "１", count: 3_300), String(repeating: "x", count: 9_990),
                    String(repeating: ", ", count: 4_990), String(repeating: " ", count: 5_000_000), String(repeating: "é", count: 5_000_000)]
        for text in long {
            let took = ContinuousClock().measure { for _ in 0..<5 { _ = try? PageSelection("1," + text + "3", last: 12) } }
            #expect(took < .seconds(1), "\(text.prefix(3).debugDescription): \(took)")
        }
        #expect(throws: PageSelection.Problem.tooLong) { try pages("1," + String(repeating: " ", count: 20_000) + "3") }
        #expect(throws: Never.self) { try pages("1," + String(repeating: " ", count: 9_000) + "3") }
        // As many as anyone types: every other page of a long PDF.
        let every = stride(from: 1, to: 4_000, by: 2).map(String.init).joined(separator: ",")
        #expect(throws: Never.self) { try pages(every, last: 4_000) }
    }

    @Test func namesTheFileAfterThePages() throws {
        func suffix(_ text: String, last: Int = 40) throws -> String { try PageSelection(text, last: last).fileSuffix }
        #expect(try suffix("3") == "page 3")
        #expect(try suffix("1,4 -6") == "pages 1, 4-6")
        #expect(try suffix("6-4, 1, 2") == "pages 6-4, 1, 2")
        #expect(try suffix("3, 2") == "pages 3, 2")
        #expect(try suffix("1,3,5,7,9,11,13,15,17,19") == "10 pages")
    }

    /// Typing the name's own pages gives the same pages again.
    @Test func itsTextMeansTheSamePages() throws {
        for _ in 0..<500 {
            let pages = Array((1...12).shuffled().prefix(.random(in: 1...12)))
            let selection = try PageSelection(pages.map(String.init).joined(separator: ","), last: 12)
            #expect(selection.pages == pages)
            #expect(try PageSelection(selection.text, last: 12) == selection)
        }
    }
}

/// Real PDFs, made on the spot. Each page has its number as text.
struct SomePagesTests {
    private let own = OwnFolder("PageTests")
    private var folder: URL { own.url }

    static func page(_ text: String) throws -> PDFPage {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 20)]))
        context.textPosition = CGPoint(x: 40, y: 300)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return try #require(PDFDocument(data: data as Data)?.page(at: 0))
    }

    static func document(_ count: Int) throws -> PDFDocument {
        let pdf = PDFDocument()
        for number in 1...count { pdf.insert(try page("Page number \(number)"), at: number - 1) }
        return pdf
    }

    private func write(_ pdf: PDFDocument, _ name: String, options: [PDFDocumentWriteOption: Any] = [:]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try #require(pdf.write(to: url, withOptions: options))
        return url
    }

    private func words(_ url: URL) throws -> [String] {
        let pdf = try #require(PDFDocument(url: url))
        return (0..<pdf.pageCount).map { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    @Test func copiesThePagesInOrderAndLeavesTheFileAlone() async throws {
        let source = try write(Self.document(6), "six.pdf")
        let before = try Data(contentsOf: source)
        let selection = try PageSelection("5, 1-2", last: 6)
        let made = try await Converters.convert(source, to: .somePages, options: .init(pages: selection), into: folder) { _ in }
        #expect(made.url.lastPathComponent == "six (pages 5, 1, 2).pdf")
        #expect(try words(made.url) == ["Page number 5", "Page number 1", "Page number 2"])
        #expect(try Data(contentsOf: source) == before)
        #expect(try await Converters.pageCount(of: source) == 6)
    }

    @Test func keepsHowAPageIsTurnedAndCropped() async throws {
        let pdf = try Self.document(2)
        let crop = CGRect(x: 20, y: 30, width: 200, height: 300)
        pdf.page(at: 1)?.rotation = 90
        pdf.page(at: 1)?.setBounds(crop, for: .cropBox)
        let out = folder.appendingPathComponent("out.pdf")
        try await Converters.somePages([2], of: write(pdf, "turned.pdf"), out: out)
        let page = try #require(PDFDocument(url: out)?.page(at: 0))
        #expect(page.rotation == 90 && page.bounds(for: .cropBox) == crop)
    }

    /// People take pages out to send them: nothing of the rest may be in there.
    @Test func nothingOfTheOtherPagesGoesAlong() async throws {
        let pdf = try Self.document(3)
        // A picture of noise can't be compressed, so its size gives it away.
        var noise = (0..<400 * 400 * 4).map { _ in UInt8.random(in: 0...255) }
        let context = try #require(CGContext(data: &noise, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 1600,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let picture = NSImage(cgImage: image, size: NSSize(width: 300, height: 300))
        let pictured = try #require(PDFPage(image: picture))
        pdf.insert(pictured, at: 1)
        let first = try #require(pdf.page(at: 0))
        let inside = PDFAnnotation(bounds: CGRect(x: 40, y: 290, width: 90, height: 30), forType: .link, withProperties: nil)
        inside.action = PDFActionGoTo(destination: PDFDestination(page: pictured, at: .zero))
        first.addAnnotation(inside)
        let web = PDFAnnotation(bounds: CGRect(x: 40, y: 200, width: 90, height: 30), forType: .link, withProperties: nil)
        web.url = URL(string: "https://example.com")
        first.addAnnotation(web)
        let root = PDFOutline(), chapter = PDFOutline()
        chapter.label = "Secret chapter"
        chapter.destination = PDFDestination(page: pictured, at: .zero)
        root.insertChild(chapter, at: 0)
        pdf.outlineRoot = root
        let source = try write(pdf, "linked.pdf")
        #expect(try Data(contentsOf: source).count > 100_000)

        let out = folder.appendingPathComponent("first.pdf")
        try await Converters.somePages([1], of: source, out: out)
        #expect(try Data(contentsOf: out).count < 50_000)
        let made = try #require(PDFDocument(url: out))
        #expect(made.outlineRoot == nil)
        // Links to the web still work.
        #expect(made.page(at: 0)?.annotations.map(\.url) == [URL(string: "https://example.com")])
    }

    @Test func refusesWhatItCannotTakeWhole() async throws {
        let out = folder.appendingPathComponent("out.pdf")
        let locked = try write(Self.document(2), "locked.pdf", options: [.userPasswordOption: "a", .ownerPasswordOption: "b"])
        await #expect(throws: ConvertError.locked("locked.pdf")) { try await Converters.pageCount(of: locked) }
        await #expect(throws: ConvertError.locked("locked.pdf")) { try await Converters.somePages([1], of: locked, out: out) }
        // It had more pages when they were chosen.
        let short = try write(Self.document(2), "short.pdf")
        await #expect(throws: ConvertError.failed("short.pdf")) { try await Converters.somePages([1, 3], of: short, out: out) }
        let words = folder.appendingPathComponent("words.pdf")
        try Data("not a PDF".utf8).write(to: words)
        await #expect(throws: ConvertError.unreadable("words.pdf")) { try await Converters.pageCount(of: words) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}

/// The box itself.
@MainActor
final class PagePickerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Picker-\(UUID().uuidString)")
    private let file: URL

    init() throws {
        file = folder.appendingPathComponent("Lease.pdf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("12 pages".utf8).write(to: file)
        try Data("99 pages".utf8).write(to: folder.appendingPathComponent("Slow.pdf"))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// As if the PDF had been saved again with other pages: not another file in its place.
    private func edit(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func reopen(_ picker: PagePicker) async {
        picker.open(file)
        await picker.check?.value
        await picker.counting?.value
    }

    @Test func whatWasTypedIsThereAgain() async {
        let picker = PagePicker { _ in 12 }
        await reopen(picker)
        picker.draft = "1, 4-"
        #expect(picker.submit() == nil && picker.message.needsLook)
        picker.panelClosed()
        #expect(!picker.isOpen && !picker.wantsKeyboard)
        picker.open(file)
        // Not shown or used until the file has been looked at.
        #expect(picker.isChecking && picker.selection == nil && picker.submit() == nil)
        picker.panelClosed()
        await reopen(picker)
        #expect(picker.draft == "1, 4-" && !picker.isChecking && !picker.message.needsLook && picker.wantsKeyboard)
        picker.draft = "1, 4-6"
        #expect(picker.submit()?.selection.pages == [1, 4, 5, 6])
        // Back forgets it, and so does another file.
        picker.close()
        await reopen(picker)
        #expect(picker.draft.isEmpty)
        picker.draft = "2"
        picker.panelClosed()
        picker.open(folder.appendingPathComponent("Slow.pdf"))
        #expect(picker.draft.isEmpty)
    }

    @Test func closingThePanelDoesNotStopTheCount() async {
        let picker = PagePicker { _ in try await Task.sleep(for: .milliseconds(50)); return 12 }
        picker.open(file)
        picker.draft = "3"
        picker.panelClosed()
        picker.open(file)
        await picker.counting?.value
        #expect(picker.submit()?.selection.pages == [3])
    }

    @Test func anEditedFileIsCountedAgain() async throws {
        let picker = PagePicker { url in Int(try String(contentsOf: url, encoding: .utf8).prefix(2)) ?? 0 }
        await reopen(picker)
        #expect(picker.count == 12)
        picker.draft = "12"
        picker.panelClosed()
        try edit("11 pages")
        await reopen(picker)
        #expect(picker.isOpen && picker.count == 11 && picker.draft.isEmpty)
        #expect(picker.message.text.hasPrefix("The file has changed since. It has 11 pages."))
    }

    /// The box is empty while the file is looked at. What's typed then is new, so it stays.
    @Test(arguments: [false, true]) func whatIsTypedDuringTheLookStays(isEdited: Bool) async throws {
        let picker = PagePicker(counter: { _ in 12 }, isCurrent: { try? await Task.sleep(for: .milliseconds(50)); return await $0.isCurrent($1) })
        await reopen(picker)
        picker.draft = "1, 4-6"
        picker.panelClosed()
        if isEdited { try edit("11 pages") }
        picker.open(file)
        #expect(picker.typed.isEmpty && picker.isChecking)
        picker.typed = ""
        #expect(picker.draft == "1, 4-6")
        picker.typed = "2"
        #expect(picker.typed == "2" && picker.submit() == nil)
        await picker.check?.value
        await picker.counting?.value
        #expect(picker.typed == "2" && !picker.hasChanged && picker.submit()?.selection.pages == [2])
    }

    @Test func backInSightItLooksAgain() async throws {
        let picker = PagePicker { _ in 12 }
        picker.open(file)
        picker.appeared()
        #expect(!picker.isChecking)
        await picker.counting?.value
        picker.draft = "1"
        try edit("11 pages")
        picker.hidden()
        picker.appeared()
        await picker.check?.value
        #expect(picker.typed.isEmpty && picker.hasChanged)
    }

    @Test func aFileThatChangesAsItIsCountedHasNoCount() async throws {
        let picker = PagePicker(counter: { _ in 12 }, isCurrent: { _, _ in false })
        await reopen(picker)
        #expect(picker.count == nil && picker.failure != nil)
        picker.draft = "1"
        #expect(picker.submit() == nil)
    }

    @Test func saysHowManyAndWhatIsWrong() async {
        let picker = PagePicker { _ in 12 }
        picker.open(file)
        #expect(picker.isOpen && picker.wantsKeyboard && picker.selection == nil)
        #expect(picker.message.text == "Counting the pages…")
        await picker.counting?.value
        #expect(picker.message == ("It has 12 pages. Type the ones you want, in the order you want them.", false))
        picker.draft = "1, 4-6"
        #expect(picker.message == ("A new PDF with 4 pages of 12, in this order.", false))
        #expect(picker.submit()?.selection.pages == [1, 4, 5, 6])
        // Still being typed, so nothing's wrong until Return.
        picker.draft = "1, 4-"
        #expect(!picker.message.needsLook)
        #expect(picker.submit() == nil)
        #expect(picker.message.needsLook)
        picker.draft = "1, 4-1"
        #expect(picker.message == ("Page 1 is in there twice.", true))
        picker.draft = "14"
        #expect(picker.message == ("There's no page 14. It has 12 pages.", true))
    }

    /// What isn't a page is only quoted in part, and a file or a book pasted by mistake isn't at all.
    @Test func aLongPasteIsNotShownWhole() async {
        let picker = PagePicker { _ in 12 }
        await reopen(picker)
        picker.draft = String(repeating: "abc", count: 100)
        #expect(picker.message.needsLook && picker.message.text.count < 80)
        picker.draft = String(repeating: "9", count: 300)
        #expect(picker.message.needsLook && picker.message.text.count < 80)
        picker.draft = String(repeating: "1, 2 ", count: 100_000)
        #expect(picker.message == ("That's too long to be pages. Type them like 1, 4-6.", true) && picker.submit() == nil)
    }

    /// The count and the version it's of are from one look at the file, even if it's another
    /// while that look lasts, and back again after it.
    @Test func theCountIsOfTheVersionItSays() async throws {
        let live = file
        let picker = PagePicker { url in
            #expect(url != live && url.lastPathComponent == live.lastPathComponent)
            // Written over in place while it's being counted.
            try! Data("11 pages".utf8).write(to: live)
            defer { try! Data("12 pages".utf8).write(to: live) }
            return Int(try String(contentsOf: url, encoding: .utf8).prefix(2)) ?? 0
        }
        try edit("12 pages")
        picker.open(file)
        await picker.counting?.value
        #expect(picker.count == 12 && picker.failure == nil)
    }

    @Test func aSlowCountIsNeverTakenForTheNextFile() async {
        let picker = PagePicker { url in
            if url.lastPathComponent == "Slow.pdf" { try? await Task.sleep(for: .milliseconds(80)); return 99 }
            return 3
        }
        picker.open(folder.appendingPathComponent("Slow.pdf"))
        let slow = picker.counting
        picker.open(file)
        await picker.counting?.value
        await slow?.value
        #expect(picker.count == 3)
    }

    @Test func saysWhyPagesCannotBeChosen() async {
        let picker = PagePicker { _ in throw ConvertError.locked("Lease.pdf") }
        picker.open(file)
        await picker.counting?.value
        picker.draft = "1"
        #expect(picker.selection == nil && picker.submit() == nil)
        #expect(picker.message == ("Lease.pdf is password-protected.", true))
    }

    @Test func givesTheKeyboardBack() {
        let picker = PagePicker { _ in 3 }
        var released = 0
        picker.releaseKeyboard = { released += 1 }
        picker.close()
        #expect(released == 0)
        picker.open(file)
        #expect(released == 0)
        picker.hidden()
        #expect(released == 1 && picker.isOpen && !picker.wantsKeyboard)
        picker.close()
        #expect(released == 2 && !picker.isOpen)
    }
}

extension ConvertServiceSuites {
    /// The pages chosen, from the drop to the file that's saved.
    @MainActor
    @Suite(.serialized)
    final class PickPagesTests {
        private let folder: URL
        private let settings = AppSettings.shared
        private let saved: (SaveLocation, String, Bool)

        init() throws {
            saved = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("PickPages-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("out"), withIntermediateDirectories: true)
            settings.convertDropEnabled = true
            settings.convertSaveLocation = .folder
            settings.convertFolder = folder.appendingPathComponent("out").path
        }

        /// Every test ends with this.
        private func cleanUp() {
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = saved
            try? FileManager.default.removeItem(at: folder)
        }

        private func pdf(_ name: String, pages: Int) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try #require(SomePagesTests.document(pages).write(to: url))
            return url
        }

        @Test func makesThePDFAndRemembersNoFormat() async throws {
            defer { cleanUp() }
            let key = "convertLastTarget.pdf"
            // Another run of the tests on this Mac shares these settings and may put another format
            // there meanwhile, but never this one.
            UserDefaults.standard.set(ConvertTarget.pdf.rawValue, forKey: key)
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            convert.panelOpened()
            convert.stage([try pdf("Lease.pdf", pages: 5)])
            #expect(convert.canPickPages && !convert.targets.contains(.somePages))
            convert.pickPages()
            await convert.picker.counting?.value
            convert.picker.draft = "9"
            convert.takePages()
            #expect(convert.phase == .choosing && convert.picker.isOpen)
            convert.picker.draft = "4-5, 1"
            convert.takePages()
            #expect(convert.isConverting && !convert.picker.isOpen)
            await convert.job?.value
            #expect(convert.phase == .finished)
            #expect(convert.results.map(\.lastPathComponent) == ["Lease (pages 4, 5, 1).pdf"])
            #expect(convert.output?.report.title == "PDF saved")
            #expect(convert.output?.dragLabel == "Drag PDF")
            #expect(UserDefaults.standard.string(forKey: key) != ConvertTarget.somePages.rawValue)
        }

        @Test func whatWasTypedGoesWithTheFile() async throws {
            defer { cleanUp() }
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            convert.panelOpened()
            let first = try pdf("a.pdf", pages: 2), second = try pdf("b.pdf", pages: 3)
            convert.stage([first])
            convert.pickPages()
            convert.picker.draft = "1"
            // One more file: whose pages wouldn't be clear.
            convert.stage([second])
            #expect(!convert.picker.isOpen && !convert.canPickPages)
            convert.pickPages()
            #expect(!convert.picker.isOpen)
            convert.remove(second)
            convert.pickPages()
            #expect(convert.picker.isOpen && convert.picker.draft.isEmpty)
            await convert.picker.counting?.value
            convert.picker.draft = "2"
            convert.panelClosed()
            #expect(!convert.picker.isOpen && convert.isHolding)
            convert.panelOpened()
            await convert.check?.value
            convert.pickPages()
            await convert.picker.check?.value
            #expect(convert.picker.isOpen && convert.picker.draft == "2")
            convert.dismiss()
            #expect(!convert.picker.isOpen && !convert.isHolding && convert.picker.draft.isEmpty)
        }

        /// The same file, saved again with its pages in another order: "1" isn't what was chosen.
        @Test func pagesOfAnEditedFileAreNotTaken() async throws {
            defer { cleanUp() }
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            convert.panelOpened()
            let file = try pdf("a.pdf", pages: 3)
            convert.stage([file])
            await convert.check?.value
            convert.pickPages()
            await convert.picker.counting?.value
            convert.picker.draft = "1"
            let document = try #require(PDFDocument(url: file))
            document.exchangePage(at: 0, withPageAt: 2)
            let edited = try #require(document.dataRepresentation())
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: edited)
            try handle.close()
            convert.takePages()
            await convert.job?.value
            #expect(!convert.news.needsOK && convert.results.isEmpty)
            #expect(convert.phase == .failed(ConvertError.changed("a.pdf").description))
            // Picked again, it's the new first page.
            convert.pickPages()
            await convert.picker.counting?.value
            convert.picker.draft = "1"
            convert.takePages()
            await convert.job?.value
            let made = try #require(convert.results.first)
            #expect(PDFDocument(url: made)?.page(at: 0)?.string?.contains("Page number 3") == true)
        }

        /// A drop that's turned away changes nothing about the file that's held.
        @Test func aDropTurnedAwayIsNotAReplacement() async throws {
            defer { cleanUp() }
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            convert.panelOpened()
            convert.stage([try pdf("a.pdf", pages: 2)])
            await convert.check?.value
            var replaced = 0
            convert.onFilesReplaced = { replaced += 1 }
            let other = folder.appendingPathComponent("other.xyz")
            try Data("x".utf8).write(to: other)
            convert.stage([other])
            #expect(convert.files.count == 1 && replaced == 0)
        }

        /// Another file in its place has other pages.
        @Test func aReplacedFileClosesTheBox() async throws {
            defer { cleanUp() }
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            convert.panelOpened()
            let file = try pdf("a.pdf", pages: 2)
            convert.stage([file])
            await convert.check?.value
            convert.pickPages()
            try await Task.sleep(for: .milliseconds(20))
            try FileManager.default.removeItem(at: file)
            _ = try pdf("a.pdf", pages: 3)
            convert.panelOpened()
            await convert.check?.value
            #expect(convert.news.needsOK && !convert.picker.isOpen)
            convert.pickPages()
            #expect(!convert.picker.isOpen)
        }
    }
}
