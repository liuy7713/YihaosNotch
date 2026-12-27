import CoreGraphics
import Testing
@testable import YihaosNotch

/// When a page is read a second time, which of the two readings is kept, and what that's for:
/// page by page, as a total hides the one page that lost its amounts.
struct SecondReadingTests {
    @Test func onlyAmountsAndListsAreReadAgain() {
        for text in ["Total £5.00", "Paid 12,50 €", "Deposit £750", "Balance 1,204.10 on 3 May"]
            + ["Timber\nLabour\nDelivery\nSealant\nDiscount\nDoor handles", "Water\nLate fee\nRope"] {
            #expect(SecondReading.isWorthwhile(after: text), "\(text)")
        }
        let letter = (0..<8).map { "The harbour office opens the north gate at 6:30 on day \($0) of the month." }
        for text in ["", "Welcome", "Exit\nGate 4", letter.joined(separator: "\n")] {
            #expect(!SecondReading.isWorthwhile(after: text), "\(text)")
        }
        // Without spaces, and no list either.
        let chinese = String(repeating: "每周三可以远程办公，请提前告诉同事。", count: 4)
        #expect(!SecondReading.isWorthwhile(after: Array(repeating: chinese, count: 8).joined(separator: "\n")))
    }

    @Test func theReadingWithMoreAmountsIsKeptWhole() {
        // The column was passed over, and a £ taken for a 2.
        #expect(SecondReading.better(of: "Timber\nLabour", and: "Timber £5.00\nLabour £7.10") == "Timber £5.00\nLabour £7.10")
        #expect(SecondReading.better(of: "Timber 25.00\nLabour £7.10", and: "Timber £5.00\nLabour £7.10") == "Timber £5.00\nLabour £7.10")
        #expect(SecondReading.better(of: "Fruit\nBread 2.10", and: "Fruit 1.20\nBread 2.10") == "Fruit 1.20\nBread 2.10")
    }

    @Test func theFirstIsKeptOtherwise() {
        for (first, second) in [
            // As good, worse, or nothing.
            ("Timber £5.00", "Timber £6.00"), ("Timber £5.00", "Timber 25.00"), ("Timber £5.00", ""),
            // One amount more, but the quantities ran together.
            ("Timber 3 £5.00\nLabour 4 25.00\nPaint 7 £2.00", "Timber 347 £5.00\nLabour £5.00\nPaint £2.00"),
            // One amount more, but half of the page gone.
            ("Timber, planed and cut to length £5.00\nLabour, two days in March 25.00", "£5.00\n£5.00"),
        ] { #expect(SecondReading.better(of: first, and: second) == first, "\(second)") }
    }

    /// More amounts don't make up for one that's now wrong, or beside another name.
    @Test(arguments: [
        ("Refund -£5.00\nMilk 1.20", "Refund £5.00\nMilk £1.20"),
        ("Refund 5.00-\nMilk 1.20", "Refund 5.00\nMilk £1.20"),
        ("Refund (5.00)\nMilk 1.20", "Refund 5.00\nMilk £1.20"),
        ("Total £125.00\nMilk 1.20", "Total £25.00\nMilk £1.20"),
        ("Total 125.00\nMilk 1.20", "Total £25.00\nMilk £1.20"),
        ("Total £12.50\nBread 1.20\nMilk 2.10", "Total £12.5\nBread £1.20\nMilk £2.10"),
        ("Total £12.50\nMilk 1.20\nJam 1.10", "Total €12.50\nMilk £1.20\nJam £1.10"),
        ("Total 1250\nMilk 1.20", "Total 250\nMilk £1.20"),
        ("Timber £20.00\nLabour 80.00", "Timber £80.00\nLabour £20.00"),
        ("Timber\n£20.00\nLabour\n80.00", "Timber\nLabour\n£80.00\n£20.00"),
        ("Timber £20.00\nLabour 80.00", "Labour\nTimber\n£20.00\n£80.00"),
        // One more on top, which moves the others down a row.
        ("Timber £20.00\nLabour 80.00", "Timber\nLabour\n£5.00\n£20.00\n£80.00"),
        // Nothing says whose the amounts are in the first, so their order counts.
        ("Timber\nLabour\nPaint\n£20.00\n80.00", "Timber £80.00\nLabour £20.00\nPaint £7.00"),
        ("Timber\nLabour\nPaint\n£20.00\n80.00\n9.00", "Labour £20.00\nTimber £80.00\nPaint £9.00"),
        // Two columns, one after the other: right as they were, and then read across.
        ("Timber\n£20.00\nLabour\n£80.00\nPaint\n£7.00\nRope\n9.00", "Timber\nPaint\n£20.00\n£7.00\nLabour\nRope\n£9.00\n£80.00"),
    ]) func anAmountAlreadyReadIsntReplaced(first: String, second: String) {
        #expect(SecondReading.better(of: first, and: second) == first)
    }

    @Test(arguments: [
        // A £ taken for a 2, one left out, and a last figure cut off.
        ("Key returned\n-25.00\nWater\n£7.50", "Key returned\n-£5.00\nWater\n£7.50"),
        ("Mooring 21,150.00\nWater £7.50", "Mooring £1,150.00\nWater £7.50"),
        ("Timber 20.00\nLabour £8.0", "Timber £20.00\nLabour £8.05"),
        // The column passed over, or most of it.
        ("Milk\nBread\nJam", "Milk\nBread\nJam\n£1.20\n£2.30\n£3.10"),
        ("Milk\nBread\n£2.30\nJam", "Milk\nBread\nJam\n£1.20\n£2.30\n£3.10"),
        // The same rows, as a column of names and one of amounts.
        ("Timber £20.00\nLabour 80.00", "Timber\nLabour\n£20.00\n£80.00"),
        // Two columns in another order, each amount still beside its name.
        ("Timber\n£20.00\nLabour\n£80.00\nPaint\n£7.00\nRope", "Timber\n£20.00\nPaint\n£7.00\nLabour\n£80.00\nRope\n£9.00"),
    ]) func aReadingThatOnlyAddsIsTaken(first: String, second: String) {
        #expect(SecondReading.better(of: first, and: second) == second)
    }

    /// Between two lines, on white paper or black.
    @Test(arguments: [false, true]) func aPageIsCutBetweenItsLines(isDark: Bool) throws {
        let context = try #require(CGContext(data: nil, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: isDark ? 0 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
        context.setFillColor(gray: isDark ? 1 : 0, alpha: 1)
        // Lines of 20 at every 40, each made of short strokes; from the top, the same.
        for line in 0..<20 { for stroke in 0..<25 { context.fill(CGRect(x: 40 + stroke * 20, y: line * 40 + 10, width: 10, height: 20)) } }
        let page = try #require(context.makeImage())
        let halves = try #require(SecondReading.halves(of: page))
        #expect(halves.upper.height + halves.lower.height == 800 && halves.upper.width == 600 && halves.lower.width == 600)
        #expect((320...480).contains(halves.upper.height))
        #expect(!(10..<30).contains(halves.upper.height % 40), "\(halves.upper.height)")
    }

    @Test func aStripIsntCut() throws {
        let context = try #require(CGContext(data: nil, width: 600, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        #expect(SecondReading.halves(of: try #require(context.makeImage())) == nil)
    }

    // MARK: Whole pages

    /// Bills that lost all their amounts when they were read once; the last two, half the names
    /// as well.
    @Test(arguments: [("Georgia", 7), ("TimesNewRomanPSMT", 7), ("ArialMT", 7), ("Helvetica", 6.5), ("Verdana", 7), ("TimesNewRomanPSMT", 6.5)])
    func noSmallBillLosesItsAmounts(font: String, points: Double) async throws {
        for (figures, isPicture) in [(0, true), (1, false)] as [(UInt64, Bool)] {
            let bill = MadePage.bill(points, font: font, figures: figures)
            let image = isPicture ? bill.image(dpi: 300) : try bill.imageFromPDF()
            let text = try await TextReading.text(in: image, named: "bill")
            print("\(font) \(points), \(isPicture ? "picture" : "PDF"), of \(bill.amountCount) amounts: \(bill.amountsWrong(in: text))")
            #expect(!bill.hasLostItsAmounts(in: text), "\(inOneLine(text))")
            var halves = ""
            if bill.amountsRight(in: text) < 12, let (upper, lower) = SecondReading.halves(of: image) {
                halves = try await TextReading.text(in: upper, named: "upper") + "\n" + TextReading.text(in: lower, named: "lower")
            }
            // macOS 26 takes this font's £ for a € here and there, so its two readings contradict
            // each other and the first is kept, with few amounts in it.
            withKnownIssue(isIntermittent: true) {
                #expect(bill.amountsRight(in: text) >= 12, "\(inOneLine(text)) || in halves: \(inOneLine(halves))")
            } when: {
                if #available(macOS 27, *) { false } else { font == "TimesNewRomanPSMT" }
            }
        }
    }

    /// Ordinary print, where a £ was taken for a 2 up to four times on a page.
    @Test(arguments: [10.0, 11, 12, 14]) func anOrdinaryBillIsReadAlmostWhole(points: Double) async throws {
        for (figures, isPicture) in [(0, true), (1, false)] as [(UInt64, Bool)] {
            let bill = MadePage.bill(points, font: "Helvetica", figures: figures)
            let wrong = bill.amountsWrong(in: try await TextReading.text(in: isPicture ? bill.image(dpi: 300) : try bill.imageFromPDF(), named: "bill"))
            print("Helvetica \(points), \(isPicture ? "picture" : "PDF"), of \(bill.amountCount) amounts: \(wrong)")
            #expect(wrong.missing.count + wrong.wronglySigned.count <= 2 && wrong.misleading <= 2, "\(wrong)")
        }
    }

    /// Names that can't be mistaken for each other, in large print: whose an amount is, apart
    /// from whether it was read.
    @Test(arguments: [false, true]) func amountsStayWithTheirNames(inTwoColumns: Bool) async throws {
        let page = MadePage.plainRows(14, inTwoColumns: inTwoColumns)
        let text = try await TextReading.text(in: page.image(dpi: 300), named: "rows")
        let rows = page.amountsByName(in: text)
        print("Two columns: \(inTwoColumns), right \(page.amountsRight(in: text)), beside their names \(rows.right), beside another \(rows.wrong)")
        #expect(page.amountsRight(in: text) >= 15, "\(inOneLine(text))")
        #expect(rows.right >= 15 && rows.wrong == 0, "\(inOneLine(text))")
    }

    /// GitHub's check shows the first line of what a failure says.
    private func inOneLine(_ text: String) -> String { text.replacing("\n", with: " | ") }

    /// What the checks above say of text that's plainly wrong.
    @Test func thePageChecksNoticeWhatIsWrong() {
        let page = MadePage.bill(7), names = MadePage.items, amounts = MadePage.figures
        let right = zip(names, amounts).map { "\($0)\n\($1)" }.joined(separator: "\n")
        #expect(page.amountsRight(in: right) == 16 && !page.hasLostItsAmounts(in: right) && page.amountsByName(in: right) == (16, 0))
        let inBlocks = (names + amounts).joined(separator: "\n")
        #expect(page.amountsRight(in: inBlocks) == 16 && page.amountsByName(in: inBlocks) == (16, 0))
        #expect(page.hasLostItsAmounts(in: names.joined(separator: "\n")))
        for text in ["", names.prefix(11).joined(separator: "\n"), names.joined(separator: "\n") + "\n1.10 2.20 3.30"] {
            #expect(page.amountsRight(in: text) == 0, "\(text)")
        }
        let reversed = zip(names, amounts.reversed()).map { "\($0)\n\($1)" }.joined(separator: "\n")
        #expect(page.amountsRight(in: reversed) == 16 && page.amountsByName(in: reversed) == (0, 16))
    }
}
