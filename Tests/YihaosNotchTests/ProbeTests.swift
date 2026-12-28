import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

/// Not to stay: what macOS 15 does where tests fail there.
@Suite(.serialized) struct ProbeTests {
    private func note(_ name: String, _ page: MadePage, _ ways: [(String, CGImage, Bool)]) async throws {
        for (way, image, whole) in ways {
            let text = whole ? try await TextReading.linesAtOnce(in: image) : try await TextReading.lines(in: image)
            let wrong = page.amountsWrong(in: text)
            print("PROBE \(name) | \(way) | \(page.amountCount) | \(wrong.missing.count) | \(wrong.misleading) | \((page.wordsRead(in: text) * 100).rounded())")
        }
    }

    @Test func receipts() async throws {
        for font in ["Helvetica", "CourierNewPSMT", "Georgia"] {
            for (points, rows, dpi, specks) in [(8.0, 50, 300.0, 0), (8, 70, 300, 1500), (9, 100, 200, 0), (8, 150, 300, 0)] {
                var page = MadePage.receipt(points, rows: rows, specks: specks, seed: 7)
                page.font = font
                let image = page.image(dpi: dpi)
                try await note("\(font) \(points), \(rows) rows, \(dpi) dpi, \(specks)", page, [("whole", image, true), ("parts", image, false)])
            }
        }
    }

    @Test func dirty() async throws {
        for points in [6.0, 7] {
            for specks in [300, 1500] {
                for seed in 11...18 as ClosedRange<UInt64> {
                    let receipt = MadePage.receipt(points, length: 480, specks: specks, seed: seed)
                    let usual = try receipt.imageFromPDF(), less = try receipt.imageFromPDF(scale: 3)
                    let cut = { (image: CGImage) in SecondReading.halves(of: image)! }
                    try await note("dirty", receipt, [("usual", usual, true), ("216", less, true)])
                    for (way, image) in [("usual halved", usual), ("216 halved", less)] {
                        let halves = cut(image), upper = try await TextReading.linesAtOnce(in: halves.upper), lower = try await TextReading.linesAtOnce(in: halves.lower)
                        let wrong = receipt.amountsWrong(in: upper + "\n" + lower)
                        print("PROBE dirty | \(way) | \(receipt.amountCount) | \(wrong.missing.count) | \(wrong.misleading) | 0")
                    }
                }
            }
        }
    }

    @Test func typed() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: "The office is offering\nfine coffee", attributes: [.font: NSFont.systemFont(ofSize: 14)])
            .draw(in: CGRect(x: 40, y: 10, width: 400, height: 60))
        context.endPDFPage()
        context.closePDF()
        let pdf = PDFDocument(data: data as Data)!, page = pdf.page(at: 0)!
        withExtendedLifetime(pdf) {
            print("PROBE string", (page.string ?? "nil").debugDescription, page.numberOfCharacters)
            let text = (page.string ?? "") as NSString
            for at in 0..<text.length {
                let range = NSRange(location: at, length: 1), selection = page.selection(for: range)
                print("PROBE", at, text.substring(with: range).debugDescription, selection?.string?.debugDescription ?? "nil", selection?.bounds(for: page) ?? .null)
            }
            let typed = TypedText(on: page)
            print("PROBE apart", typed.apart.debugDescription, "seen", typed.seen.debugDescription)
        }
    }
}
