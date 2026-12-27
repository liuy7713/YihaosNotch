import CoreGraphics
import ImageIO
import os
import PDFKit
import UniformTypeIdentifiers
import Vision

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "TextReading")

/// The words in photos and scanned pages, read by macOS on this Mac.
enum TextReading {
    /// A photo's text as a file. A TIFF of several pages (a scan) is read page by page.
    /// Returns a note when its pages couldn't be checked for damage.
    @concurrent
    static func photo(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws -> String? {
        let name = input.lastPathComponent
        guard let file = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(file) > 0
        else { throw ConvertError.unreadable(name) }
        let (source, indices, isTIFF, checked) = try Converters.pictures(in: file, of: input, named: name)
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
        try save(scanned.isEmpty ? [whole] : pages, to: out, named: input.lastPathComponent)
        return scanned.isEmpty ? nil : "Read from a scan, so check names and numbers."
    }

    /// The text of each page: what's in the file, or for a scan what can be read from the
    /// picture of it. Also which pages were read that way, from 0, and what PDFKit gives for
    /// the whole document. Every page or none: one that can't be had throws.
    @concurrent
    static func pages(of input: URL, progress: @escaping Converters.Progress) async throws
        -> (pages: [String], scanned: Set<Int>, whole: String) {
        let name = input.lastPathComponent
        guard let pdf = PDFDocument(url: input) else { throw ConvertError.unreadable(name) }
        guard !pdf.isLocked else { throw ConvertError.locked(name) }
        guard pdf.pageCount > 0 else { throw ConvertError.noPages(name) }
        var pages: [String] = []
        var scanned: Set<Int> = []
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            let page = try Converters.page(index, of: pdf, named: name)
            var text = trimmed(page.string ?? "")
            if text.isEmpty || mayBeScan(page, text: text) {
                let typed = TypedText(on: page)
                switch Converters.render(page, scale: scale(of: page.bounds(for: .cropBox).size), leavingOut: typed.boxes) {
                case .image(let image):
                    let read = try await self.text(in: image, named: name)
                    let joined = joining(own: text, apart: typed.apart, seen: typed.seen, read: read)
                    if joined != text { scanned.insert(index) }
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

    /// How large to draw a page to read it: 216 dpi for A4, as small print is lost at the 144
    /// that's enough for looking at. A smaller page, such as a receipt, is drawn at up to 300
    /// dpi, for the same work at most: its print is small and often dirty.
    static func scale(of page: CGSize) -> CGFloat {
        let area = page.width * page.height
        guard area > 0 else { return 3 }
        return min(max(3, 3 * (595 * 842 / area).squareRoot()), 300 / 72)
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
    /// `seen` is the part of the page's text the reading could see too. `apart` is the
    /// rest: the same words in a picture are said once more, not the same ones.
    static func joining(own: String, apart: String, seen: String, read: String) -> String {
        let parts = saysMore(read, than: own) ? [read, apart, linesMissing(from: read, in: seen)]
            : [own, linesMissing(from: seen, in: read)]
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func joining(own: String, read: String) -> String { joining(own: own, apart: "", seen: own, read: read) }

    /// The lines of `read` that `own` doesn't have, however short: a scanned "Total £750"
    /// beside a typed footer. Only a line that's the same in every word, sign and number
    /// is left out, and only against whole lines of `own`, each once, with the same lines
    /// around it. A misread line is there twice then, which does less harm than losing
    /// "not" or a decimal point.
    ///
    /// So every word is in the joined text at least as often as in either of the two, and
    /// nothing is added only when all of `read` is in `own` in one piece. The tests hold
    /// it to both with made-up pages. The exception is a rule or a speck on a line of its
    /// own. One or two dashes are never taken for that: they may be an amount's minus.
    static func linesMissing(from own: String, in read: String) -> String {
        let known = Lines(own, keepingAmounts: false), found = Lines(read, keepingAmounts: true)
        var used = Set<Int>(), missing = Set<Int>()
        /// The lines last left out, and where they are in `own`.
        var last = (found: 0..<0, known: 0..<0)
        var line = 0
        while line < found.lines.count {
            let match = longestMatch(of: line, of: found, in: known, without: used)
            guard !match.found.isEmpty else {
                missing.insert(line)
                line += 1
                continue
            }
            // Next to each other here but not there: "Deposit", "Yes" isn't what
            // "Deposit", "No", "Pets", "Yes" says.
            if !last.found.isEmpty, last.found.upperBound == line, last.known.upperBound != match.known.lowerBound {
                missing.formUnion([line - 1, line])
            }
            used.formUnion(match.known)
            last = match
            line = match.found.upperBound
        }
        // What's only the sign or currency of the next line brings it along, and that one
        // whatever came before it.
        for line in missing.sorted() {
            var next = line
            while next + 1 < found.lines.count, found.lines[next].isAwaiting { next += 1; missing.insert(next) }
            var before = line
            while before > 0, found.lines[before - 1].isAwaiting { before -= 1; missing.insert(before) }
        }
        return missing.sorted().map { found.lines[$0].original }.joined(separator: "\n")
    }

    /// The most lines from `line` on that `known` has too, wherever either breaks them.
    private static func longestMatch(of line: Int, of found: Lines, in known: Lines, without used: Set<Int>)
        -> (found: Range<Int>, known: Range<Int>) {
        var best = (found: line..<line, known: 0..<0)
        // An amount with no name above it could belong to anything but a first line.
        let starts = found.lines[line].hasName ? known.lines.count : min(1, known.lines.count)
        for start in 0..<starts where !used.contains(start) {
            var at = known.lines[start].start, other = found.lines[line].start
            while at < known.text.count, other < found.text.count, known.text[at] == found.text[other] {
                at += 1
                other += 1
                guard let end = known.ends[at] else { continue }
                // Wherever the other text breaks its lines.
                if used.contains(end) { break }
                if let otherEnd = found.ends[other], otherEnd >= best.found.upperBound {
                    best = (line..<otherEnd + 1, start..<end + 1)
                }
            }
        }
        return best
    }

    /// A text as one row of characters to compare, and where its lines are in it.
    private struct Lines {
        private(set) var text: [Character] = []
        private(set) var lines: [Line] = []

        struct Line {
            var original: String
            var start: Int
            /// Not only a figure and what belongs to it.
            var hasName: Bool
            /// Ends in a mark or a currency, which may be the next line's.
            var isAwaiting: Bool
        }

        /// The line that ends before a character, with or without its full stop.
        private(set) var ends: [Int: Int] = [:]

        /// `keepingAmounts`: a line that's only a figure or a mark goes with the one before
        /// it, so that "Total" and "USD 750" below it aren't found in two unrelated places.
        init(_ whole: String, keepingAmounts: Bool) {
            let rows = whole.split(whereSeparator: \.isNewline).map { String($0) }
                .filter { !$0.allSatisfy(\.isWhitespace) }
            let roles = Figure.roles(of: rows)
            var groups: [(original: String, compared: String, hasName: Bool, isAwaiting: Bool)] = []
            for (index, row) in rows.enumerated() {
                // A rule or a speck isn't compared, unless it's beside an amount.
                let compared = !Self.isRule(row) || rows[max(0, index - 1)...min(rows.count - 1, index + 1)].contains { Figure.isAll(of: $0) || Figure.isAmount(in: $0) }
                let isAwaiting = compared ? roles[index] == .mark || roles[index] == .code || Figure.isAwaited(after: row) : nil
                if let last = groups.last, !compared || keepingAmounts && roles[index] != .words {
                    groups[groups.count - 1] = (last.original + "\n" + row, compared ? last.compared + "\n" + row : last.compared,
                                                last.hasName || roles[index] == .words, isAwaiting ?? last.isAwaiting)
                } else if compared {
                    groups.append((row, row, roles[index] == .words, isAwaiting == true))
                }
            }
            for (index, group) in groups.enumerated() {
                let words = Self.plain(group.compared)
                if let last = text.last, let first = words.first, !Self.isChinese(last), !Self.isChinese(first) {
                    text.append(" ")
                }
                lines.append(Line(original: group.original, start: text.count, hasName: group.hasName, isAwaiting: group.isAwaiting))
                text += words
                ends[text.count] = index
                if words.count > 1, ".,;:。，；：".contains(words[words.count - 1]) { ends[text.count - 1] = index }
            }
        }

        private static func isRule(_ row: String) -> Bool {
            let dashes = row.count { "-‐‑‒–—−".contains($0) }
            return row.allSatisfy { $0.isWhitespace || "|_-‐‑‒–—−=~.·•".contains($0) } && !(1...2).contains(dashes)
        }

        /// Without what only looks different: kinds of dashes and quotes, joined letters,
        /// more than one space, and any space beside a Chinese character.
        private static func plain(_ row: String) -> [Character] {
            var plain: [Character] = []
            var space = false
            for character in row {
                if character.isWhitespace { space = true; continue }
                for next in same[character].map(Array.init) ?? unjoined(character) {
                    if space, let last = plain.last, !isChinese(last), !isChinese(next) { plain.append(" ") }
                    space = false
                    plain.append(next)
                }
            }
            return plain
        }

        private static let same: [Character: String] = [
            "‐": "-", "‑": "-", "‒": "-", "–": "-", "—": "-", "−": "-", "‘": "'", "’": "'", "“": "\"", "”": "\"",
        ]

        /// "ﬁ" as "fi", and the look-alikes PDFs have for some Chinese characters.
        private static func unjoined(_ character: Character) -> [Character] {
            guard let value = character.unicodeScalars.first?.value,
                  (0xFB00...0xFB06).contains(value) || (0x2F00...0x2FDF).contains(value) else { return [character] }
            return Array(String(character).precomposedStringWithCompatibilityMapping)
        }

        /// Chinese and Japanese, and their punctuation: written without spaces. Not the
        /// wide digits and letters, where a space may tell two numbers apart.
        private static func isChinese(_ character: Character) -> Bool {
            guard let value = character.unicodeScalars.first?.value else { return false }
            return (0x2E80...0x9FFF).contains(value) || (0xFF00...0xFFEF).contains(value)
                && ![0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A].contains { $0.contains(value) }
        }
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
            let text = trimmed(try await leavingOnStop { try await persisting { try await recognize(image) } })
            hasWorked = true
            return text
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ConvertError.failed(name)
        }
    }

    /// The smallest print to read, as a share of the page's height: 4 points on A4. Left to
    /// itself macOS 26 passes over or misreads anything below 1/32 of it, which is most print.
    static let smallestPrint: Float = 0.005

    /// The smallest print to read the second time, as a share of the height of the page or half.
    private static let ordinaryPrint: Float = 0.025
    /// Lines below this share of the page's height are small print: about 9 points on A4.
    private static let smallLine: CGFloat = 0.0125

    /// On macOS 26 and later a page is read twice, the second time for ordinary print. Each way
    /// alone misses or misreads amounts that the other reads well.
    private static func recognize(_ image: CGImage) async throws -> String {
        guard #available(macOS 26, *) else { return try await lines(in: image) }
        let first = try await read(image, smallestPrint: smallestPrint)
        try Task.checkCancellation()
        do {
            return first.adding(try await secondReading(of: image, lineHeight: first.height))
        } catch {
            try Task.checkCancellation()
            log.error("Reading a page again failed, going on with the first: \(error, privacy: .public)")
            return first.text
        }
    }

    /// Small print is read in two halves, each larger to macOS than the page is, as it otherwise
    /// passes over columns of it.
    @available(macOS 26, *)
    private static func secondReading(of image: CGImage, lineHeight: CGFloat?) async throws -> PageReading {
        guard let lineHeight, lineHeight < smallLine else { return try await read(image, smallestPrint: ordinaryPrint) }
        var whole = PageReading(text: "", lines: [])
        for half in halves(of: image.height) {
            try Task.checkCancellation()
            guard let part = image.cropping(to: CGRect(x: 0, y: half.lowerBound, width: image.width, height: half.count)) else { continue }
            whole.lines += try await read(part, smallestPrint: ordinaryPrint).lines(from: half, of: image.height)
        }
        whole.text = whole.lines.map(\.text).joined(separator: "\n")
        return whole
    }

    /// The rows of pixels in the upper and the lower half of a page, both reaching a little over
    /// the middle, so that a line there is whole in one of them.
    static func halves(of height: Int) -> [Range<Int>] {
        let more = height / 25
        return [0..<min(height, height / 2 + more), max(0, height / 2 - more)..<height]
    }

    /// One reading by macOS, with nothing in it smaller than a share of the image's height.
    @available(macOS 26, *)
    static func read(_ image: CGImage, smallestPrint: Float) async throws -> PageReading {
        // Knows paragraphs, so a sentence isn't broken where its line ended.
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.minimumTextHeightFraction = smallestPrint
        let texts = try await request.perform(on: image).map(\.document.text)
        return PageReading(text: texts.map(\.transcript).joined(separator: "\n"), lines: texts.flatMap(\.lines).map { line in
            .init(text: line.transcript, corners: [line.topLeft, line.topRight, line.bottomRight, line.bottomLeft].map(\.cgPoint))
        })
    }

    /// How macOS 15 reads it: line by line. It holds on to its thread until it's done, and may
    /// need one of those that Swift's tasks share for that, so it isn't given one of them: on a
    /// Mac with few, a couple of these at once would wait for each other for good.
    static func lines(in image: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { reading in
            DispatchQueue.global(qos: .userInitiated).async {
                reading.resume(with: Result {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.automaticallyDetectsLanguage = true
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                })
            }
        }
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

    /// macOS can refuse a reading while it prepares its model for a new version of the app,
    /// and then do the same one without trouble: a failed one is tried again, twice at most.
    static func persisting<T: Sendable>(pauses: [Duration] = [.seconds(1), .seconds(3)],
                                        _ work: @Sendable () async throws -> T) async throws -> T {
        for pause in pauses {
            do { return try await work() } catch {
                try Task.checkCancellation()
                log.error("Reading text failed, trying again: \(error, privacy: .public)")
                try await Task.sleep(for: pause)
            }
        }
        return try await work()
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
