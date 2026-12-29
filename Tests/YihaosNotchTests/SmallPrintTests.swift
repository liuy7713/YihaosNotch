import CoreGraphics
import Foundation
import Testing
import Vision
@testable import YihaosNotch

/// How well small print is read, on pages drawn here. The scores leave room for what one
/// version of macOS reads better than another, but not for passing over small print: then
/// half the words or more are wrong or gone.
struct SmallPrintTests {
    enum Reader: CaseIterable {
        /// As the app reads on this Mac, and as it does on macOS 15.
        case app, macOS15

        func text(in image: CGImage) async throws -> String {
            switch self {
            case .app: try await TextReading.text(in: image, named: "page")
            case .macOS15: try await TextReading.persisting { try await TextReading.lines(in: image) }
            }
        }
    }

    @Test(arguments: [(Reader.app, 7.0), (.macOS15, 7), (.app, 9)] + (everyCase ? [(.macOS15, 9)] : [])) func sentencesAreRead(by reader: Reader, points: Double) async throws {
        let (prose, columns) = (MadePage.prose(points), MadePage.columns(points))
        // Each as a picture or from a PDF, and with `EVERY_CASE=1` as both.
        for (page, isPicture) in [(prose, true), (columns, false)] + (everyCase ? [(prose, false), (columns, true)] : []) {
            let text = try await reader.text(in: isPicture ? page.image(dpi: 300) : try page.imageFromPDF())
            #expect(page.wordsRead(in: text) >= 0.95, "\(text)")
        }
    }

    /// What has to be read whatever else changes, in fixed numbers: a comparison with macOS 15's
    /// way would pass when both read badly. A little below what was read when this was written.
    struct Floor {
        var missing: Int, misleading: Int

        func holds(for errors: MadePage.AmountErrors) -> Bool {
            errors.missing.count <= missing && errors.misleading <= misleading
        }
    }

    /// A column of 16 amounts at 7 points. macOS 27 reads them all. macOS 26 is known to be weak
    /// here: on GitHub's Mac it leaves out 10, whichever way it's asked, and makes none up. macOS 15
    /// leaves out 13.
    private var columnFloor: Floor {
        if #available(macOS 27, *) { Floor(missing: 2, misleading: 1) }
        else if #available(macOS 26, *) { Floor(missing: 12, misleading: 1) }
        else { Floor(missing: 14, misleading: 1) }
    }

    @Test func amountsOnABillAreRead() async throws {
        let bill = MadePage.bill(7)
        let wrong = bill.amountsWrong(in: try await Reader.app.text(in: try bill.imageFromPDF()))
        print("7 point column, of \(bill.amountCount) amounts: \(wrong)")
        #expect(columnFloor.holds(for: wrong), "\(wrong)")
    }

    /// Receipts of 16 amounts in the smallest print, 17 cm long, on dirty paper, half of them as
    /// pictures and half as scans in a PDF. How many are read depends on the Mac and its macOS,
    /// so it's held to what macOS reads on the same one when nothing is asked of it, from a page
    /// drawn at 216 dpi, as the app did up to 1.16.0. A known weak spot: asking for small print
    /// finds a few amounts fewer here, though it misreads fewer too. Half of the receipts in each
    /// run, and all of them with `EVERY_CASE=1`, to the same limits.
    @Test func amountsOnDirtyReceiptsAreRead() async throws {
        var (count, app, plain) = (0, MadePage.AmountErrors(), MadePage.AmountErrors())
        for points in [6.0, 7] {
            for specks in [300, 1500] {
                // Of a half, too, as many are pictures (the even ones) as scans.
                let half: ClosedRange<UInt64> = specks == 300 ? 1...3 : 2...4
                for seed in everyCase ? 1...6 : half {
                    let receipt = MadePage.receipt(points, length: 480, specks: specks, seed: seed)
                    let isPicture = seed.isMultiple(of: 2)
                    let image = isPicture ? receipt.image(dpi: 300) : try receipt.imageFromPDF()
                    count += receipt.amountCount
                    app += receipt.amountsWrong(in: try await Reader.app.text(in: image))
                    plain += receipt.amountsWrong(in: try await Self.plainly(isPicture ? image : try receipt.imageFromPDF(scale: 3)))
                }
            }
        }
        func right(_ errors: MadePage.AmountErrors) -> Int { count - errors.missing.count - errors.wronglySigned.count }
        func wrong(_ errors: MadePage.AmountErrors) -> String { "\(count - right(errors)) not read right and \(errors.misleading) misleading" }
        let figures = "of \(count) amounts: \(wrong(app)), by macOS as it comes \(wrong(plain))"
        print("Dirty receipts, \(figures)")
        #expect(count == (everyCase ? 384 : 192) && right(app) * 100 >= right(plain) * 85, "\(figures)")
        // macOS 15 is asked the same way both times, only of a sharper picture. On these it's misled
        // more by that, 32 to 22 every time they're read; of 512 other amounts it was 54 to 54. So
        // it's allowed some more, for now, and the check shows both counts.
        let allowed = if #available(macOS 26, *) { 0 } else { count / 25 }
        #expect(app.misleading <= plain.misleading + allowed, "\(figures); \(app)")
        // Or both could read next to nothing.
        #expect(right(app) * 2 >= count, "\(figures)")
    }

    /// What macOS reads when it isn't asked for small print.
    private static func plainly(_ image: CGImage) async throws -> String {
        try await TextReading.persisting {
            guard #available(macOS 26, *) else { return try await TextReading.lines(in: image) }
            return try await RecognizeDocumentsRequest().perform(on: image).map(\.document.text.transcript).joined(separator: "\n")
        }
    }

    /// A receipt is drawn sharper than a page of A4, for no more work, and a poster no smaller.
    @Test func smallPagesAreDrawnSharper() {
        #expect(TextReading.scale(of: CGSize(width: 595, height: 842)) == 3)
        #expect(TextReading.scale(of: CGSize(width: 227, height: 480)) == 300.0 / 72)
        #expect(TextReading.scale(of: CGSize(width: 2384, height: 3370)) == 3)
        #expect(TextReading.scale(of: .zero) == 3)
        for height in stride(from: 100.0, to: 5000, by: 100) {
            let scale = TextReading.scale(of: CGSize(width: 227, height: height))
            #expect(scale == 3 || 227 * height * scale * scale <= 595 * 842 * 9 + 1)
        }
    }

    /// A page far larger than paper, which is only pictures, is drawn with 28 megapixels, or as
    /// many as they have. Any other is drawn as it was.
    @Test func anOversizedScanIsntDrawnLargerThanItHelps() {
        let scan = CGSize(width: 2480, height: 3508), scale = TextReading.scale(of: scan, sharpest: 1)
        #expect(abs(scan.width * scan.height * scale * scale - 28_000_000) < 1)
        // A sharp poster keeps what it has, up to how large it was drawn before.
        let poster = CGSize(width: 2384, height: 3370)
        #expect(TextReading.scale(of: poster, sharpest: 2.5) == 2.5)
        #expect(TextReading.scale(of: poster, sharpest: 300.0 / 72) == 3)
        #expect(TextReading.scale(of: poster) == 3)
        // Never less than the page's own size.
        #expect(TextReading.scale(of: CGSize(width: 9000, height: 9000), sharpest: 0.1) == 1)
        for size in [CGSize(width: 595, height: 842), CGSize(width: 842, height: 1191), CGSize(width: 227, height: 480),
                     CGSize(width: 1240, height: 1754), .zero] {
            #expect(TextReading.scale(of: size, sharpest: 1) == TextReading.scale(of: size))
        }
    }

    /// Reading one used to take a picture of 78 megapixels.
    @Test func smallPrintOnAnOversizedScanIsRead() async throws {
        let page = MadePage.columns(7), image = try page.imageFromPDF(aPointAPixel: true)
        #expect(image.width * image.height < 28_100_000)
        let text = try await Reader.app.text(in: image)
        #expect(page.wordsRead(in: text) >= 0.95, "\(text)")
    }

    @Test func mistakesInAmountsAreToldApart() {
        let page = MadePage(points: 9, lines: ["£1.00", "-£2.50", "£3.00", "-£4.00", "£4.00", "£5.00"].enumerated().map { .init(text: $1, y: Double($0)) })
        let wrong = page.amountsWrong(in: "£1.00 £2.50 -£3.00 – £4.00 £4.00 £6.00")
        #expect(wrong.wronglySigned == ["-£2.50", "£3.00"] && wrong.missing == ["£5.00"] && wrong.invented == ["£6.00"], "\(wrong)")
        #expect(wrong.misleading == 3)
        let pound = page.amountsWrong(in: "£1.00 -22.50 £3.00 -£4.00 £4.00 5.00")
        #expect(pound.missing == ["-£2.50", "£5.00"] && pound.poundAsDigit == ["-£2.50"] && pound.misleading == 1, "\(pound)")
        let right = page.amountsWrong(in: "£5.00 -£4.00 £4.00 £3.00 -£2.50 £1.00")
        #expect(right.missing.isEmpty && right.misleading == 0)
        // Twice on the page and read once: one's missing.
        let twice = MadePage(points: 9, lines: [.init(text: "£7.00", y: 0), .init(text: "£7.00", y: 9)])
        #expect(twice.amountsWrong(in: "£7.00").missing == ["£7.00"])
    }

    @Test(arguments: Reader.allCases) func aMinusApartFromItsAmountIsRead(by reader: Reader) async throws {
        let bill = MadePage.partedMinuses(9, gap: 8)
        let text = try await reader.text(in: try bill.imageFromPDF())
        let wrong = bill.amountsWrong(in: text)
        #expect(wrong.missing.count + wrong.wronglySigned.count <= 2 && wrong.misleading <= 1, "\(wrong) in \(text)")
    }

    @Test(arguments: Reader.allCases) func aLongReceiptIsRead(by reader: Reader) async throws {
        let receipt = MadePage.receipt(8, rows: 120, specks: 0)
        let text = try await reader.text(in: receipt.image(dpi: 300))
        #expect(receipt.amountsWrong(in: text).missing.count <= 20, "\(text)")
    }

    /// For macOS 15. Never a page or a phone's picture, and nothing lost between two parts.
    @Test func onlyWhatsVeryLongIsReadInParts() {
        for (width, height) in [(1240, 1754), (1179, 2556), (400, 1000), (2000, 300), (600, 40)] {
            #expect(TextReading.parts(of: blank(width, height)).count == 1, "\(width) by \(height)")
        }
        for (width, height) in [(400, 1001), (946, 8950), (300, 12_000)] {
            let parts = TextReading.parts(of: blank(width, height))
            #expect(parts.count > 1 && parts.map(\.height).reduce(0, +) == height)
            #expect(parts.allSatisfy { $0.width == width && $0.height * 2 <= width * 3 }, "\(parts.map(\.height))")
        }
    }

    private func blank(_ width: Int, _ height: Int) -> CGImage {
        MadePage(size: CGSize(width: width, height: height), points: 8, lines: []).image(dpi: 72)
    }

    @Test(arguments: Reader.allCases) func dirtIsntTakenForText(by reader: Reader) async throws {
        #expect(try await reader.text(in: MadePage.dirt(3000).image(dpi: 300)).isEmpty)
    }

    /// The whole way, from a scan in a PDF.
    @Test func aScanInSmallPrintIsReadFromAPDF() async throws {
        let page = MadePage.other(MadePage.chinese, 7, font: "PingFangSC-Regular")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SmallPrintTests-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try page.pdf().write(to: url)
        let read = try await TextReading.pages(of: url) { _ in }
        #expect(read.scanned == [0])
        #expect(page.charactersRead(in: read.pages[0]) >= 0.95, "\(read.pages[0])")
    }
}
