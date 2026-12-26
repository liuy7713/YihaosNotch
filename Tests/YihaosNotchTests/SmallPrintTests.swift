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
            case .macOS15: try await TextReading.lines(in: image)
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

    /// Each with its sign and every figure.
    @Test(arguments: Reader.allCases) func amountsOnABillAreRead(by reader: Reader) async throws {
        let bill = MadePage.bill(7)
        let text = try await reader.text(in: try bill.imageFromPDF())
        let wrong = bill.amountsWrong(in: text)
        #expect(wrong.lost.count <= 2 && wrong.added.count <= 1, "\(wrong) in \(text)")
    }

    @Test(arguments: Reader.allCases) func aMinusApartFromItsAmountIsRead(by reader: Reader) async throws {
        let bill = MadePage.partedMinuses(9, gap: 8)
        let text = try await reader.text(in: try bill.imageFromPDF())
        let wrong = bill.amountsWrong(in: text)
        #expect(wrong.lost.count <= 2 && wrong.added.count <= 1, "\(wrong) in \(text)")
    }

    @Test(arguments: Reader.allCases) func aLongReceiptIsRead(by reader: Reader) async throws {
        let receipt = MadePage.receipt(8, rows: 120, specks: 0)
        let text = try await reader.text(in: receipt.image(dpi: 300))
        #expect(receipt.amountsWrong(in: text).lost.count <= 20, "\(text)")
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
