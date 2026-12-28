import CoreGraphics

/// macOS takes a £ for a 2 here and there: "£5.00" as "25.00". Shown only that line, it doesn't. So
/// where a page's other amounts have a £ and one that starts with a 2 has no currency, its line is
/// looked at again by itself, and changed only if that says exactly the same but for the £.
enum MisreadPound {
    /// Which of a page's lines to look at again. None if the page has more of them than amounts
    /// with a £: then going without a currency is how it's written.
    static func doubtful(_ lines: [String]) -> [Int] {
        let found = lines.indices.filter { !places(in: Array(lines[$0])).isEmpty }
        let pounds = lines.reduce(0) { $0 + $1.matches(of: /£\s*[0-9]/).count }
        return found.count <= min(pounds, most) ? found : []
    }

    /// A look takes about 50 ms.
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

    /// `line` with a £ for each 2 that's one in the `closer` look at it. Nil if there's none, or if
    /// they differ in anything else.
    static func mended(_ line: String, by closer: String) -> String? {
        var line = Array(line)
        let doubtful = places(in: line), closer = closer.filter { !$0.isWhitespace }, known = line.indices.filter { !line[$0].isWhitespace }
        guard known.count == closer.count else { return nil }
        var isMended = false
        for (index, character) in zip(known, closer) where plain(line[index]) != plain(character) {
            guard character == "£", doubtful.contains(index) else { return nil }
            line[index] = "£"
            isMended = true
        }
        return isMended ? String(line) : nil
    }

    /// The first 2 of each amount with two decimals and without a currency.
    private static func places(in line: [Character]) -> [Int] {
        line.indices.filter { start in
            guard line[start] == "2", start == 0 || !isPart(line[start - 1]),
                  let point = line[start...].firstIndex(where: { !$0.isWholeNumber && $0 != "," }), line[point] == "." else { return false }
            let end = line[(point + 1)...].firstIndex { !$0.isWholeNumber } ?? line.endIndex
            guard end - point == 3, start + 1 < point, line[start + 1] != "," else { return false }
            let before = line[..<start].last { !$0.isWhitespace }, after = line[end...].first { !$0.isWhitespace }
            return ![before, after].contains { $0?.isCurrencySymbol == true || $0 == "%" } && (end == line.endIndex || !isPart(line[end]))
        }
    }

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
