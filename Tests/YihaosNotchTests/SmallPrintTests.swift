import CoreGraphics
import Foundation
import Testing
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

    @Test(arguments: Reader.allCases, [7.0, 9]) func sentencesAreRead(by reader: Reader, points: Double) async throws {
        for page in [MadePage.prose(points), .columns(points)] {
            for image in [page.image(dpi: 300), try page.imageFromPDF()] {
                let text = try await reader.text(in: image)
                #expect(page.wordsRead(in: text) >= 0.95, "\(text)")
            }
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
    /// here: on GitHub's Mac it leaves out 10, whichever way it's asked, and makes none up.
    private var columnFloor: Floor {
        if #available(macOS 27, *) { Floor(missing: 2, misleading: 1) } else { Floor(missing: 12, misleading: 1) }
    }

    @Test func amountsOnABillAreRead() async throws {
        let bill = MadePage.bill(7)
        let wrong = bill.amountsWrong(in: try await Reader.app.text(in: try bill.imageFromPDF()))
        print("7 point column, of \(bill.amountCount) amounts: \(wrong)")
        #expect(columnFloor.holds(for: wrong), "\(wrong)")
    }

    /// Eight receipts of 16 amounts in the smallest print, 17 cm long, on dirty paper: four as
    /// pictures and four as scans in a PDF. A known weak spot: asking macOS for small print
    /// finds a few amounts fewer here than leaving it to macOS, though it makes fewer up.
    /// macOS 27 misses 35 of these 128 and gets 20 wrong. macOS 26 on GitHub's Mac misses 23 and
    /// gets 12 wrong.
    private var dirtyFloor: Floor {
        if #available(macOS 27, *) { Floor(missing: 41, misleading: 24) } else { Floor(missing: 29, misleading: 16) }
    }

    @Test func amountsOnDirtyReceiptsAreRead() async throws {
        var (count, errors) = (0, MadePage.AmountErrors())
        for (points, seed) in [(6.0, 1), (6, 2), (7, 1), (7, 2)] as [(Double, UInt64)] {
            let receipt = MadePage.receipt(points, length: 480, specks: 1500, seed: seed)
            for image in [receipt.image(dpi: 300), try receipt.imageFromPDF()] {
                let wrong = receipt.amountsWrong(in: try await Reader.app.text(in: image))
                count += receipt.amountCount
                errors.missing += wrong.missing
                errors.invented += wrong.invented
                errors.wronglySigned += wrong.wronglySigned
            }
        }
        print("Dirty receipts, of \(count) amounts: missing \(errors.missing.count), invented \(errors.invented.count), wrongly signed \(errors.wronglySigned.count)")
        #expect(count == 128 && dirtyFloor.holds(for: errors), "\(errors)")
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

    @Test func mistakesInAmountsAreToldApart() {
        let page = MadePage(points: 9, lines: ["£1.00", "-£2.50", "£3.00", "-£4.00", "£4.00", "£5.00"].enumerated().map { .init(text: $1, y: Double($0)) })
        let wrong = page.amountsWrong(in: "£1.00 £2.50 -£3.00 – £4.00 £4.00 £6.00")
        #expect(wrong.wronglySigned == ["-£2.50", "£3.00"] && wrong.missing == ["£5.00"] && wrong.invented == ["£6.00"], "\(wrong)")
        #expect(wrong.misleading == 3)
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
