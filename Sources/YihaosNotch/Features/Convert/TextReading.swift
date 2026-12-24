import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// The words in photos and scanned pages, read by macOS on this Mac.
enum TextReading {
    /// A photo's text as a file. A TIFF of several pages (a scan) is read page by page.
    @concurrent
    static func photo(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws {
        let name = input.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(source) > 0
        else { throw ConvertError.unreadable(name) }
        let isTIFF = (CGImageSourceGetType(source) as String?) == UTType.tiff.identifier
        let indices = isTIFF ? Array(0..<CGImageSourceGetCount(source)) : [CGImageSourceGetPrimaryImageIndex(source)]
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
    }

    /// A PDF's text: what's in the file, and for pages without any (scans), what can be
    /// read from the picture of them. Returns a note when any were read that way.
    @concurrent
    static func pdf(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws -> String? {
        let (pages, scanned, whole) = try await pages(of: input, progress: progress)
        // Nothing had to be read: exactly what PDFKit gives for the whole document.
        try save(scanned == 0 ? [whole] : pages, to: out, named: input.lastPathComponent)
        return scanned == 0 ? nil : "Read from a scan, so check names and numbers."
    }

    /// The text of each page, how many of them were read from the picture, and what
    /// PDFKit gives for the whole document.
    @concurrent
    static func pages(of input: URL, progress: @escaping Converters.Progress) async throws
        -> (pages: [String], scanned: Int, whole: String) {
        let name = input.lastPathComponent
        guard let pdf = PDFDocument(url: input) else { throw ConvertError.unreadable(name) }
        guard !pdf.isLocked else { throw ConvertError.locked(name) }
        var pages: [String] = []
        var scanned = 0
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            guard let page = pdf.page(at: index) else { throw ConvertError.badPage(name, number: index + 1) }
            var text = trimmed(page.string ?? "")
            if text.isEmpty {
                // 216 dpi: small print is lost at the 144 that's enough for looking at.
                switch Converters.render(page, scale: 3) {
                case .image(let image): text = try await self.text(in: image, named: name)
                case .tooLarge: throw ConvertError.tooLarge(name)
                case .failed: throw ConvertError.badPage(name, number: index + 1)
                }
                if !text.isEmpty { scanned += 1 }
            }
            pages.append(text)
            progress(Double(index + 1) / Double(pdf.pageCount))
        }
        return (pages, scanned, pdf.string ?? "")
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
