import AppKit
import PDFKit
import Testing
@testable import YihaosNotch

/// Pages of a filled-in form, picked out of it, show the same answers.
final class PickedFormTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PickedFormTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A page with a box to tick and a "pick one", filled in. `page` adds to the page: a turn, a crop.
    private func form(_ name: String, ticked: Bool, choice: String, page: String = "") throws -> URL {
        let state = ticked ? "Yes" : "Off"
        func stream(_ extra: String, _ data: String) -> String { "<< \(extra) /Length \(data.utf8.count) >>\nstream\n\(data)\nendstream" }
        let shape = "/Type /XObject /Subtype /Form /BBox [0 0 40 40]"
        func radio(_ x: Int, _ value: String) -> String {
            "<< /Type /Annot /Subtype /Widget /Parent 7 0 R /AS /\(value == choice ? value : "Off") /F 4 /P 3 0 R /Rect [\(x) 100 \(x + 40) 140] /AP << /N << /\(value) 5 0 R /Off 6 0 R >> >> >>"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [8 0 R 7 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] \(page) /Resources << >> /Contents 4 0 R /Annots [8 0 R 9 0 R 10 0 R] >>",
            stream("", "0 0 1 rg 20 300 100 30 re f"),
            stream(shape, "0 0 40 40 re f"),
            stream(shape, "1 1 38 38 re S"),
            "<< /FT /Btn /Ff 49152 /T (payer) /V /\(choice) /Kids [9 0 R 10 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /\(state) /AS /\(state) /F 4 /P 3 0 R /Rect [60 200 100 240] /AP << /N << /Yes 5 0 R /Off 6 0 R >> >> >>",
            radio(60, "Private"), radio(160, "Public"),
        ]
        var pdf = "%PDF-1.7\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        pdf += "trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        let url = folder.appendingPathComponent(name)
        try Data(pdf.utf8).write(to: url)
        return url
    }

    /// The page as it shows, small enough to compare.
    private func picture(_ pdf: URL, page: Int) throws -> (size: CGSize, dark: [Bool]) {
        let document = try #require(PDFDocument(url: pdf)), page = try #require(document.page(at: page))
        defer { withExtendedLifetime(document) {} }
        guard case .image(let image) = Converters.render(page, scale: 1) else { throw ConvertError.failed("page") }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (CGSize(width: image.width, height: image.height), pixels.map { $0 < 128 })
    }

    @Test(arguments: ["", "/Rotate 90", "/CropBox [10 20 290 380]", "/Rotate 270 /CropBox [10 20 290 380]"])
    func answersStay(page: String) async throws {
        for ticked in [true, false] { for choice in ["Private", "Public", "Off"] {
            let file = try form("\(ticked) \(choice).pdf", ticked: ticked, choice: choice, page: page)
            let options = Converters.Options(pages: try PageSelection("1", last: 1))
            let (out, note) = try await Converters.convert(file, to: .somePages, options: options, into: folder) { _ in }
            #expect(note?.text == "Its pages with boxes to tick can't be filled in any more, so that every answer stays as it was." && note?.needsLook == false)
            let was = try picture(file, page: 0), made = try picture(out, page: 0)
            #expect(was.size == made.size)
            let changed = zip(was.dark, made.dark).count { $0 != $1 }
            #expect(was.dark.contains(true) && changed < 60, "\(changed) pixels changed: \(ticked), \(choice)")
        } }
    }
}
