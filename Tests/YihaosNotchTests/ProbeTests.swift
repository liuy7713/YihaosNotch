import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

/// Not to stay: what macOS 15 does where tests fail there.
@Suite(.serialized) struct ProbeTests {
    private func parts(_ image: CGImage, tallest: Double) -> [CGImage] {
        guard Double(image.height) > Double(image.width) * tallest, let halves = SecondReading.halves(of: image) else { return [image] }
        return parts(halves.upper, tallest: tallest) + parts(halves.lower, tallest: tallest)
    }

    private func read(_ images: [CGImage]) async throws -> String {
        var texts: [String] = []
        for image in images { texts.append(try await TextReading.lines(in: image)) }
        return texts.joined(separator: "\n")
    }

    private func note(_ name: String, _ page: MadePage, _ image: CGImage) async throws {
        for tallest in [100, 4, 2.5, 1.5, 0.8] {
            let images = parts(image, tallest: tallest)
            if tallest < 100, images.count == 1 { continue }
            let began = Date.now, text = try await read(images), wrong = page.amountsWrong(in: text)
            print("PROBE \(name), \(images.count) parts: \(page.amountCount) amounts, missing \(wrong.missing.count), misleading \(wrong.misleading), words \((page.wordsRead(in: text) * 100).rounded()) %, \((Date.now.timeIntervalSince(began) * 10).rounded() / 10) s")
        }
    }

    @Test func receipts() async throws {
        for (points, rows, dpi) in [(8.0, 16, 300.0), (8, 25, 300), (8, 40, 300), (8, 60, 300), (8, 90, 300), (8, 120, 300), (10, 40, 200), (10, 80, 200), (9, 60, 150)] {
            let page = MadePage.receipt(points, rows: rows, specks: 0)
            try await note("receipt \(points) pt, \(rows) rows, \(dpi) dpi", page, page.image(dpi: dpi))
        }
        for points in [7.0, 8, 10] {
            let bill = MadePage.bill(points)
            try await note("bill \(points) pt", bill, try bill.imageFromPDF())
            let prose = MadePage.prose(points)
            try await note("prose \(points) pt", prose, prose.image(dpi: 300))
        }
    }

    @Test func typed() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: "The office is offering\nfine coffee", attributes: [.font: NSFont.systemFont(ofSize: 9)])
            .draw(in: CGRect(x: 40, y: 10, width: 400, height: 40))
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
