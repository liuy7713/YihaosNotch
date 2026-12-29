import AppKit
import Foundation
import PDFKit
@testable import YihaosNotch

/// Pages drawn for reading back, as a scanner or the app's own PDF route would give them,
/// and how much of what's on them was read.
struct MadePage: Sendable {
    /// Text at a place, in points from the page's top left.
    struct Line: Sendable {
        var text: String
        var x = 57.0
        var y: Double
        /// Where it ends, instead of where it starts.
        var isRightAligned = false
    }

    var size = CGSize(width: 595, height: 842)
    var points: Double
    var font = "Helvetica"
    var lines: [Line]
    /// Specks of dirt, up to four pixels at 300 dpi, and which ones: the same for the same seed.
    var specks = 0
    var seed: UInt64 = 20_261_226

    func image(dpi: Double) -> CGImage {
        let scale = dpi / 72, width = Int(size.width * scale), height = Int(size.height * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: specks > 0 ? 0.93 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var state = seed
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31)
        }
        for _ in 0..<specks {
            context.setFillColor(gray: random() * 0.6, alpha: 1)
            let side = 0.24 + random() * 0.72
            context.fill(CGRect(x: random() * size.width * scale, y: random() * size.height * scale,
                                width: side * scale, height: (0.24 + random() * 0.72) * scale))
        }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let font = NSFont(name: font, size: points) ?? .systemFont(ofSize: points)
        for line in lines {
            let text = NSAttributedString(string: line.text, attributes: [.font: font, .foregroundColor: NSColor(white: 0.1, alpha: 1)])
            text.draw(at: NSPoint(x: line.isRightAligned ? line.x - text.size().width : line.x,
                                  y: size.height - line.y - text.size().height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    /// The page as a scan in a PDF, of its own size or, as some programs save one, with a
    /// point for each pixel: then it's four times as wide as the paper was, at 300 dpi.
    func pdf(scannedAt dpi: Double = 300, aPointAPixel: Bool = false) -> Data {
        let data = NSMutableData(), scan = image(dpi: dpi)
        var box = CGRect(origin: .zero, size: aPointAPixel ? CGSize(width: scan.width, height: scan.height) : size)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.draw(scan, in: box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// That PDF's page as the app draws it to read it.
    func imageFromPDF(scannedAt dpi: Double = 300, aPointAPixel: Bool = false, scale: CGFloat? = nil) throws -> CGImage {
        guard let pdf = PDFDocument(data: pdf(scannedAt: dpi, aPointAPixel: aPointAPixel)), let page = pdf.page(at: 0) else { throw CocoaError(.fileReadCorruptFile) }
        // The page doesn't keep its document.
        return try withExtendedLifetime(pdf) {
            guard case .image(let image) = Converters.render(page, scale: scale
                ?? TextReading.scale(of: page.bounds(for: .cropBox).size, sharpest: TypedText(on: page).sharpest)) else { throw CocoaError(.fileReadCorruptFile) }
            return image
        }
    }

    // MARK: What was read of it

    /// The share of the page's words that are in `text`, each as often as it's there.
    func wordsRead(in text: String) -> Double {
        let wanted = Self.words(lines.map(\.text).joined(separator: " "))
        return Double(wanted.count - Self.missing(wanted, from: Self.words(text)).count) / Double(max(wanted.count, 1))
    }

    /// How many words in `text` aren't on the page.
    func wordsAdded(in text: String) -> Int {
        Self.missing(Self.words(text), from: Self.words(lines.map(\.text).joined(separator: " "))).count
    }

    /// What's wrong with the amounts read, each in one of the first three.
    struct AmountErrors: CustomStringConvertible {
        /// On the page, and not read with those figures.
        var missing: [String] = []
        /// Read, and nowhere on the page with those figures.
        var invented: [String] = []
        /// Read with its figures but the other sign; as it is on the page.
        var wronglySigned: [String] = []
        /// Those of the missing whose £ was read as a digit, "-£5.00" as "-25.00"; as they are
        /// on the page.
        var poundAsDigit: [String] = []

        /// Anyone who relies on these is misled, where one that's only missing is missed.
        var misleading: Int { invented.count + wronglySigned.count + poundAsDigit.count }
        var description: String {
            "missing \(missing), invented \(invented), wrongly signed \(wronglySigned), £ read as a digit \(poundAsDigit)"
        }

        static func += (all: inout AmountErrors, more: AmountErrors) {
            all.missing += more.missing
            all.invented += more.invented
            all.wronglySigned += more.wronglySigned
            all.poundAsDigit += more.poundAsDigit
        }
    }

    func amountsWrong(in text: String) -> AmountErrors {
        let wanted = Self.amounts(lines.map(\.text).joined(separator: "\n")), read = Self.amounts(text)
        var errors = AmountErrors(missing: Self.missing(wanted, from: read), invented: Self.missing(read, from: wanted))
        for amount in errors.missing {
            let other = amount.hasPrefix("-") ? String(amount.dropFirst()) : "-" + amount
            guard let found = errors.invented.firstIndex(of: other), let lost = errors.missing.firstIndex(of: amount) else { continue }
            errors.invented.remove(at: found)
            errors.missing.remove(at: lost)
            errors.wronglySigned.append(amount)
        }
        // Without the comma or full stop after one.
        var bare = text.matches(of: /(£\s*)?([0-9]+(?:[.,][0-9]+)*)/).filter { $0.output.1 == nil }.map { String($0.output.2) }
        for amount in errors.missing {
            let figure = amount.drop { !$0.isNumber }
            guard let found = bare.firstIndex(where: { $0.count == figure.count + 1 && $0.hasSuffix(figure) }) else { continue }
            bare.remove(at: found)
            errors.poundAsDigit.append(amount)
        }
        return errors
    }

    /// Read as they are on the page: figures, sign and currency.
    func amountsRight(in text: String) -> Int {
        let wrong = amountsWrong(in: text)
        return amountCount - wrong.missing.count - wrong.wronglySigned.count
    }

    /// How many amounts are beside the name they're beside on the page, and how many beside
    /// another: right after it, or as far down a column of amounts as it is down one of names.
    /// For names that are each on the page once.
    func amountsByName(in text: String) -> (right: Int, wrong: Int) {
        let printed = lines.map(\.text), names = printed.filter { !$0.contains("£") && !$0.hasSuffix(".") }
        var amounts: [String: String] = [:]
        for name in lines where names.contains(name.text) {
            amounts[name.text] = lines.filter { $0.y == name.y && $0.x > name.x && $0.text.contains("£") }.min { $0.x < $1.x }?.text
        }
        var right = 0, wrong = 0, above: [String] = [], beside: [String] = []
        func close() {
            for (name, amount) in zip(above.reversed(), beside.reversed()) {
                if amounts[name] == amount { right += 1 } else { wrong += 1 }
            }
            (above, beside) = ([], [])
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let found = Self.amounts(String(line)), name = names.first { line.contains($0) }
            if name != nil, !beside.isEmpty { close() }
            if let name { above.append(name) }
            beside += found
        }
        close()
        return (right, wrong)
    }

    /// Whether the names on a bill were read and next to none of the figures beside them, right
    /// or wrong: nothing in the text says that a column is gone.
    func hasLostItsAmounts(in text: String) -> Bool {
        let names = Self.items.count { text.contains($0) }
        let figures = text.matches(of: /[0-9]+[.,][0-9]+/).count
        return names * 4 >= Self.items.count * 3 && figures * 8 <= amountCount
    }

    var amountCount: Int { Self.amounts(lines.map(\.text).joined(separator: "\n")).count }

    private static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// "-£12.50" and "£3.00", with any kind of minus, up to a few spaces or a line away.
    static func amounts(_ text: String) -> [String] {
        text.matches(of: /([-‐‑–—−]\s*)?£\s*[0-9][0-9.,]*/).map { match in
            String(match.output.0.filter { !$0.isWhitespace }.map { "‐‑–—−".contains($0) ? "-" : $0 })
        }
    }

    /// What's in `wanted` more often than in `found`.
    private static func missing(_ wanted: [String], from found: [String]) -> [String] {
        var left = found.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return wanted.filter { word in
            guard let count = left[word], count > 0 else { return true }
            left[word] = count - 1
            return false
        }
    }

    // MARK: Pages

    /// 40 lines of ordinary sentences, whatever the size of the print.
    static func prose(_ points: Double) -> MadePage {
        MadePage(points: points, lines: sentences.enumerated().map { Line(text: $1, y: 60 + Double($0) * 18) })
    }

    static func columns(_ points: Double) -> MadePage {
        let half = sentences.map { $0.split(separator: " ").prefix(6).joined(separator: " ") }
        return MadePage(points: points, lines: half.enumerated().map { index, text in
            Line(text: text, x: index < 20 ? 57 : 310, y: 60 + Double(index % 20) * points * 1.5)
        })
    }

    static let sentences: [String] = {
        let who = ["The harbour office", "Every boat owner", "The storage company", "A new tenant", "The night porter"]
        let what = ["opens the north gate", "keeps a record of deposits", "answers letters about repairs", "checks the meters", "returns the spare keys"]
        let when = ["before six in the morning", "within fourteen days", "at the end of each quarter", "after the spring inspection"]
        let more = ["unless the weather is poor.", "and signs the list.", "without further notice.", "as clause nine explains.",
                    "whatever the season.", "if the manager agrees.", "and posts a copy."]
        return (0..<40).map { "\(who[$0 % 5]) \(what[($0 * 3 + $0 / 5) % 5]) \(when[$0 % 4]) \(more[$0 % 7])" }
    }()

    static let items = ["Mooring, north pier", "Electricity", "Early payment discount", "Winter storage", "Refund of deposit",
                        "Water", "Key returned", "Late fee", "Insurance", "Correction, March", "Cleaning", "Loyalty credit",
                        "Crane hire", "Rope", "Overpaid in May", "Parking"]
    static let figures = ["£1,150.00", "£0.50", "-£50.00", "£320.75", "-£12.00", "£7.50", "-£5.00", "£35.00", "£86.40", "-£118.25",
                          "£64.00", "-£9.99", "£240.00", "£3.80", "-£71.60", "£18.00"]

    /// Names on the left and amounts on the right, between two paragraphs.
    static func bill(_ points: Double) -> MadePage {
        let line = points * 1.4, first = 40 + 6 * line, last = first + Double(items.count) * points * 2 + line
        let rows = items.indices.flatMap { index in
            let y = first + Double(index) * points * 2
            return [Line(text: items[index], y: y), Line(text: figures[index], x: 480, y: y, isRightAligned: true)]
        }
        let around = (0..<5).flatMap { index in
            [Line(text: sentences[index], y: 40 + Double(index) * line), Line(text: sentences[index + 9], y: last + Double(index) * line)]
        }
        return MadePage(points: points, lines: rows + around)
    }

    /// Its amounts beside plain words, one under another or in two columns.
    static func plainRows(_ points: Double, inTwoColumns: Bool) -> MadePage {
        let names = ["Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel", "India", "Juliet", "Kilo", "Lima",
                     "Mike", "November", "Oscar", "Papa"]
        return MadePage(points: points, lines: names.indices.flatMap { index in
            let isRight = inTwoColumns && index >= 8, y = 80 + Double(isRight ? index - 8 : index) * points * 2
            return [Line(text: names[index], x: isRight ? 320 : 57, y: y),
                    Line(text: figures[index], x: isRight ? 540 : inTwoColumns ? 260 : 480, y: y, isRightAligned: true)]
        })
    }

    /// That bill in another font, and with other amounts for any `figures` but 0.
    static func bill(_ points: Double, font: String, figures: UInt64) -> MadePage {
        var page = bill(points), state = figures &* 7919
        page.font = font
        guard figures > 0 else { return page }
        func random(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % limit
        }
        for index in page.lines.indices where page.lines[index].text.contains("£") {
            let pounds = [random(10), random(100), random(1000)][random(3)], pence = random(100)
            page.lines[index].text = "\(random(3) == 0 ? "-" : "")£\(pounds).\(pence < 10 ? "0" : "")\(pence)"
        }
        return page
    }

    /// Only names and amounts, with each minus on its own, `gap` points before the amount.
    static func partedMinuses(_ points: Double, gap: Double) -> MadePage {
        let width = { (text: String) in (text as NSString).size(withAttributes: [.font: NSFont(name: "Helvetica", size: points)!]).width }
        return MadePage(points: points, lines: items.indices.flatMap { index in
            let y = 80 + Double(index) * points * 2, figure = figures[index].replacing("-", with: "")
            var lines = [Line(text: items[index], y: y)]
            if figures[index].hasPrefix("-") { lines.append(Line(text: "-", x: 480 - width(figure) - gap, y: y, isRightAligned: true)) }
            return lines + [Line(text: figure, x: 480, y: y, isRightAligned: true)]
        })
    }

    /// A till receipt, 80 mm wide and as long as what's on it, or `length` points, blank below.
    static func receipt(_ points: Double, rows: Int = 16, length: Double? = nil, specks: Int, seed: UInt64 = 20_261_226) -> MadePage {
        let step = points * 1.7
        return MadePage(size: CGSize(width: 227, height: length ?? 60 + Double(rows) * step), points: points, font: "Menlo",
                        lines: (0..<rows).flatMap { index in
            let y = 30 + Double(index) * step, amount = rows == figures.count ? figures[index] : "\(index % 3 == 0 ? "-" : "")£\(index * 7 + 3).\(10 + index % 90)"
            return [Line(text: items[index % items.count], x: 12, y: y), Line(text: amount, x: 215, y: y, isRightAligned: true)]
        }, specks: specks, seed: seed)
    }

    static func dirt(_ specks: Int) -> MadePage { MadePage(points: 10, lines: [], specks: specks) }

    static let chinese = ["每周三可以远程办公。", "押金在十四天内退还。", "请在六点以前关闭北门。", "维修费用由房东承担。", "合同到期前一个月通知。",
                          "办公室每天早上九点开门。", "未经同意不得转租。", "电费按实际用量计算。"]
    static let accented = ["Les clés sont rendues à la réception après l’été.", "Der Schlüssel hängt über der Tür im Gebäude.",
                           "El niño pagó la señal mañana en Logroño.", "Příliš žluťoučký kůň pěl ódy.", "Zażółć gęślą jaźń przy łóżku.",
                           "Størrelsen på båden er målt på ny."]

    static func other(_ lines: [String], _ points: Double, font: String = "Helvetica") -> MadePage {
        MadePage(points: points, font: font, lines: lines.enumerated().map { Line(text: $1, y: 80 + Double($0) * 24) })
    }

    /// The share of `lines`' characters read, for writing without spaces.
    func charactersRead(in text: String) -> Double {
        let wanted = lines.flatMap { $0.text.map(String.init) }, read = text.map(String.init)
        return Double(wanted.count - Self.missing(wanted, from: read).count) / Double(max(wanted.count, 1))
    }
}
