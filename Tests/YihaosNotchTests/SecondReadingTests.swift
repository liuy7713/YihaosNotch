import CoreGraphics
import Testing
@testable import YihaosNotch

/// When a page is read a second time, which of the two readings is kept, and what that's for:
/// page by page, as a total hides the one page that lost its amounts.
struct SecondReadingTests {
    @Test func onlyAmountsAndListsAreReadAgain() {
        for text in ["Total £5.00", "Paid 12,50 €", "Deposit £750", "Balance 1,204.10 on 3 May"]
            + ["Timber\nLabour\nDelivery\nSealant\nDiscount\nDoor handles"] {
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

    /// Bills whose amounts all went missing, with every name read, when they were read once.
    @Test(arguments: [("Georgia", 7), ("TimesNewRomanPSMT", 7), ("ArialMT", 7), ("Helvetica", 6.5)])
    func noSmallBillLosesItsAmounts(font: String, points: Double) async throws {
        for (figures, isPicture) in [(0, true), (1, false)] as [(UInt64, Bool)] {
            let bill = MadePage.bill(points, font: font, figures: figures)
            let text = try await TextReading.text(in: isPicture ? bill.image(dpi: 300) : try bill.imageFromPDF(), named: "bill")
            print("\(font) \(points), \(isPicture ? "picture" : "PDF"), of \(bill.amountCount) amounts: \(bill.amountsWrong(in: text))")
            #expect(!bill.hasLostItsAmounts(in: text), "\(text)")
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
}
