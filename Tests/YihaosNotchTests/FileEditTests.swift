import AppKit
import AVFoundation
import Foundation
import ImageIO
import os
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Text from pictures, cut-outs and smaller videos, on files made on the spot.
struct FileEditTests {
    private let own = OwnFolder("FileEditTests")
    private var folder: URL { own.url }

    private func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()!
    }

    /// A photo of a page with these lines on it.
    private func page(_ lines: [String]) -> CGImage {
        bitmap(1240, 900) { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: NSPoint(x: 100, y: 700 - index * 120), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black,
                ])
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func save(_ image: CGImage, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    // MARK: Text

    @Test func textIsReadFromPhotosAndScansInEnglishAndChinese() async throws {
        let photo = try save(page(["The harbour opens at six.", "每周三可以远程办公。"]), "sign.png")
        let made = try await Converters.convert(photo, to: .text, options: .init(), into: folder) { _ in }
        let text = try String(contentsOf: made.url, encoding: .utf8)
        #expect(made.url.lastPathComponent == "sign.txt")
        #expect(text.contains("The harbour opens at six."))
        #expect(text.contains("每周三可以远程办公"))
        // What was missed can't be seen in it.
        #expect(made.note == .init(kind: .readFromPictures, text: TextReading.reminder))
        #expect(made.note?.needsLook == false)

        // One page with text in the file, then a scan of one.
        let printed = folder.appendingPathComponent("printed.pdf")
        try await MainActor.run {
            try TextSystem.printPDF(NSAttributedString(string: "Typed on a computer."), to: printed, name: "printed")
        }
        let both = folder.appendingPathComponent("both.pdf")
        try await Converters.combinedPDF([printed, photo], out: both, stripLocation: true)
        let read = try await Converters.convert(both, to: .text, options: .init(), into: folder) { _ in }
        let words = try String(contentsOf: read.url, encoding: .utf8)
        #expect(words.hasPrefix("Typed on a computer."))
        #expect(words.contains("The harbour opens at six."))
        #expect(read.note == made.note)

        // Nothing to read, so it's exactly the file's own text, and there's nothing to say.
        let own = try await Converters.convert(printed, to: .text, options: .init(), into: folder) { _ in }
        #expect(own.note == nil)
    }

    /// That it may be damaged still comes first, and as a warning.
    @Test func aScanThatCantBeCheckedSaysSoWithItsText() async throws {
        let image = page(["The harbour opens at six."])
        let gray = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        gray.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Laid out by hand: one strip of the page, and a second one said to be there.
        var data = Data([0x49, 0x49, 42, 0])
        func add(_ value: Int, _ count: Int) { data += (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let size = image.width * image.height
        add(8 + size + 16, 4)
        data += Data(bytes: try #require(gray.data), count: size)
        for value in [8, 8, size, size] { add(value, 4) }
        let fields = [(256, 1, image.width), (257, 1, image.height), (258, 1, 8), (259, 1, 1), (262, 1, 1), (273, 2, 8 + size),
                      (277, 1, 1), (278, 1, image.height), (279, 2, 8 + size + 8)]
        add(fields.count, 2)
        for (tag, count, value) in fields { add(tag, 2); add(4, 2); add(count, 4); add(value, 4) }
        add(0, 4)
        let scan = folder.appendingPathComponent("odd.tiff")
        try data.write(to: scan)

        let made = try await Converters.convert(scan, to: .text, options: .init(), into: folder) { _ in }
        #expect(try String(contentsOf: made.url, encoding: .utf8).contains("The harbour opens at six."))
        #expect(made.note == .init(kind: .unchecked, text: "Its pages couldn't be checked for damage, so make sure nothing's missing. "
            + TextReading.reminder))
        #expect(made.note?.needsLook == true)
    }

    /// A PDF page with a picture over all of it and `footer` as real text at the bottom, and
    /// maybe a page left blank. (Which is looked at too, and that takes a while on GitHub, so
    /// most only have it with `EVERY_CASE=1`.)
    private func makeStamped(_ name: String, picture: CGImage, footer: String, thenABlank: Bool = everyCase) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 620, height: 500)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.draw(picture, in: CGRect(x: 0, y: 70, width: 620, height: 430))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (footer as NSString).draw(at: NSPoint(x: 50, y: 15), withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        if thenABlank {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    @Test func aScanWithATypedFooterIsStillRead() async throws {
        let scan = try makeStamped("scan.pdf", picture: page(["The harbour opens at six.", "Boats leave from the north pier."]),
                                   footer: "Archive copy, page 1", thenABlank: true)
        #expect(PDFDocument(url: scan)?.string?.contains("harbour") == false)
        let read = try await TextReading.pages(of: scan) { _ in }
        #expect(read.scanned == [0])
        // The blank page is there, and isn't taken for a damaged one.
        #expect(read.pages.count == 2 && read.pages[1].isEmpty)
        for words in ["The harbour opens at six.", "Boats leave from the north pier.", "Archive copy"] {
            #expect(read.pages[0].contains(words))
        }

        // Asking about it goes by the same words, and knows where they're from.
        let asked = FileText(pages: read.pages, scanned: read.scanned)
        #expect(asked.isFromScan && asked.closest(to: "When does the harbour open?")?.text.contains("six") == true)

        // A picture with nothing to read in it: the page's own words, as they are.
        let plain = bitmap(1240, 900) { $0.setFillColor(gray: 0.6, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 1240, height: 900)) }
        let poster = try makeStamped("poster.pdf", picture: plain, footer: "Archive copy, page 1")
        let out = folder.appendingPathComponent("poster.txt")
        #expect(try await TextReading.pdf(poster, out: out) { _ in } == nil)
        #expect(try String(contentsOf: out, encoding: .utf8) == "Archive copy, page 1\n")
    }

    /// Too little to outweigh the typed text, and just what mustn't go missing.
    @Test func aShortScannedAmountBesideTypedTextIsKept() async throws {
        let footer = "Archive copy, page 1 of 3, kept by the harbour office"
        let bill = try makeStamped("bill.pdf", picture: page(["Total £750"]), footer: footer)
        let read = try await TextReading.pages(of: bill) { _ in }
        #expect(read.scanned == [0])
        // The typed text stays exactly as it is, once.
        #expect(read.pages[0].hasPrefix(footer))
        #expect(read.pages[0].contains("Total £750"))
        #expect(read.pages[0].components(separatedBy: "Archive").count == 2)
    }

    @Test func onlyWhatThePageDoesntSayItselfIsAdded() {
        func added(_ own: String, _ read: String) -> String { TextReading.linesMissing(from: own, in: read) }
        #expect(added("Archive copy, page 1", "Total £750\nArchive copy, page 1") == "Total £750")
        // Broken differently, but the same.
        #expect(added("Kept by the harbour office", "Kept by the harbour\noffice") == "")
        #expect(added("Kept by the\nharbour office\nRent £750", "Kept by the harbour\noffice\nRent\n£750") == "")
        #expect(added("The ofﬁce – “open”", "The office - \"open\"") == "")
        // Misread: there twice, rather than guessing which is right.
        #expect(added("Kept by the harbour office", "Kept by the harhour office") == "Kept by the harhour office")
        #expect(added("每周三可以远程办公。", "每周三可以远\n程办公") == "")
        #expect(added("Rent is £1,150.00 a month.", "Rent is £1,150.00 a month") == "")
        // Nearly the same, but for the number.
        #expect(added("Total £950", "Total £750") == "Total £750")
        #expect(added("Page 1", "Page 1\n———\n|") == "")
        // Which may be a minus, whatever it's beside.
        #expect(added("Balance 750", "Balance 750\n—") == "Balance 750\n—")
        // The currency on a line of its own too.
        for sign in ["-", "−"] { #expect(added("Balance\nUSD 750", "Balance\n\(sign)\nUSD\n750") == "Balance\n\(sign)\nUSD\n750") }
        #expect(TextReading.joining(own: "Invoice", apart: "Invoice", seen: "", read: "-\n£\n750").contains("-\n£\n750"))
        // A minus beside a figure with letters in it, and a figure under another name.
        #expect(added("Balance\nUSD 750", "Balance\n-\nUSD 750").contains("-\nUSD 750"))
        #expect(added("Balance\n750 GBP", "Balance\n750 GBP\n-").contains("750 GBP\n-"))
        #expect(added("Rent\nUSD 750", "Total\nUSD 750") == "Total\nUSD 750")
        // The mark is new, the line it's about isn't: both are said, or it'd be about another.
        for mark in ["-", "£", "USD"] { #expect(added("Rent 750", "\(mark)\nRent 750") == "\(mark)\nRent 750") }
        #expect(added("-\nRent 750", "-\nTotal 950") == "-\nTotal 950")
        #expect(added("Page 1", "") == "")

        // Nor does typed text go when the picture says more but misses it.
        let body = String(repeating: "The harbour opens at six. ", count: 5)
        #expect(TextReading.joining(own: "Invoice 2041", read: body) == body + "\nInvoice 2041")
        #expect(TextReading.joining(own: "Page 1", read: "") == "Page 1")
        #expect(TextReading.joining(own: "", read: "") == "")
    }

    @Test func linesThatDifferInSubstanceAreBothKept() {
        for (typed, extra) in [
            ("Total £750", "Total £7.50"), ("Total £7.50", "Total £750"), ("Total 50", "Total .50"),
            ("Balance £750", "Balance -£750"), ("Balance -£750", "Balance £750"),
            ("Balance £750", "Balance −£750"), ("Balance £750", "Balance (£750)"), ("Total £750", "Total €750"),
            ("Payment approved", "Payment not approved"), ("Payment not approved", "Payment approved"),
            ("Not approved", "approved"), ("不同意", "同意"), ("Weight 10 kg", "Weight 10 g"),
            ("Invoice 750\nTotal £950", "Total £750"), ("Unit 1 50", "Unit 150"),
        ] {
            // The picture shows the typed text too, before or after, or misses it.
            for read in [extra + "\n" + typed, typed + "\n" + extra, extra] {
                let lines = TextReading.joining(own: typed, read: read).components(separatedBy: "\n")
                #expect(lines.contains(extra), "\(extra) beside \(typed)")
                for line in typed.components(separatedBy: "\n") { #expect(lines.contains(line)) }
            }
        }
        // An amount below its name isn't the same one below another.
        #expect(TextReading.linesMissing(from: "Invoice\n750", in: "Total\n750") == "Total\n750")
        #expect(TextReading.linesMissing(from: "Balance\n£750", in: "Balance\n-\n£750") == "Balance\n-\n£750")
        #expect(TextReading.linesMissing(from: "Balance\n£750", in: "Balance\n£750\n-") == "Balance\n£750\n-")
        #expect(TextReading.linesMissing(from: "号码１５０", in: "号码１ ５０") == "号码１ ５０")
        // Each line is there, but not beside the same ones.
        #expect(TextReading.linesMissing(from: "Deposit\nNo\nPets\nYes", in: "Deposit\nYes\nPets\nNo") == "Deposit\nYes\nPets\nNo")
        // Said twice is there twice.
        #expect(TextReading.linesMissing(from: "Paid £750", in: "Paid £750\nPaid £750") == "Paid £750")
    }

    /// Lines wrapped differently mustn't count one of the page's own lines twice.
    @Test func aLineIsOnlyLeftOutForOneOfThePagesOwn() {
        for (typed, scan, word, times) in [
            ("March\nRent £750\nPaid", "Rent £750\nMarch Rent £750 Paid", "£750", 2),
            ("March\nRent £750\nPaid", "March Rent £750 Paid\nRent £750", "£750", 2),
            ("March rent\n£750\nPaid", "March rent £750\nMarch rent £750 Paid", "£750", 2),
            ("Payment is not\napproved", "approved\nPayment is not approved", "approved", 2),
        ] {
            let joined = TextReading.joining(own: typed, read: scan)
            #expect(joined.components(separatedBy: word).count - 1 == times, "\(joined)")
        }
    }

    /// Whatever the page and the picture say, and wherever each breaks its lines.
    @Test func noWordIsEverLostWithoutSayingSo() {
        var state: UInt64 = 20_261_224
        func random(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % count
        }
        let vocabulary = ["Rent", "Paid", "not", "£750", "£7.50", "-£750", "750", "-", "March.", "同意"]
        func broken(_ words: [String]) -> String {
            words.enumerated().map { $0 == 0 ? $1 : (random(2) == 0 ? "\n" : " ") + $1 }.joined()
        }
        func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
        func counts(_ words: [String]) -> [String: Int] { Dictionary(words.map { ($0, 1) }, uniquingKeysWith: +) }
        var unchanged = 0
        let pages = everyCase ? 20_000 : 4000
        for _ in 0..<pages {
            let own = (0..<1 + random(7)).map { _ in vocabulary[random(vocabulary.count)] }
            var read = own
            // Up to three changes: a word more, less or different, or two parts swapped.
            for _ in 0..<random(4) where !read.isEmpty {
                let at = random(read.count)
                switch random(4) {
                case 0: read.insert(vocabulary[random(vocabulary.count)], at: at)
                case 1: read.remove(at: at)
                case 2: read[at] = vocabulary[random(vocabulary.count)]
                default: read = Array(read[at...] + read[..<at])
                }
            }
            let typed = broken(own), scan = broken(read)
            let joined = TextReading.joining(own: typed, read: scan)
            let have = counts(words(joined))
            // A dash on its own may be a rule, and is only kept beside an amount.
            for (word, count) in Array(counts(own)) + Array(counts(read)) where word != "-" {
                #expect(have[word, default: 0] >= count, "\(word): \(typed.debugDescription) and \(scan.debugDescription)")
            }
            if joined == typed {
                unchanged += 1
                let own = own.filter { $0 != "-" }, read = read.filter { $0 != "-" }
                let inOnePiece = read.isEmpty || (0..<max(0, own.count - read.count + 1)).contains {
                    Array(own[$0..<$0 + read.count]) == read
                }
                #expect(inOnePiece, "\(typed.debugDescription) and \(scan.debugDescription)")
            }
        }
        // And what's the same isn't always said again.
        #expect(unchanged > pages / 10)
    }

    /// The whole way, from a page that says one thing in type and another in its picture.
    @Test func aScannedAmountThatContradictsTheTypedOneIsKeptAndSaidSo() async throws {
        let page = page(["Total £7.50", "Balance -£750", "Payment not approved"])
        let bill = try makeStamped("contradicting.pdf", picture: page, footer: "Total £750", thenABlank: true)
        let made = try await Converters.convert(bill, to: .text, options: .init(), into: folder) { _ in }
        #expect(made.note?.text == TextReading.reminder)
        let said = ["Total £7.50", "Balance -£750", "Payment not approved", "Total £750"]
        let saved = try String(contentsOf: made.url, encoding: .utf8).components(separatedBy: .newlines)
        for line in said { #expect(saved.contains(line), "\(line) in \(saved)") }

        // Asking about such a page: the model gets both readings, the answer's own line is the
        // one shown, and it's known to be partly a scan.
        let text = try await AskReading.text(of: bill) { _ in }
        #expect(text.isFromScan)
        for (reply, line) in [("£7.50", "Total £7.50"), ("£750", "Total £750"), ("The payment is not approved.", "Payment not approved")] {
            let model = FakeModel { _, _ in reply }
            let answer = try await Asker(model: model).answer("How much is the total, and is the payment approved?", from: text)
            let prompt = try #require(model.prompts.first)
            for read in said { #expect(prompt.components(separatedBy: .newlines).contains(read), "\(read) in \(prompt)") }
            #expect(answer.text == reply && answer.line?.text == line)
            #expect(answer.line?.page == 1)
        }
    }

    private enum Shape: CaseIterable { case plain, turned, cropped, form, pattern }

    /// A typed bill in small print, with a picture at the top that has words in it.
    private func makeBill(_ shape: Shape, picture: CGImage) throws -> URL {
        let url = folder.appendingPathComponent("\(shape).pdf")
        var box = CGRect(x: 0, y: 0, width: 600, height: 800)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let place = CGRect(x: 60, y: 440, width: 480, height: 348)
        switch shape {
        case .form:
            let layer = try #require(CGLayer(context, size: place.size, auxiliaryInfo: nil))
            try #require(layer.context).draw(picture, in: CGRect(origin: .zero, size: place.size))
            context.draw(layer, in: place)
        case .pattern:
            context.draw(picture, in: place)
            context.saveGState()
            context.clip(to: CGRect(x: 60, y: 20, width: 480, height: 20))
            context.draw(bitmap(8, 8) { _ in }, in: CGRect(x: 0, y: 0, width: 8, height: 8), byTiling: true)
            context.restoreGState()
        default: context.draw(picture, in: place)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in Self.bill.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 80, y: 380 - index * 30), withAttributes: [
                .font: NSFont(name: "Times New Roman", size: 8)!,
            ])
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        guard shape == .turned || shape == .cropped else { return url }
        let pdf = try #require(PDFDocument(url: url)), page = try #require(pdf.page(at: 0))
        if shape == .turned { page.rotation = 90 } else {
            page.setBounds(CGRect(x: 50, y: 40, width: 500, height: 755), for: .cropBox)
        }
        let changed = folder.appendingPathComponent("\(shape) changed.pdf")
        #expect(pdf.write(to: changed))
        return changed
    }

    private static let bill = ["Boat storage, March £1,150.00", "Discount -£50.00", "Total £1,100.00"]

    /// Reading typed text again from a picture of the page would add misread copies.
    @Test(arguments: Shape.allCases) private func typedTextBesideAPictureIsntReadAgain(_ shape: Shape) async throws {
        let bill = try makeBill(shape, picture: page(["Paid £7.50", "Not approved"]))
        let read = try await TextReading.pages(of: bill) { _ in }
        #expect(read.scanned == [0])
        let expected = (Self.bill + ["Paid £7.50", "Not approved"]).joined(separator: "\n")
        // With a pattern it isn't certain where every picture is, so all of it is read.
        if shape == .pattern {
            for line in Self.bill + ["Paid £7.50", "Not approved"] { #expect(read.pages[0].contains(line)) }
        } else {
            #expect(read.pages[0] == expected)
        }
        // A photo without words changes nothing, and there's nothing to say.
        let plain = bitmap(1240, 900) { $0.setFillColor(gray: 0.6, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 1240, height: 900)) }
        if shape == .plain || everyCase && shape != .pattern {
            let photo = try await TextReading.pages(of: try makeBill(shape, picture: plain)) { _ in }
            #expect(photo.scanned.isEmpty && photo.pages[0] == Self.bill.joined(separator: "\n"))
        }
    }

    /// A scan made searchable: a picture with hidden text over it.
    private func makeSearchable(_ name: String, scan: [String], hidden: [String]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 620, height: 450)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.draw(page(scan), in: box)
        context.setTextDrawingMode(.invisible)
        for (index, line) in hidden.enumerated() {
            context.textPosition = CGPoint(x: 50, y: 350 - index * 60)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [
                .font: NSFont.systemFont(ofSize: 20),
            ])), context)
        }
        context.endPDFPage()
        context.closePDF()
        return url
    }

    @Test func aScanIsReadEvenUnderItsOwnHiddenText() async throws {
        let misread = try makeSearchable("misread.pdf", scan: ["Total £7.50", "Payment not approved"],
                                         hidden: ["Total £750", "Payment approved"])
        let read = try await TextReading.pages(of: misread) { _ in }
        #expect(read.scanned == [0])
        #expect(read.pages[0] == "Total £750\nPayment approved\nTotal £7.50\nPayment not approved")

        // The same amount twice, with lines broken elsewhere, as saved.
        let bill = try makeSearchable("rent.pdf", scan: ["Rent £750", "March Rent £750 Paid"], hidden: ["March", "Rent £750", "Paid"])
        let made = try await Converters.convert(bill, to: .text, options: .init(), into: folder) { _ in }
        #expect(made.note != nil)
        #expect(try String(contentsOf: made.url, encoding: .utf8).components(separatedBy: "£750").count == 3)

        // Hidden text that's right leaves nothing to add.
        let right = try makeSearchable("right.pdf", scan: ["Total £7.50", "Payment not approved"],
                                       hidden: ["Total £7.50", "Payment not approved"])
        #expect(try await TextReading.pages(of: right) { _ in }.scanned.isEmpty)
    }

    /// The model is given an amount as often as the scan has it, wherever its lines break.
    @Test(arguments: [
        (["Rent £750", "March Rent £750 Paid"], ["March", "Rent £750", "Paid"]),
        (["March Rent £750 Paid", "Rent £750"], ["March", "Rent £750", "Paid"]),
        (["Rent £750", "March Rent £750 Paid"], ["March Rent", "£750", "Paid"]),
    ])
    func askingAboutARepeatedAmountSeesItEachTime(scan: [String], hidden: [String]) async throws {
        let bill = try makeSearchable("rent-\(UUID().uuidString).pdf", scan: scan, hidden: hidden)
        let text = try await AskReading.text(of: bill) { _ in }
        #expect(text.isFromScan)
        let model = FakeModel { _, _ in "The rent is £750." }
        let answer = try await Asker(model: model).answer("How much is the rent?", from: text)
        let prompt = try #require(model.prompts.first)
        #expect(prompt.components(separatedBy: "£750").count - 1 >= 2, "\(prompt)")
        #expect(prompt.contains("Paid"))
        #expect(answer.line?.text.contains("£750") == true)
    }

    /// A typed line that's clear of the picture isn't the one in the picture.
    @Test func whatAPictureSaysIsKeptBesideTheSameWordsInType() async throws {
        let bill = try makeStamped("same.pdf", picture: page(["Rent £750", "Approved"]), footer: "Rent £750\nPayment is not\nApproved")
        let read = try await TextReading.pages(of: bill) { _ in }
        #expect(read.scanned == [0])
        #expect(read.pages[0].components(separatedBy: "Rent £750").count == 3, "\(read.pages[0])")
        #expect(read.pages[0].components(separatedBy: "Approved").count == 3, "\(read.pages[0])")
    }

    @Test func typedTextIsOnlyLeftUnreadWhereNothingElseIs() throws {
        let plain = bitmap(1240, 900) { _ in }
        let url = try makeStamped("office.pdf", picture: plain, footer: "The office is offering\nfine coffee")
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let typed = TypedText(on: page)
        guard #available(macOS 26, *) else {
            // macOS 15 gives both lines as one, after a space, and not where each letter is. So all
            // of it may be in the picture, which is the careful answer, and none of it is lost.
            #expect(typed.apart.isEmpty && typed.seen.split(separator: " ") == ["The", "office", "is", "offering", "fine", "coffee"], "\(typed)")
            return
        }
        #expect(typed.apart == "The office is offering\nfine coffee" && typed.seen.isEmpty, "\(typed)")
        // A stamp or a signature on the second line, which may be a picture.
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 60, y: 16, width: 40, height: 8), forType: .stamp, withProperties: nil))
        let stamped = TypedText(on: page)
        #expect(stamped.apart == "The office is offering" && stamped.seen == "fine coffee", "\(stamped)")
    }

    /// Only when there's nothing but pictures to see can a page be drawn as coarsely as they are.
    @Test func aPageKnowsHowSharpItsPicturesAre() throws {
        func sharpest(_ name: String = UUID().uuidString, stamped: Bool = false, _ draw: (CGContext, CGRect) -> Void) throws -> CGFloat? {
            let url = folder.appendingPathComponent("\(name).pdf")
            var box = CGRect(x: 0, y: 0, width: 600, height: 400)
            let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            context.beginPDFPage(nil)
            draw(context, box)
            context.endPDFPage()
            context.closePDF()
            let pdf = try #require(PDFDocument(url: url)), page = try #require(pdf.page(at: 0))
            if stamped { page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 60, y: 16, width: 40, height: 8), forType: .stamp, withProperties: nil)) }
            return withExtendedLifetime(pdf) { TypedText(on: page).sharpest }
        }
        func write(_ context: CGContext, _ mode: CGTextDrawingMode) {
            context.setTextDrawingMode(mode)
            context.textPosition = CGPoint(x: 50, y: 50)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Total £750", attributes: [.font: NSFont.systemFont(ofSize: 20)])), context)
        }
        let scan = bitmap(1200, 800) { _ in }, logo = bitmap(300, 300) { _ in }
        #expect(try sharpest { $0.draw(scan, in: $1) } == 2)
        // On its side, and with a sharper one in a corner.
        let turned = try sharpest { context, box in
            context.translateBy(x: box.width, y: 0)
            context.rotate(by: .pi / 2)
            context.draw(scan, in: CGRect(x: 0, y: 0, width: box.height, height: box.width))
        }
        #expect(abs((turned ?? 0) - 3) < 0.001)
        #expect(try sharpest { $0.draw(scan, in: $1); $0.draw(logo, in: CGRect(x: 500, y: 300, width: 50, height: 50)) } == 6)
        // What a scanner read and hid behind its picture isn't seen.
        #expect(try sharpest { $0.draw(scan, in: $1); write($0, .invisible) } == 2)
        // These would lose something.
        #expect(try sharpest { $0.draw(scan, in: $1); write($0, .fill) } == nil)
        #expect(try sharpest { context, box in
            context.draw(scan, in: box)
            context.saveGState()
            write(context, .invisible)
            context.restoreGState()
            write(context, .fill)
        } == nil)
        #expect(try sharpest { $0.draw(scan, in: $1); $0.stroke(CGRect(x: 10, y: 10, width: 90, height: 40)) } == nil)
        #expect(try sharpest { $0.draw(scan, in: $1); $0.fill(CGRect(x: 10, y: 10, width: 90, height: 4)) } == nil)
        #expect(try sharpest(stamped: true) { $0.draw(scan, in: $1) } == nil)
        #expect(try sharpest { _, _ in } == nil)
    }

    /// An oversized page that shows more than its picture, in ways that are easily overlooked, is
    /// drawn as large as ever. So is a skewed picture, which is sharper than it seems. `shows` is
    /// nil where what macOS draws doesn't matter.
    @Test(arguments: [
        ("A link with words of its own", "1 g SCAN", "/Annots [<< /Type /Annot /Subtype /Link /Rect [0 0 2200 3100] /AP << /N 8 0 R >> >>]", true),
        ("A drawn mask", "/Masked gs 0 g SCAN", "", true),
        ("A drawn mask, inside a form", "/Form Do", "", true),
        ("Hidden letters that are drawings", "1 g SCAN BT 3 Tr /Drawn 400 Tf 200 1500 Td (aaa) Tj ET", "", true),
        ("A picture cut to a shape", "200 200 m 1500 200 l 800 1500 l h W n 0 g SCAN", "", true),
        ("A font that isn't there", "1 g SCAN BT 3 Tr /Missing 400 Tf 200 1500 Td (aaa) Tj ET", "", nil),
        ("A state that isn't there", "/Missing gs 1 g SCAN", "", nil),
        ("A skewed picture", "0 g q 1000 0 800 600 100 100 cm /Picture Do Q", "", true),
        ("A skewed picture, inside a form", "/Skewed Do", "", true),
        ("A plain scan", "1 g SCAN", "", false),
        ("A scan with hidden text", "1 g SCAN BT 3 Tr /Plain 400 Tf 200 1500 Td (aaa) Tj ET", "", false),
        ("A scan cut to a rectangle", "0 0 2200 3100 re W n 1 g SCAN", "", false),
        ("A scan with a state and no mask", "/Unmasked gs 1 g SCAN", "", false),
        ("A smaller scan", "1 g q 1000 0 0 1000 100 100 cm /Picture Do Q", "", false),
        ("A turned scan", "1 g q 866 500 -500 866 700 100 cm /Picture Do Q", "", false),
        ("A turned and stretched scan", "1 g q 866 500 -250 433 700 100 cm /Picture Do Q", "", false),
        ("A mirrored scan", "1 g q -1000 0 0 1000 1100 100 cm /Picture Do Q", "", false),
    ] as [(String, String, String, Bool?)])
    func whatShowsBesidesAScanIsDrawnAsLargeAsEver(_ name: String, content: String, page more: String, shows: Bool?) throws {
        let pdf = try #require(PDFDocument(data: Self.oversizedPage(content, more))), page = try #require(pdf.page(at: 0))
        let size = page.bounds(for: .cropBox).size, scale = TextReading.scale(of: size, sharpest: TypedText(on: page).sharpest)
        if shows == false { #expect(abs(scale - (28_000_000 / (2200 * 3100)).squareRoot()) < 0.001) } else { #expect(scale == 3) }
        // That it does show, or doesn't.
        guard let shows else { return }
        guard case .image(let image) = Converters.render(page, scale: 1) else { Issue.record("The page wasn't drawn."); return }
        var pixels = [UInt8](repeating: 0, count: 220 * 310)
        let context = try #require(CGContext(data: &pixels, width: 220, height: 310, bitsPerComponent: 8, bytesPerRow: 220,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 220, height: 310))
        let dark = pixels.count { $0 < 128 }
        #expect(shows ? (300..<40_000).contains(dark) : dark == 0, "\(dark)")
        withExtendedLifetime(pdf) {}
    }

    /// A page of 2200 by 3100 points, with a picture that takes the colour it's drawn in.
    private static func oversizedPage(_ content: String, _ more: String) -> Data {
        let scan = "q 2200 0 0 3100 0 0 cm /Picture Do Q"
        func stream(_ about: String, _ data: String) -> String { "<< \(about) /Length \(data.utf8.count) >>\nstream\n\(data)\nendstream" }
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 2200 3100] /Resources 5 0 R"
        let words = "BT /Plain 400 Tf 200 1500 Td (USD 25) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 2200 3100] /Resources 5 0 R /Contents 4 0 R \(more) >>",
            stream("", content.replacing("SCAN", with: scan)),
            """
            << /XObject << /Picture 6 0 R /Form 7 0 R /Skewed 12 0 R >> /ExtGState << /Masked << /SMask << /S /Luminosity /G 9 0 R >> >> /Unmasked << /SMask /None /ca 1 >> >>
            /Font << /Plain << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> /Drawn 10 0 R >> >>
            """,
            stream("/Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 1 /ImageMask true /Filter /ASCIIHexDecode", "00>"),
            stream(form, "/Masked gs 0 g \(scan)"),
            stream(form, words),
            stream("\(form) /Group << /S /Transparency /CS /DeviceGray >>", "1 g \(words)"),
            """
            << /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << /a 11 0 R >>
            /Encoding << /Type /Encoding /Differences [97 /a] >> /FirstChar 97 /LastChar 97 /Widths [1000] /Resources << >> >>
            """,
            stream("", "1000 0 d0 0 g 0 0 800 800 re f"),
            stream(form, "0 g q 1000 0 800 600 100 100 cm /Picture Do Q"),
        ]
        var pdf = "%PDF-1.7\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        pdf += "trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    @Test func aPagesOwnTextIsKeptUnlessThePictureSaysMore() {
        #expect(TextReading.saysMore("a", than: ""))
        #expect(!TextReading.saysMore("", than: ""))
        let own = String(repeating: "word ", count: 100)
        #expect(!TextReading.saysMore(own + "and a few more", than: own))
        #expect(TextReading.saysMore(own + own, than: own))
        #expect(!TextReading.saysMore("Page 1 of 3", than: "Page 1 of 3"))
    }

    /// Macs on macOS 15 read text with an older request, which newer ones still have.
    @Test func theWayMacOS15ReadsTextWorks() async throws {
        let image = page(["The harbour opens at six.", "每周三可以远程办公。"])
        // macOS can refuse one when it's busy, which the app tries again as well.
        let text = try await TextReading.persisting { try await TextReading.lines(in: image) }
        #expect(text.contains("The harbour opens at six."))
        #expect(text.contains("每周三可以远程办公"))
    }

    /// 26 at once waited for each other for good on macOS 15. These are all asked for while the first
    /// has its turn, so it makes no difference whether other tests run at the same time.
    @Test(.timeLimit(.minutes(10))) func manyReadingsAtOnceTheMacOS15WayAllEnd() async throws {
        let image = page(["The harbour opens at six."]), gate = DeafGate()
        let seen = OSAllocatedUnfairLock(initialState: (begun: 0, now: 0, most: 0))
        @Sendable func reading(waits: Bool) -> Task<String, Error> {
            Task {
                // Ends when the time is up, also if macOS never does.
                try await TextReading.leavingOnStop {
                    try await TextReading.persisting {
                        try await TextReading.lines(in: image) { part in
                            seen.withLock { $0.begun += 1; $0.now += 1; $0.most = max($0.most, $0.now) }
                            defer { seen.withLock { $0.now -= 1 } }
                            if waits { await gate.pass() }
                            return try await TextReading.linesAtOnce(in: part)
                        }
                    }
                }
            }
        }
        var readings = [reading(waits: true)]
        guard await gate.isReached() else {
            await gate.open()
            Issue.record("The first reading never began.")
            return
        }
        // Reading a picture is slow on GitHub's macOS 26, and there's nothing more to learn there.
        let more = if #available(macOS 26, *) { 3 } else { 30 }
        readings += (0..<more).map { _ in reading(waits: false) }
        // Long enough for those that don't wait to begin.
        try? await Task.sleep(for: .seconds(2))
        let early = seen.withLock { $0.begun } - 1
        await gate.open()
        #expect(early == 0, "\(early) began before their turn")
        try await withTaskCancellationHandler { [readings] in
            for reading in readings {
                let text = try await reading.value
                #expect(text.contains("The harbour opens at six."))
            }
        } onCancel: { [readings] in for reading in readings { reading.cancel() } }
        #expect(seen.withLock { $0.most } == 1)
    }

    /// Fails as often as it's told to, and counts how often it was asked.
    private actor Unready {
        struct Refused: Error {}
        private(set) var asked = 0
        private var refusals: Int
        init(refusals: Int) { self.refusals = refusals }
        func read() throws -> String {
            asked += 1
            guard refusals > 0 else { return "read" }
            refusals -= 1
            throw Refused()
        }
    }

    @Test(arguments: 0...4) func aRefusedReadingIsTriedAgain(refusals: Int) async throws {
        let macOS = Unready(refusals: refusals)
        let reading = Task { try await TextReading.persisting(pauses: [.zero, .zero]) { try await macOS.read() } }
        if refusals < 3 {
            #expect(try await reading.value == "read")
        } else {
            await #expect(throws: Unready.Refused.self) { try await reading.value }
        }
        #expect(await macOS.asked == min(refusals, 2) + 1)
    }

    /// Two of macOS 26's readings at once can crash the app.
    @Test func readingsTakeTurns() async throws {
        let turns = Turns(), seen = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, order: [Int]()))
        struct Refused: Error {}
        /// Holds the first one until the others wait behind it.
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        func turn(_ number: Int) -> Task<Int, Error> {
            Task {
                try await turns.run {
                    seen.withLock { $0.now += 1; $0.most = max($0.most, $0.now); $0.order.append(number) }
                    defer { seen.withLock { $0.now -= 1 } }
                    if number == 0 { for await _ in gate { break } } else { try await Task.sleep(for: .milliseconds(5)) }
                    if number == 1 { throw Refused() }
                    return number
                }
            }
        }
        var all = [turn(0)]
        while seen.withLock({ $0.order.isEmpty }) { try await Task.sleep(for: .milliseconds(2)) }
        for number in 1..<5 { all.append(turn(number)) }
        try await Task.sleep(for: .milliseconds(20))
        all[2].cancel()
        open.yield()
        #expect(try await all[0].value == 0)
        // One that fails or is stopped doesn't hold up the rest.
        await #expect(throws: Refused.self) { try await all[1].value }
        await #expect(throws: CancellationError.self) { try await all[2].value }
        let rest = try await [all[3].value, all[4].value]
        #expect(rest == [3, 4])
        #expect(seen.withLock { $0.most } == 1)
        #expect(Set(seen.withLock { $0.order }) == [0, 1, 3, 4])
    }

    @Test func aStoppedReadingIsNotTriedAgain() async {
        let macOS = Unready(refusals: 1)
        let reading = Task {
            try await TextReading.persisting(pauses: [.zero, .zero]) {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await macOS.read()
            }
        }
        await #expect(throws: CancellationError.self) { try await reading.value }
        #expect(await macOS.asked == 1)
    }

    @Test func stopDoesntWaitForAReadingThatCantBeInterrupted() async throws {
        let gate = DeafGate()
        let reading = Task {
            try await TextReading.leavingOnStop {
                await gate.pass()
                return "late"
            }
        }
        // Lets go whatever happens, so that a failure isn't a hang.
        let rescue = Task {
            try await Task.sleep(for: .seconds(180))
            await gate.open()
        }
        #expect(await gate.isReached())
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        // Back while the work still can't go on, however long that took.
        #expect(await !gate.isOpen)
        rescue.cancel()
        await gate.open()
        #expect(try await TextReading.leavingOnStop { "read" } == "read")
    }

    /// Holds up whoever comes to it until it's opened, deaf to being cancelled, as macOS is
    /// while it prepares its model.
    private actor DeafGate {
        private(set) var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func pass() async {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }
        func isReached() async -> Bool { (try? await eventually { !waiting.isEmpty }) == true }
        func open() {
            isOpen = true
            for one in waiting { one.resume() }
            waiting = []
        }
    }

    // MARK: Cut-outs

    @Test func aCutOutIsTrimmedAndClearAroundTheSubject() throws {
        // Red at the top left of a blue photo, and a mask that keeps just that.
        let photo = bitmap(80, 60) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 10, y: 60 - 5 - 20, width: 30, height: 20))
        }
        var bytes = Data(count: 80 * 60)
        for y in 5..<25 { for x in 10..<40 where !(x < 15 && y < 10) { bytes[y * 80 + x] = 255 } }
        let mask = try #require(Cutout.greyImage(bytes, width: 80, height: 60))
        #expect(Cutout.bounds(of: mask) == CGRect(x: 10, y: 5, width: 30, height: 20))
        let cut = try #require(Cutout.apply(mask, to: photo))
        #expect(cut.width == 30 && cut.height == 20)
        let bitmap = NSBitmapImageRep(cgImage: cut)
        // The corner the mask leaves out is clear; the rest is the subject.
        #expect(bitmap.colorAt(x: 1, y: 1)?.alphaComponent == 0)
        for (x, y) in [(28, 1), (1, 18), (28, 18), (15, 10)] {
            let color = try #require(bitmap.colorAt(x: x, y: y))
            #expect(color.alphaComponent == 1 && color.redComponent > 0.95 && color.blueComponent < 0.05)
        }
        let nothing = try #require(Cutout.greyImage(Data(count: 80 * 60), width: 80, height: 60))
        #expect(Cutout.apply(nothing, to: photo) == nil)
    }

    // MARK: Smaller videos

    @Test func plansSizesWorthSending() throws {
        func plan(_ width: Int, _ height: Int, _ fps: Double, _ megabits: Double) -> SmallerVideo.Plan? {
            SmallerVideo.plan(size: CGSize(width: width, height: height), fps: fps, bitRate: megabits * 1_000_000)
        }
        let fourK = try #require(plan(3840, 2160, 30, 25))
        #expect(fourK.width == 1920 && fourK.height == 1080)
        #expect((3_500_000...4_500_000).contains(fourK.bitRate))
        // Upright stays upright, nothing is enlarged, and sides are even.
        let upright = try #require(plan(2160, 3840, 30, 25))
        #expect(upright.width == 1080 && upright.height == 1920)
        let odd = try #require(plan(853, 481, 30, 8))
        #expect(odd.width.isMultiple(of: 2) && odd.height.isMultiple(of: 2) && odd.width <= 854)
        // Twice the frames take more, but not twice as much.
        let smooth = try #require(plan(3840, 2160, 60, 50))
        #expect(smooth.bitRate > fourK.bitRate && smooth.bitRate < fourK.bitRate * 2)
        #expect(try #require(plan(1920, 1080, 240, 50)).bitRate == smooth.bitRate)
        // Nonsense from a damaged file mustn't bring the app down.
        #expect([Double.nan, .infinity, -1, 0].map(SmallerVideo.frameRate) == [30, 30, 30, 30])
        #expect([0.2, 29.97, 240, 1e12].map(SmallerVideo.frameRate) == [1, 30, 240, 1000])
        #expect(plan(1920, 1080, .nan, 50) != nil)
        // Small already.
        #expect(plan(1280, 720, 30, 1.5) == nil)
        #expect(plan(1920, 1080, 30, 4) == nil)
        // Not known: worth trying.
        #expect(plan(1920, 1080, 0, 0) != nil)
        #expect(plan(0, 0, 30, 5) == nil)
    }

    /// Two seconds of noise, which takes a lot of space, filmed sideways, with a place.
    private func makeMovie(_ name: String) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        place.value = "+51.5000-000.1000/" as NSString
        writer.metadata = [place]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
        ])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        // Once: see `VideoLocationTests.film`.
        let pool = try #require(adaptor.pixelBufferPool)
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            arc4random_buf(CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    @Test func aVideoComesOutSmallerAndOtherwiseTheSame() async throws {
        let movie = try await makeMovie("clip.mov")
        let made = try await Converters.convert(movie, to: .smallerVideo, options: .init(), into: folder) { _ in }
        #expect(made.url.lastPathComponent == "clip (smaller).mp4")
        #expect(ConvertService.size(of: [made.url]) < ConvertService.size(of: [movie]) / 2)
        let asset = AVURLAsset(url: made.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        #expect(size == CGSize(width: 640, height: 360))
        #expect(abs(transform.b - 1) < 0.001)
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.1)
        func places(_ url: URL) async throws -> Int {
            try await AVURLAsset(url: url).load(.metadata)
                .filter { $0.identifier?.rawValue.lowercased().contains("location") == true
                    || $0.identifier?.rawValue.lowercased().contains("xyz") == true }.count
        }
        #expect(try await places(movie) > 0)
        #expect(try await places(made.url) == 0)

        // Again: there's nothing left to take out, and no file is left behind.
        await #expect(throws: ConvertError.notSmaller("clip (smaller).mp4")) {
            try await Converters.convert(made.url, to: .smallerVideo, options: .init(), into: folder) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("clip (smaller) (smaller).mp4").path))
    }

    @Test func makingAVideoSmallerCanBeStopped() async throws {
        let movie = try await makeMovie("stopped.mov")
        let out = folder.appendingPathComponent("stopped.mp4")
        let job = Task {
            try await SmallerVideo.make(movie, out: out, name: "stopped.mov", stripLocation: true) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}
