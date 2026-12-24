import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// The words in photos and scanned pages, read by macOS on this Mac.
enum TextReading {
    /// A photo's text as a file. A TIFF of several pages (a scan) is read page by page.
    /// Returns a note when its pages couldn't be checked for damage.
    @concurrent
    static func photo(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws -> String? {
        let name = input.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(source) > 0
        else { throw ConvertError.unreadable(name) }
        let (indices, isTIFF, checked) = try Converters.pictures(in: source, of: input, named: name)
        var pages: [String] = []
        for (done, index) in indices.enumerated() {
            try Task.checkCancellation()
            guard let image = Converters.orientedImage(source, at: index) else {
                throw isTIFF ? ConvertError.badPage(name, number: index + 1) : .unreadable(name)
            }
            pages.append(try await text(in: image, named: name))
            progress(Double(done + 1) / Double(indices.count))
        }
        try save(pages, to: out, named: name)
        return checked ? nil : "Its pages couldn't be checked for damage, so make sure nothing's missing."
    }

    /// A PDF's text as a file. Returns a note when any of it was read from pictures.
    @concurrent
    static func pdf(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws -> String? {
        let (pages, scanned, whole) = try await pages(of: input, progress: progress)
        // Nothing had to be read: exactly what PDFKit gives for the whole document.
        try save(scanned == 0 ? [whole] : pages, to: out, named: input.lastPathComponent)
        return scanned == 0 ? nil : "Read from a scan, so check names and numbers."
    }

    /// The text of each page: what's in the file, or for a scan what can be read from the
    /// picture of it. Also how many pages were read that way, and what PDFKit gives for
    /// the whole document. Every page or none: one that can't be had throws.
    @concurrent
    static func pages(of input: URL, progress: @escaping Converters.Progress) async throws
        -> (pages: [String], scanned: Int, whole: String) {
        let name = input.lastPathComponent
        guard let pdf = PDFDocument(url: input) else { throw ConvertError.unreadable(name) }
        guard !pdf.isLocked else { throw ConvertError.locked(name) }
        guard pdf.pageCount > 0 else { throw ConvertError.noPages(name) }
        var pages: [String] = []
        var scanned = 0
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            let page = try Converters.page(index, of: pdf, named: name)
            var text = trimmed(page.string ?? "")
            if text.isEmpty || mayBeScan(page, text: text) {
                // 216 dpi: small print is lost at the 144 that's enough for looking at.
                switch Converters.render(page, scale: 3) {
                case .image(let image):
                    let read = try await self.text(in: image, named: name)
                    let joined = joining(own: text, read: read)
                    if joined != text { scanned += 1 }
                    text = joined
                case .tooLarge: throw ConvertError.tooLarge(name)
                case .failed: throw ConvertError.badPage(name, number: index + 1)
                }
            }
            pages.append(text)
            progress(Double(index + 1) / Double(pdf.pageCount))
        }
        return (pages, scanned, pdf.string ?? "")
    }

    // MARK: Scans with a little text of their own

    /// A scanner or an archive may add a footer or a stamp as real text, with the page
    /// itself still only a picture. A page that's mostly words has more than this.
    private static let fewCharacters = 1000
    /// About a third of a page at 100 dpi: more than a logo.
    private static let largePicture = 300_000

    private static func mayBeScan(_ page: PDFPage, text: String) -> Bool {
        characters(text) < fewCharacters && (page.pageRef.map(picturePixels) ?? 0) >= largePicture
    }

    /// Whether reading the picture of a page found clearly more than the page's own text,
    /// which is otherwise kept: it has no reading mistakes.
    static func saysMore(_ read: String, than own: String) -> Bool {
        let extra = characters(read) - characters(own)
        return own.isEmpty ? extra > 0 : extra > max(20, characters(own) / 5)
    }

    /// A page's own text and what was read from the picture of it: whichever says more,
    /// then the lines only the other has, so nothing either found goes missing.
    static func joining(own: String, read: String) -> String {
        let (main, other) = saysMore(read, than: own) ? (read, own) : (own, read)
        return [main, linesMissing(from: main, in: other)].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The lines of `read` that `own` doesn't have, however short: a scanned "Total £750"
    /// beside a typed footer. A line that's nearly the same as something in `own` is
    /// that, misread, unless its numbers differ.
    static func linesMissing(from own: String, in read: String) -> String {
        let known = pairs(own), numbers = Set(numbers(in: own))
        return read.split(whereSeparator: \.isNewline).filter { line in
            let line = String(line)
            guard Set(self.numbers(in: line)).isSubset(of: numbers) else { return true }
            let own = pairs(line)
            // One character, or none: a speck, or a rule.
            guard !own.isEmpty else { return false }
            return Double(own.intersection(known).count) < Double(own.count) * 0.6
        }.joined(separator: "\n")
    }

    /// Each two letters or digits that follow one another, whatever's between them.
    private static func pairs(_ text: String) -> Set<String> {
        let letters = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return Set(zip(letters, letters.dropFirst()).map { "\($0)\($1)" })
    }

    /// "1,150.00" is one number; a full stop after it isn't part of it.
    private static func numbers(in text: String) -> [String] {
        text.split { !($0.isNumber || $0 == "." || $0 == ",") }
            .map { $0.filter(\.isNumber) }.filter { !$0.isEmpty }
    }

    private static func characters(_ text: String) -> Int { text.count { !$0.isWhitespace } }

    /// The pixels of all the pictures a page can draw, also from inside its forms.
    private static func picturePixels(_ page: CGPDFPage) -> Int {
        // The page's own resources, or those of the group of pages it's in.
        var holder = page.dictionary
        for _ in 0..<32 {
            guard let dictionary = holder else { return 0 }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                return picturePixels(resources, depth: 0)
            }
            var parent: CGPDFDictionaryRef?
            holder = CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) ? parent : nil
        }
        return 0
    }

    private static func picturePixels(_ resources: CGPDFDictionaryRef, depth: Int) -> Int {
        var objects: CGPDFDictionaryRef?
        // A damaged file's forms may hold each other.
        guard depth < 4, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return 0 }
        var total = 0
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream) else { return true }
            var kind: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &kind), let kind else { return true }
            switch String(cString: kind) {
            case "Image":
                var width: CGPDFInteger = 0, height: CGPDFInteger = 0
                guard CGPDFDictionaryGetInteger(dictionary, "Width", &width),
                      CGPDFDictionaryGetInteger(dictionary, "Height", &height),
                      (1...100_000).contains(width), (1...100_000).contains(height) else { return true }
                total += width * height
            case "Form":
                var inner: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Resources", &inner), let inner {
                    total += picturePixels(inner, depth: depth + 1)
                }
            default: break
            }
            // Enough to know.
            return total < largePicture
        }, nil)
        return total
    }

    /// The text in `image`, or "" when there's none.
    static func text(in image: CGImage, named name: String) async throws -> String {
        do {
            let text = trimmed(try await leavingOnStop { try await recognize(image) })
            hasWorked = true
            return text
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ConvertError.failed(name)
        }
    }

    private static func recognize(_ image: CGImage) async throws -> String {
        if #available(macOS 26, *) {
            // Knows paragraphs, so a sentence isn't broken where its line ended.
            return try await RecognizeDocumentsRequest().perform(on: image)
                .map(\.document.text.transcript).joined(separator: "\n")
        }
        return try lines(in: image)
    }

    /// How macOS 15 reads it: line by line.
    static func lines(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// The first reading after an install or update waits up to half a minute while
    /// macOS prepares its model for the app, and can't be interrupted. Stop shouldn't
    /// wait for it: the work is left to end on its own and its result dropped.
    static func leavingOnStop<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let stream = AsyncThrowingStream<T, Error> { continuation in
            let task = Task.detached {
                do {
                    continuation.yield(try await work())
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        for try await result in stream { return result }
        throw CancellationError()
    }

    /// This version of the app has read text before, so it won't be slow to start.
    static var hasWorked: Bool {
        get { UserDefaults.standard.string(forKey: hasWorkedKey) == version }
        set { UserDefaults.standard.set(newValue ? version : nil, forKey: hasWorkedKey) }
    }

    private static let hasWorkedKey = "textReadingWorkedIn"
    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func save(_ pages: [String], to out: URL, named name: String) throws {
        let text = trimmed(pages.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        guard !text.isEmpty else { throw ConvertError.noText(name) }
        try (text + "\n").write(to: out, atomically: true, encoding: .utf8)
    }
}
