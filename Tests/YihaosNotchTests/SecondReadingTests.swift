import CoreGraphics
import Testing
@testable import YihaosNotch

/// When a page is read a second time, which of the two readings is kept, and what that's for:
/// page by page, as a total hides the one page that lost its amounts.
struct SecondReadingTests {
    @Test(arguments: ["Timber\nLabour\nDelivery\nSealant\nDiscount\nDoor handles", "Water\nLate fee\nRope",
                      "Room 101\nRoom 102\nMilk", "Invoice 20417\n03.05.2026\n16:30\nTimber\nLabour", "- Milk\n- Bread\n- Early payment discount",
                      "Version 1.17\nTimber\nLabour\nPaint", "2026-05-03\nTimber\nLabour\n3 May 2026", "Timber\nLabour\nVAT 17.5%\n10 %\nv2.05"])
    func aListWithoutAmountsIsReadAgain(text: String) {
        #expect(SecondReading.isWorthwhile(after: text))
    }

    @Test(arguments: ["Total £5.00", "Paid 12,50 €", "Deposit $ 750", "5.00", "5 . 00", "５．００", "￥500", "300", "-", "(", "16", "5,-", "4.5", "1.17",
                      "CHF 16", "102 kr", "12 euros", "16.5O", "٣٠٠", "1 000"])
    func aListWithAnythingLikeAnAmountIsnt(line: String) {
        #expect(!SecondReading.isWorthwhile(after: "Timber\nLabour\nPaint\n" + line + "\nRope"))
    }

    @Test func otherPagesArentReadAgain() {
        let letter = (0..<8).map { "The harbour office opens the north gate at 6:30 on day \($0) of the month." }
        // Without spaces, and no list either.
        let chinese = Array(repeating: String(repeating: "每周三可以远程办公，请提前告诉同事。", count: 4), count: 8)
        for text in ["", "Welcome", "Exit\nGate 4", letter.joined(separator: "\n"), chinese.joined(separator: "\n")] {
            #expect(!SecondReading.isWorthwhile(after: text), "\(text)")
        }
    }

    /// The column passed over: there's nothing for the second reading to contradict.
    @Test(arguments: [
        ("Milk\nBread\nJam", "Milk £1.20\nBread £2.30\nJam £3.10"),
        ("Milk\nBread\nJam", "Milk\nBread\nJam\n£1.20\n£2.30\n£3.10"),
        ("Room 101\nRoom 102\nMilk", "Room 101 £10.00\nRoom 102 £20.00\nMilk £1.20"),
        ("Room 101\nRoom 102\nMilk", "Milk\nRoom 101\nRoom 102\n£1.20\n£10.00\n£20.00"),
        ("Room 101\nRoom 102\nTea", "Room 101\nRoom 102\nTea 1.20"),
        ("Refund -\nMilk\nBread", "Refund - £5.00\nMilk £1.20\nBread £2.30"),
        ("Milk\nRoom 101\nTea", "Milk\n£1.20\nRoom 101\n£10.00\nTea\n£2.30"),
        ("VAT 17.5%\nMilk\nBread", "Milk £1.20\nBread £2.30\nVAT 17.5%"),
    ]) func aReadingWithTheAmountsIsTakenWhole(first: String, second: String) {
        #expect(SecondReading.better(of: first, and: second) == second)
    }

    @Test(arguments: [
        // Nothing gained, or half of the page gone.
        ("Milk\nBread\nJam", ""), ("Milk\nBread\nJam", "Milk\nBread\nJam, red"),
        ("Milk, a pint\nBread, white\nJam, red", "Milk £1.20\n£2.30\n£3.10"),
        // Other names, a number that belonged to one, and a minus.
        ("Timber\nLabour\nDelivery", "Paint £20.00\nRope £80.00\nCoal £3.00"),
        ("Room 101\nRoom 102\nMilk", "Room 107 £10.00\nRoom 102 £20.00\nMilk £1.20"),
        ("Item 1\nItem 2\nMilk", "Item 12 £10.00\nItem 2 £20.00\nMilk £1.20"),
        ("Rent 1200\nFood 1300\nMilk", "Rent 1200.50\nFood 1300\nMilk £1.20"),
        // Something more after a number, near or far, or under it.
        ("Rent 1200\nFood 1300\nMilk", "Rent 1200 .50\nFood 1300\nMilk £1.20"),
        ("Rent 1200\nFood 1300\nMilk", "Rent 1200\n.50\nFood 1300\nMilk £1.20"),
        ("Rent 1200\nFood 1300\nMilk", "Rent 1200 345.50\nFood 1300\nMilk £1.20"),
        ("Total 125\nMilk\nBread", "Total 125-\nMilk 1.20\nBread 2.30"),
        ("Total 125\nMilk\nBread", "Total 125 -\nMilk 1.20\nBread 2.30"),
        ("Total 125\nMilk\nBread", "Total 125\n-\nMilk 1.20\nBread 2.30"),
        ("Total 125\nMilk\nBread", "Total 125 €\nMilk 1.20\nBread 2.30"),
        ("Total 125\nMilk\nBread", "Total 125\nCR\nMilk 1.20\nBread 2.30"),
        // Or over it, where it can't be an amount of its own.
        ("Total 125\nMilk\nBread", ".50\nTotal 125\nMilk £1.20\nBread £2.30"),
        ("Milk\nTotal 125\nBread", "Milk £1.20\n-\nTotal 125\nBread £2.30"),
        ("Milk\nTotal 125\nBread", "Milk £1.20\n30\nTotal 125\nBread £2.30"),
        // A percentage or a version, and no amount.
        ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\n2.75%"), ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\nv1.17"),
        // A symbol, a date or a number, and no amount.
        ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea"), ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\n-"),
        ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\n£"), ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\n("),
        ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\n03.05.26"), ("Milk\nBread\nJam\nTea", "Milk\nBread\nHam\nTea\n12"),
        ("Rent 1200\nFood 1300\nMilk", "Food 1200\nRent 1300\nMilk £1.20"),
        ("Refund -\nMilk\nBread", "Refund £5.00\nMilk £1.20\nBread £2.30"),
    ]) func theFirstIsKeptOtherwise(first: String, second: String) {
        #expect(SecondReading.better(of: first, and: second) == first)
    }

    /// Once an amount was read, the first reading stays, even where the second is right: what it
    /// says of the others can't be told from a mistake.
    @Test(arguments: [
        ("Timber £5.00", "Timber £6.00"), ("Timber £5.00", "Timber 25.00"),
        ("Timber 3 £5.00\nLabour 4 25.00\nPaint 7 £2.00", "Timber 347 £5.00\nLabour £5.00\nPaint £2.00"),
        // Signs, near and far.
        ("Refund -£5.00\nMilk 1.20", "Refund £5.00\nMilk £1.20"),
        ("Refund 5.00-\nMilk 1.20", "Refund 5.00\nMilk £1.20"),
        ("Refund (5.00)\nMilk 1.20", "Refund 5.00\nMilk £1.20"),
        ("Refund -  £5.00\nMilk 1.20", "Refund £5.00\nMilk £1.20"),
        ("Refund\n-\n£5.00\nMilk 1.20", "Refund £5.00\nMilk £1.20"),
        ("Refund £5.00 -\nMilk 1.20", "Refund £5.00\nMilk £1.20"),
        // Currencies and figures.
        ("Refund £  5.00\nMilk 1.20", "Refund €5.00\nMilk £1.20"),
        ("Total £12.50\nMilk 1.20\nJam 1.10", "Total €12.50\nMilk £1.20\nJam £1.10"),
        ("Total £125.00\nMilk 1.20", "Total £25.00\nMilk £1.20"),
        ("Total 125.00\nMilk 1.20", "Total £25.00\nMilk £1.20"),
        ("Total £12.50\nBread 1.20\nMilk 2.10", "Total £12.5\nBread £1.20\nMilk £2.10"),
        ("Total 1250\nMilk 1.20", "Total 250\nMilk £1.20"),
        // Whose they are.
        ("Room 101 £10.00\nRoom 102 20.00", "Room 102 £10.00\nRoom 101 £20.00"),
        ("Refund £5.00\nMilk 1.20", "Charge £5.00\nMilk £1.20"),
        ("Timber £20.00\nLabour 80.00", "Paint £20.00\nRope £80.00"),
        ("Timber £20.00\nLabour 80.00", "Timber £80.00\nLabour £20.00"),
        ("Timber\n£20.00\nLabour\n80.00", "Timber\nLabour\n£80.00\n£20.00"),
        ("Timber £20.00\nLabour 80.00", "Labour\nTimber\n£20.00\n£80.00"),
        ("Timber £20.00\nLabour 80.00", "Timber\nLabour\n£5.00\n£20.00\n£80.00"),
        ("Timber\nLabour\nPaint\n£20.00\n80.00", "Timber £80.00\nLabour £20.00\nPaint £7.00"),
        ("Timber\nLabour\nPaint\n£20.00\n80.00\n9.00", "Labour £20.00\nTimber £80.00\nPaint £9.00"),
        ("Timber\n£20.00\nLabour\n£80.00\nPaint\n£7.00\nRope\n9.00", "Timber\nPaint\n£20.00\n£7.00\nLabour\nRope\n£9.00\n£80.00"),
        // Right, and passed up.
        ("Key returned\n-25.00\nWater\n£7.50", "Key returned\n-£5.00\nWater\n£7.50"),
        ("Milk\nBread\n£2.30\nJam", "Milk\nBread\nJam\n£1.20\n£2.30\n£3.10"),
    ]) func anAmountAlreadyReadIsntReplaced(first: String, second: String) {
        #expect(SecondReading.better(of: first, and: second) == first)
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

    /// Small bills on which one reading often finds no amount. Which ones depends on the Mac and
    /// its macOS, so each page is held against its own first reading, and none is excused.
    @Test func noSmallBillReadAgainLacksItsAmounts() async throws {
        var again = 0
        for (font, points) in [("Georgia", 7), ("TimesNewRomanPSMT", 7), ("TimesNewRomanPSMT", 6.5), ("Helvetica", 6.5), ("CourierNewPSMT", 7)] {
            for (figures, isPicture) in [(0, true), (1, false)] as [(UInt64, Bool)] {
                let bill = MadePage.bill(points, font: font, figures: figures)
                let image = isPicture ? bill.image(dpi: 300) : try bill.imageFromPDF()
                let first = try await TextReading.reading(image), text = try await TextReading.text(in: image, after: first)
                // Only what macOS 26 reads is read again.
                guard #available(macOS 26, *) else { #expect(text == first); continue }
                var floor = 12
                // The one page that macOS 26 reads worse the second time: 7 of 16, and none the first.
                if #available(macOS 27, *) {} else if font == "TimesNewRomanPSMT", points == 6.5 { floor = 6 }
                let faults = faults(of: bill, first: first, kept: text, floor: floor)
                if text != first { again += 1 }
                print("\(font) \(points), \(isPicture ? "picture" : "PDF"), of \(bill.amountCount) amounts: right \(bill.amountsRight(in: first)), kept \(bill.amountsRight(in: text))\(text == first ? "" : ", read again")")
                #expect(faults.isEmpty, "\(font) \(points): \(faults.joined(separator: ", ")): \(inOneLine(text))")
            }
        }
        print("Small bills read again: \(again) of 10")
        if #available(macOS 27, *) { #expect(again >= 3) }
    }

    /// What's wrong with the reading kept of a small bill, on any macOS. A second reading must have
    /// `floor` amounts and most names; the first, some of the names, and it's all that can be had.
    private func faults(of bill: MadePage, first: String, kept: String, floor: Int) -> [String] {
        var faults: [String] = []
        let names = MadePage.items.count(where: kept.contains)
        if names < (kept == first ? 5 : 12) { faults.append("\(names) names") }
        if bill.amountsRight(in: kept) < bill.amountsRight(in: first) { faults.append("fewer right than in one reading") }
        // In any currency: macOS 26 takes this print's £ for a € here and there.
        let figures = bill.amountsRight(in: kept.replacing(/[$€¥]/, with: "£"))
        if kept != first, figures < floor { faults.append("\(figures) of \(bill.amountCount) in a second reading") }
        if kept != first, bill.amountsWrong(in: kept).invented.count > 4 { faults.append("many misread") }
        return faults
    }

    @Test(arguments: [12, 6]) func aSmallBillsFaultsAreNoticed(floor: Int) {
        let bill = MadePage.bill(7), names = MadePage.items.joined(separator: "\n"), all = names + "\n" + MadePage.figures.joined(separator: "\n")
        #expect(faults(of: bill, first: names, kept: all, floor: floor).isEmpty && faults(of: bill, first: all, kept: all, floor: floor).isEmpty)
        // Nothing read, whatever was read before; the amounts gone; and others in their place.
        for (first, kept) in [("", ""), (names, ""), (all, ""), (all, names), (names, names + "\n1.10 2.20 3.30"),
                              (names, MadePage.figures.joined(separator: "\n")), (names, all.replacing(".", with: ".1"))] {
            #expect(!faults(of: bill, first: first, kept: kept, floor: floor).isEmpty, "\(kept)")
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
