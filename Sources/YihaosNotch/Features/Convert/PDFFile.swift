import Accelerate
import Compression
import CoreGraphics
import CryptoKit
import Foundation

/// A PDF with a picture on each page, which goes to the disk page by page. Core Graphics can
/// write one too, but keeps a copy of every picture until the end: 700 MB for 120 photos.
final class PDFFile {
    /// A picture as it goes into the file: a JPEG, or packed pixels with how clear each is.
    struct Picture: Sendable {
        let width: Int, height: Int
        let profile: Data
        let isGrey: Bool
        let bytes: Data
        /// Nil for a JPEG.
        let clearness: Data?
    }

    private var file: UnsafeMutablePointer<FILE>?
    /// Why something couldn't be written, as an `errno`; nil so far.
    private(set) var problem: Int32?
    private var written = 0
    /// Where each object begins. The first two are the catalogue and the list of pages.
    private var places = [0, 0]
    private var pages: [Int] = [], profiles: [Data: Int] = [:], pictures: [SHA256Digest: Int] = [:]

    /// Nil if there can't be a file at `url`.
    init?(_ url: URL) {
        guard let file = fopen(url.path, "w") else { return nil }
        self.file = file
        // Bytes above 127 say that it isn't text.
        write(Data("%PDF-1.4\n%".utf8) + [0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
    }

    deinit { if let file { fclose(file) } }

    /// Adds a page of `size` points with `picture` on it, a square of 1 by 1 until it's `placed`.
    func add(_ picture: Picture, size: CGSize, placed: CGAffineTransform) {
        let image = object(for: picture)
        let place = [placed.a, placed.b, placed.c, placed.d, placed.tx, placed.ty].map(Self.number).joined(separator: " ")
        let drawing = add("", Data("q \(place) cm /P Do Q".utf8))
        pages.append(add("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(Self.number(size.width)) \(Self.number(size.height))] "
            + "/Resources << /XObject << /P \(image) 0 R >> >> /Contents \(drawing) 0 R >>"))
    }

    /// Ends the PDF. Whether every byte of it is in the file: see `problem` if not.
    func close() -> Bool {
        begin(1)
        write("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
        begin(2)
        // A line each: PDF allows 255 characters in one, outside a stream.
        write("<< /Type /Pages /Count \(pages.count) /Kids [\n\(pages.map { "\($0) 0 R\n" }.joined())] >>\nendobj\n")
        let table = written
        write("xref\n0 \(places.count + 1)\n0000000000 65535 f \n")
        for place in places { write(String(repeating: "0", count: max(0, 10 - String(place).count)) + "\(place) 00000 n \n") }
        write("trailer\n<< /Size \(places.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n")
        // Its table has room for ten digits.
        if table > 9_999_999_999, problem == nil { problem = EFBIG }
        if let file, fclose(file) != 0, problem == nil { problem = errno }
        file = nil
        return problem == nil
    }

    // MARK: Objects

    /// The same picture twice is stored once.
    private func object(for picture: Picture) -> Int {
        var hash = SHA256()
        hash.update(data: Data("\(picture.width) \(picture.height)".utf8))
        hash.update(data: picture.profile)
        hash.update(data: picture.bytes)
        if let clearness = picture.clearness { hash.update(data: clearness) }
        let digest = hash.finalize()
        if let known = pictures[digest] { return known }
        let size = "/Type /XObject /Subtype /Image /Width \(picture.width) /Height \(picture.height) /BitsPerComponent 8"
        // Smooth when it's drawn at another size, as Core Graphics asks for too.
        var words = "\(size) /Interpolate true /Intent /Perceptual /ColorSpace [/ICCBased \(object(forProfileOf: picture)) 0 R]"
        if let clearness = picture.clearness {
            words += " /Filter /FlateDecode /SMask \(add("\(size) /ColorSpace /DeviceGray /Filter /FlateDecode", clearness)) 0 R"
        } else {
            words += " /Filter /DCTDecode"
        }
        let number = add(words, picture.bytes)
        pictures[digest] = number
        return number
    }

    private func object(forProfileOf picture: Picture) -> Int {
        if let known = profiles[picture.profile] { return known }
        let kind = picture.isGrey ? "/N 1 /Alternate /DeviceGray" : "/N 3 /Alternate /DeviceRGB"
        let number = add(kind, picture.profile)
        profiles[picture.profile] = number
        return number
    }

    /// Writes an object, a stream if it has `bytes`, and gives its number.
    private func add(_ words: String, _ bytes: Data? = nil) -> Int {
        places.append(0)
        begin(places.count)
        if let bytes {
            write("<< \(words) /Length \(bytes.count) >>\nstream\n")
            write(bytes)
            write("\nendstream\nendobj\n")
        } else {
            write("\(words)\nendobj\n")
        }
        return places.count
    }

    private func begin(_ number: Int) {
        places[number - 1] = written
        write("\(number) 0 obj\n")
    }

    /// As PDF writes them: no exponent, and a whole one without a point, which reads back exactly.
    private static func number(_ value: CGFloat) -> String {
        abs(value - value.rounded()) < 0.000005 ? String(Int(value.rounded())) : String(format: "%.5f", value)
    }

    private func write(_ words: String) { write(Data(words.utf8)) }

    /// Once something is missing, nothing after it is worth writing.
    private func write(_ data: Data) {
        guard let file, problem == nil else { return }
        if data.withUnsafeBytes({ fwrite($0.baseAddress, 1, $0.count, file) }) < data.count { problem = errno }
        written += data.count
    }
}

extension PDFFile.Picture {
    /// A JPEG made of `image`.
    init?(jpeg: Data, of image: CGImage) {
        guard let space = image.colorSpace, let profile = space.copyICCData() as Data? else { return nil }
        self.init(width: image.width, height: image.height, profile: profile, isGrey: space.model == .monochrome,
                  bytes: jpeg, clearness: nil)
    }

    /// The pixels in `drawing`, as `Converters.drawing` makes one that's partly clear: the colours, as
    /// they are where it isn't, and apart from them how clear each pixel is. Packed a row at a time,
    /// straight from the drawing: a copy of a photo's pixels can be 200 MB.
    init?(clear drawing: CGContext) {
        let width = drawing.width, height = drawing.height, stride = drawing.bytesPerRow
        guard drawing.bitsPerPixel == 32, drawing.alphaInfo == .premultipliedLast, let pixels = drawing.data,
              let profile = drawing.colorSpace?.copyICCData() as Data?,
              let colours = Packing(rowOf: width * 3), let clearness = Packing(rowOf: width) else { return nil }
        var plain = Data(count: width * 4)
        let flags = vImage_Flags(kvImageDoNotTile)
        let isDone = plain.withUnsafeMutableBytes { plain in
            func line(_ start: UnsafeMutableRawPointer, _ bytes: Int) -> vImage_Buffer {
                vImage_Buffer(data: start, height: 1, width: vImagePixelCount(width), rowBytes: bytes)
            }
            var plain = line(plain.baseAddress!, width * 4)
            return (0..<height).allSatisfy { y in
                var stored = line(pixels + y * stride, width * 4)
                return colours.add { row in
                    var colour = line(row, width * 3)
                    return vImageUnpremultiplyData_RGBA8888(&stored, &plain, flags) == kvImageNoError
                        && vImageConvert_RGBA8888toRGB888(&plain, &colour, flags) == kvImageNoError
                } && clearness.add { row in
                    var clear = line(row, width)
                    // The fourth of the four, whatever the name says.
                    return vImageExtractChannel_ARGB8888(&stored, &clear, 3, flags) == kvImageNoError
                }
            }
        }
        guard isDone, let bytes = colours.finish(), let mask = clearness.finish() else { return nil }
        self.init(width: width, height: height, profile: profile, isGrey: false, bytes: bytes, clearness: mask)
    }

    /// Rows of bytes packed one after another, in zlib's format, which PDFs use: Apple's has neither
    /// the two bytes before nor the sum after.
    private final class Packing {
        private final class Made { var bytes = Data([0x78, 0x9C]) }
        private let made = Made(), filter: OutputFilter
        private var row: Data
        private var (a, b) = (UInt32(1), UInt32(0))

        init?(rowOf count: Int) {
            row = Data(count: count)
            guard let filter = try? OutputFilter(.compress, using: .zlib, writingTo: { [made] in if let more = $0 { made.bytes += more } })
            else { return nil }
            self.filter = filter
        }

        /// `fill` puts the next row in place, or fails.
        func add(_ fill: (UnsafeMutableRawPointer) -> Bool) -> Bool {
            let isFilled = row.withUnsafeMutableBytes { bytes in
                guard fill(bytes.baseAddress!) else { return false }
                var at = 0
                while at < bytes.count {
                    // As many as can be added before 32 bits run over.
                    let end = min(at + 5552, bytes.count)
                    while at < end { a &+= UInt32(bytes[at]); b &+= a; at += 1 }
                    a %= 65521
                    b %= 65521
                }
                return true
            }
            return isFilled && (try? filter.write(row)) != nil
        }

        func finish() -> Data? {
            guard (try? filter.finalize()) != nil else { return nil }
            withUnsafeBytes(of: (b << 16 | a).bigEndian) { made.bytes += Data($0) }
            return made.bytes
        }
    }
}
