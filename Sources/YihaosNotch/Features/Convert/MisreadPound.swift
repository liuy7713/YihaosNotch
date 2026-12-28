import CoreGraphics
import Foundation

/// macOS takes a £ for a 2 here and there: "£5.00" as "25.00". Shown only that line, it doesn't. So
/// where a page's other amounts have a £ and one that starts with a 2 has no currency, its line is
/// looked at again by itself, and changed only if that says exactly the same but for the £.
enum MisreadPound {
    /// A line to look at again, and where the 2s are in it that may be a £.
    struct Doubt: Equatable { let line: Int, places: [Int] }

    /// What to look at again on a page. Nothing if it has more such amounts than ones with a £: then
    /// going without a currency is how it's written.
    static func doubts(_ lines: [String]) -> [Doubt] {
        let found = lines.indices.compactMap { line -> Doubt? in
            let before = line > 0 ? lines[line - 1] : "", after = line + 1 < lines.count ? lines[line + 1] : ""
            if isCurrency(before) || isCurrency(after) { return nil }
            let places = places(in: Array(lines[line]), between: Array(before), and: Array(after))
            return places.isEmpty ? nil : Doubt(line: line, places: places)
        }
        let pounds = lines.reduce(0) { $0 + $1.matches(of: /£\s*[0-9]/).count }
        return found.reduce(0) { $0 + $1.places.count } <= min(pounds, most) ? found : []
    }

    /// A look at a line takes about 50 ms.
    private static let most = 20

    /// Where each line is in `text`. Nil unless they make up all of it, one after another: with two
    /// lines alike, it couldn't be told which is which.
    static func places(of lines: [String], in text: String) -> [Range<String.Index>]? {
        var places: [Range<String.Index>] = [], rest = text[...]
        for line in lines {
            rest = rest.drop(while: \.isWhitespace)
            guard !line.isEmpty, rest.hasPrefix(line) else { return nil }
            let end = rest.index(rest.startIndex, offsetBy: line.count)
            places.append(rest.startIndex..<end)
            rest = rest[end...]
        }
        return rest.allSatisfy(\.isWhitespace) ? places : nil
    }

    /// `line` with a £ for each 2 at one of the `places` that's one in the `closer` look at it. Nil if
    /// there's none, or if they differ in anything else.
    static func mended(_ line: String, at places: [Int], by closer: String) -> String? {
        var line = Array(line)
        let closer = closer.filter { !$0.isWhitespace }, known = line.indices.filter { !line[$0].isWhitespace }
        guard known.count == closer.count else { return nil }
        var isMended = false
        for (index, character) in zip(known, closer) where plain(line[index]) != plain(character) {
            guard character == "£", places.contains(index) else { return nil }
            line[index] = "£"
            isMended = true
        }
        return isMended ? String(line) : nil
    }

    /// The first 2 of each amount with two decimals and without a currency, which may also be at the
    /// end of the line `before` or the beginning of the one `after`.
    private static func places(in line: [Character], between before: [Character], and after: [Character]) -> [Int] {
        line.indices.filter { start in
            guard line[start] == "2", start == 0 || !isPart(line[start - 1]),
                  let point = line[start...].firstIndex(where: { !$0.isWholeNumber && $0 != "," }), line[point] == "." else { return false }
            let end = line[(point + 1)...].firstIndex { !$0.isWholeNumber } ?? line.endIndex
            guard end - point == 3, start + 1 < point, line[start + 1] != ",", end == line.endIndex || !isPart(line[end]) else { return false }
            let left = Array(line[..<start].reversed()), right = Array(line[end...])
            return !(says(left, isBefore: true) ?? says(before.reversed(), isBefore: true, onOtherLine: true) ?? false)
                && !(says(right, isBefore: false) ?? says(after, isBefore: false, onOtherLine: true) ?? false)
        }
    }

    /// Whether the first thing beside an amount is its currency or a %, past signs, brackets and
    /// spaces. `text` is read away from the amount. Nil if there's nothing but those.
    private static func says(_ text: [Character], isBefore: Bool, onOtherLine: Bool = false) -> Bool? {
        guard let first = text.firstIndex(where: { isWord($0) || isSymbol($0) }) else { return nil }
        let word = text[first...].prefix(while: isWord), rest = text[word.endIndex...]
        // Also as in US$. A number is another amount, whatever it has beside it.
        if let symbol = rest.first, isSymbol(symbol), !word.contains(where: \.isNumber) {
            let isTouching = !onOtherLine && word.isEmpty && !text[..<first].contains(where: \.isWhitespace)
            let next = rest.dropFirst().first { isWord($0) || isSymbol($0) || $0.isWhitespace && !onOtherLine }
            // The £ of the next amount, or the % of the one before.
            return isTouching || next?.isNumber != true || !onOtherLine && symbol != "£" && symbol != "%"
        }
        // The next line may begin with any word.
        return (isBefore || !onOtherLine) && currencies.contains(String(isBefore ? word.reversed() : Array(word)).uppercased())
    }

    /// Nothing but a currency: its symbol, code or name, as in a column of its own.
    private static func isCurrency(_ line: String) -> Bool {
        let word = line.filter(isWord)
        return currencies.contains(word.uppercased()) || word.count <= 3 && !word.contains(where: \.isNumber) && line.contains(where: isSymbol)
    }

    /// The common codes, and some names. Some codes are words too (CUP, TOP, ALL): an amount beside
    /// one of those only stays as it was read.
    private static let currencies = Set(Locale.commonISOCurrencyCodes)
        .union(["RMB", "CNH", "KR", "KČ", "ZŁ", "FT", "LEI", "RS", "FR", "EURO", "EUROS", "DOLLAR", "DOLLARS", "POUND", "POUNDS", "STG"])

    private static func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    private static func isSymbol(_ character: Character) -> Bool { character.isCurrencySymbol || character == "%" }

    private static func isPart(_ character: Character) -> Bool { character.isLetter || character.isNumber || ".,:/".contains(character) }

    private static func plain(_ character: Character) -> Character { "‐‑‒–—−".contains(character) ? "-" : character }

    /// Only that line, on white, with room around it.
    static func closeUp(of box: CGRect, in image: CGImage) -> CGImage? {
        let height = box.height, area = box.insetBy(dx: -height, dy: -height / 5).integral
        let page = area.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)), room = (height * 1.5).rounded()
        guard height >= 1, !page.isEmpty, let line = image.cropping(to: page),
              let context = CGContext(data: nil, width: Int(page.width + room * 2), height: Int(page.height + room * 2), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.draw(line, in: CGRect(origin: CGPoint(x: room, y: room), size: page.size))
        return context.makeImage()
    }
}
