import CoreGraphics
import ImageIO
import os
import PDFKit
import UniformTypeIdentifiers
import Vision

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "TextReading")

/// The words in photos and scanned pages, read by macOS on this Mac.
enum TextReading {
    /// What goes with every text read from a picture: nothing in it shows what was missed.
    static let reminder = "Check names, amounts and signs against the original. Some rows or columns may be missing."

    /// A photo's text as a file. A TIFF of several pages (a scan) is read page by page.
    /// The note also says when its pages couldn't be checked for damage.
    @concurrent
    static func photo(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws -> ConvertNote {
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
        return checked ? .init(kind: .readFromPictures, text: reminder)
            : .init(kind: .unchecked, text: "Its pages couldn't be checked for damage, so make sure nothing's missing. " + reminder)
    }

    /// A PDF's text as a file. Returns a note when any of it was read from pictures.
    @concurrent
    static func pdf(_ input: URL, out: URL, progress: @escaping Converters.Progress) async throws -> ConvertNote? {
        let (pages, scanned, whole) = try await pages(of: input, progress: progress)
        // Nothing had to be read: exactly what PDFKit gives for the whole document.
        try save(scanned.isEmpty ? [whole] : pages, to: out, named: input.lastPathComponent)
        return scanned.isEmpty ? nil : .init(kind: .readFromPictures, text: reminder)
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
                switch Converters.render(page, scale: scale(of: page.bounds(for: .cropBox).size, sharpest: typed.sharpest), leavingOut: typed.boxes) {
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
    ///
    /// A page far larger than paper is most often a scan or a photo saved with a point for each
    /// pixel, and three times that size took up to 1 GB to read. So one that's only pictures is
    /// drawn with 28 megapixels at most, or more if the `sharpest` of them, in pixels a point, has
    /// more to show. Made-up bills and receipts were read as well as before with that many; with
    /// just the picture's own pixels, or as few as A4 has, some bills lost a column of amounts.
    static func scale(of page: CGSize, sharpest: CGFloat? = nil) -> CGFloat {
        let area = page.width * page.height
        guard area > 0 else { return 3 }
        let usual = min(max(3, 3 * (595 * 842 / area).squareRoot()), 300 / 72)
        guard let sharpest else { return usual }
        return min(usual, max(1, (28_000_000 / area).squareRoot(), sharpest))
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

    /// The text in `image`, or "" when there's none. A list without amounts is read twice: see
    /// `SecondReading`.
    static func text(in image: CGImage, named name: String) async throws -> String {
        let first: String
        do {
            first = try await reading(image)
            hasWorked = true
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ConvertError.failed(name)
        }
        return try await text(in: image, after: first)
    }

    /// The first reading, or a second one that has the amounts it lacks.
    static func text(in image: CGImage, after first: String) async throws -> String {
        guard #available(macOS 26, *), SecondReading.isWorthwhile(after: first), let halves = SecondReading.halves(of: image)
        else { return first }
        do {
            let read = [try await reading(halves.upper), try await reading(halves.lower)]
            return SecondReading.better(of: first, and: read.filter { !$0.isEmpty }.joined(separator: "\n"))
        } catch {
            // There's a reading all the same.
            try Task.checkCancellation()
            return first
        }
    }

    static func reading(_ image: CGImage) async throws -> String {
        trimmed(try await leavingOnStop { try await persisting { try await recognize(image) } })
    }

    /// The smallest print to read, as a share of the page's height: 4 points on A4. Left to
    /// itself macOS 26 passes over or misreads anything below 1/32 of it, which is most print.
    private static let smallestPrint: Float = 0.005

    /// macOS 26 has crashed, rarely, inside its own text reading with several going on in one
    /// program, and takes the app with it. On macOS 15, 26 at once have waited
    /// for each other for good. So the app has one at a time, whoever asks.
    private static let turns = Turns()

    private static func recognize(_ image: CGImage) async throws -> String {
        if #available(macOS 26, *) {
            let read = try await documents(in: image)
            let text = read.map(\.document.text.transcript).joined(separator: "\n")
            return try await mendingPounds(text, lines: read.flatMap(\.document.text.lines), of: image)
        }
        return try await lines(in: image)
    }

    /// This knows paragraphs, so a sentence isn't broken where its line ended.
    @available(macOS 26, *)
    private static func documents(in image: CGImage) async throws -> [DocumentObservation] {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.minimumTextHeightFraction = smallestPrint
        return try await turns.run { [request] in try await request.perform(on: image) }
    }

    /// `text`, with a £ where one was taken for a 2: see `MisreadPound`.
    @available(macOS 26, *)
    private static func mendingPounds(_ text: String, lines: [RecognizedTextObservation], of image: CGImage) async throws -> String {
        let said = lines.map(\.transcript), doubts = MisreadPound.doubts(said)
        guard !doubts.isEmpty, let places = MisreadPound.places(of: said, in: text) else { return text }
        var mended = "", from = text.startIndex
        for doubt in doubts {
            let index = doubt.line, box = lines[index].boundingRegion.boundingBox.toImageCoordinates(CGSize(width: image.width, height: image.height), origin: .upperLeft)
            guard let closeUp = MisreadPound.closeUp(of: box, in: image) else { continue }
            do {
                let closer = try await documents(in: closeUp).map(\.document.text.transcript).joined(separator: "\n")
                guard let line = MisreadPound.mended(said[index], at: doubt.places, by: closer) else { continue }
                mended += text[from..<places[index].lowerBound] + line
                from = places[index].upperBound
            } catch { try Task.checkCancellation() }
        }
        return mended + text[from...]
    }

    /// How macOS 15 reads it: line by line, and a long receipt in parts. (Tests see each `reading`.)
    static func lines(in image: CGImage, reading: @escaping @Sendable (CGImage) async throws -> String = linesAtOnce) async throws -> String {
        var texts: [String] = []
        for part in parts(of: image) {
            try Task.checkCancellation()
            texts.append(try await turns.run { try await reading(part) })
        }
        return texts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// macOS 15 makes a long picture small to read it, and its print with it: of a receipt nine
    /// times as long as it's wide it read no amount at all, and in parts nearly every one. Cut
    /// between lines, and only what's longer than a page or a phone's screen.
    static func parts(of image: CGImage) -> [CGImage] {
        func cut(_ part: CGImage) -> [CGImage] {
            guard part.height * 2 > part.width * 3, let halves = SecondReading.halves(of: part) else { return [part] }
            return cut(halves.upper) + cut(halves.lower)
        }
        return image.height * 2 > image.width * 5 ? cut(image) : [image]
    }

    /// It holds on to its thread until it's done, and may need one of those that Swift's tasks
    /// share for that, so it isn't given one of them: on a Mac with few, a couple of these at once
    /// would wait for each other for good.
    static func linesAtOnce(in image: CGImage) async throws -> String {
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

/// Does one thing at a time, in the order they were asked for. One that's stopped while it
/// waits is never begun.
actor Turns {
    private var last: Task<Void, Never>?

    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = last
        let turn = Task {
            await before?.value
            try Task.checkCancellation()
            return try await work()
        }
        last = Task { _ = await turn.result }
        return try await withTaskCancellationHandler { try await turn.value } onCancel: { turn.cancel() }
    }
}
