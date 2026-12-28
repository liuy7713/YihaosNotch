import AppKit
import PDFKit
import Testing
@testable import YihaosNotch

/// On a full disk macOS says a PDF was written when parts of it are missing.
struct WholeFileTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "whole-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// Three pages with a picture each, as PDFKit writes them.
    private func pdf() throws -> Data {
        let document = PDFDocument()
        for number in 0..<3 {
            let picture = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { rect in
                NSColor(hue: CGFloat(number) / 3, saturation: 1, brightness: 1, alpha: 1).setFill()
                rect.insetBy(dx: 20, dy: 20).fill()
                return true
            }
            document.insert(try #require(PDFPage(image: picture)), at: number)
        }
        return try #require(document.dataRepresentation())
    }

    private func file(_ data: Data) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).pdf")
        try data.write(to: url)
        return url
    }

    @Test func aWholePDFIsKept() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try file(pdf())
        try WholeFile.checkPDF(url, named: "a.pdf")
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// What a full disk leaves: a hole somewhere, with or without the ending after it.
    @Test func aPDFThatLostAPartIsRemoved() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = try pdf()
        for start in stride(from: 0, to: whole.count - 1100, by: max(1, whole.count / 40)) {
            for length in [1, 512, 1000] {
                var holed = whole
                holed.removeSubrange(start..<(start + length))
                let url = try file(holed)
                #expect(throws: ConvertError.self) { try WholeFile.checkPDF(url, named: "a.pdf") }
                #expect(!FileManager.default.fileExists(atPath: url.path), "\(length) bytes gone at \(start)")
            }
            #expect(try !WholeFile.isWholePDF(file(whole.prefix(start))), "cut off at \(start)")
        }
        #expect(!WholeFile.isWholePDF(folder.appending(path: "nothing.pdf")))
    }

    /// What the check doesn't see, and why that's no loss: a table that's damaged after its
    /// start. Whoever opens the PDF finds the pages without it, and nothing's missing from them.
    @Test func aDamagedTableStillHasEveryPage() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = try pdf(), table = try #require(whole.range(of: Data("xref\n".utf8))), end = try #require(whole.range(of: Data("trailer".utf8)))
        let wanted = try pictures(#require(PDFDocument(data: whole)))
        for start in stride(from: table.upperBound + 5, to: end.lowerBound - 40, by: 33) {
            var holed = whole
            holed.removeSubrange(start..<(start + 40))
            let url = try file(holed)
            #expect(WholeFile.isWholePDF(url))
            #expect(try pictures(#require(PDFDocument(url: url))) == wanted, "40 bytes gone at \(start)")
        }
    }

    private func pictures(_ pdf: PDFDocument) -> [Data?] {
        (0..<pdf.pageCount).map { pdf.page(at: $0)?.thumbnail(of: CGSize(width: 60, height: 60), for: .mediaBox).tiffRepresentation }
    }

    /// Endings that don't make sense are refused, not followed.
    @Test(arguments: ["startxref\n99999999999999999999999\n%%EOF", "startxref\n-4\n%%EOF", "startxref\n5000\n%%EOF",
                      "startxref\n%%EOF", "startxref", "startxref\n0\n%%EOF", ""])
    func strangeEndings(_ ending: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try !WholeFile.isWholePDF(file(Data("%PDF-1.4\n\(ending)".utf8))))
    }

    @Test func aTableInsideAnObjectCounts() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try WholeFile.isWholePDF(file(Data("%PDF-1.5\n7 0 obj\n<</Type/XRef>>\nstartxref\n9\n%%EOF\n".utf8))))
    }
}
