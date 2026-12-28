import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Pictures that aren't all there: a download that stopped, or a card pulled out while
/// copying. ImageIO calls them complete, and gives the missing part as grey or black.
enum CutShort {
    enum Verdict: Equatable {
        case whole
        /// The end is missing. What there is of it can be used.
        case cut
        /// It comes out as nothing at all.
        case unusable
    }

    static func check(_ url: URL) -> Verdict {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .whole }
        return check(data)
    }

    /// Only from how the file is laid out: nothing is decoded. Kinds it doesn't know are whole.
    static func check(_ data: Data) -> Verdict {
        data.withUnsafeBytes { bytes in
            if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return jpegEnds(bytes) ? .whole : .cut }
            if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return pngEnds(bytes) ? .whole : .cut }
            if bytes.count > 12, bytes[4..<8].elementsEqual("ftyp".utf8) { return boxesFit(bytes) ? .whole : .unusable }
            return .whole
        }
    }

    /// Nothing of the picture came: it's the same all over.
    static func isBlank(_ image: CGImage) -> Bool {
        let side = 64
        var pixels = [UInt32](repeating: 0, count: side * side)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard context.makeImage() != nil else { return false }
        return pixels.allSatisfy { $0 == pixels[0] }
    }

    private static func number(_ bytes: UnsafeRawBufferPointer, at offset: Int, length: Int) -> UInt64 {
        bytes[offset..<(offset + length)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Its picture is followed by an end mark. The small picture a camera puts in front has one
    /// too, so what comes before the picture itself is stepped over.
    private static func jpegEnds(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var position = 2
        while position + 4 <= bytes.count {
            // Not laid out as expected: no telling.
            guard bytes[position] == 0xFF else { return true }
            let marker = bytes[position + 1]
            if marker == 0xFF { position += 1; continue }
            if marker == 0xDA {
                let rest = UnsafeRawBufferPointer(rebasing: bytes[(position + 2)...])
                return memmem(rest.baseAddress!, rest.count, [0xFF, 0xD9] as [UInt8], 2) != nil
            }
            position += 2 + Int(number(bytes, at: position + 2, length: 2))
        }
        return false
    }

    private static func pngEnds(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var position = 8
        while position + 12 <= bytes.count {
            let length = Int(number(bytes, at: position, length: 4))
            guard length <= bytes.count - position - 12 else { return false }
            if bytes[(position + 4)..<(position + 8)].elementsEqual("IEND".utf8) { return true }
            position += 12 + length
        }
        return false
    }

    /// HEIC and AVIF: a row of boxes that each say how long they are.
    private static func boxesFit(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var position = 0
        while position + 8 <= bytes.count {
            var size = number(bytes, at: position, length: 4)
            // To the end of the file.
            if size == 0 { return true }
            if size == 1 {
                guard position + 16 <= bytes.count else { return false }
                size = number(bytes, at: position + 8, length: 8)
            }
            guard size >= 8 else { return true }
            guard size <= UInt64(bytes.count - position) else { return false }
            position += Int(size)
        }
        return true
    }
}

extension Converters {
    /// `page` with its form drawn in place, if it has boxes to tick or choose from. In one
    /// PDF, boxes of the same name are one box: a form filled in by two people would show the
    /// first one's ticks on both, and "pick one" answers would go. (Typed text stays right.)
    /// Nil if it has none, and stays as it is. One that has them and can't be drawn is an error:
    /// as it is, its answers could change without a word.
    static func drawingForm(of page: PDFPage, named name: String) throws -> PDFPage? {
        // (Not for a button to press, which has no answer.)
        guard page.annotations.contains(where: { $0.widgetFieldType == .button && $0.widgetControlType != .pushButtonControl })
        else { return nil }
        let size = page.bounds(for: .cropBox).size
        var box = CGRect(origin: .zero, size: abs(page.rotation) % 180 == 90 ? CGSize(width: size.height, height: size.width) : size)
        let made = NSMutableData()
        guard let consumer = CGDataConsumer(data: made), let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw ConvertError.failed(name) }
        context.beginPDFPage(nil)
        page.draw(with: .cropBox, to: context)
        context.endPDFPage()
        context.closePDF()
        guard let drawn = PDFDocument(data: made as Data)?.page(at: 0) else { throw ConvertError.failed(name) }
        return drawn
    }

    /// The name for a folder of what's made from `base`. "Slides.key.pdf" would otherwise give a
    /// folder "Slides.key", which Finder takes for a Keynote file.
    static func folderName(_ base: String, of contents: String) -> String {
        let ext = (base as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext, conformingTo: .directory), !type.isDynamic else { return base }
        return "\(base) \(contents)"
    }
}
