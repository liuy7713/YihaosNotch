import CoreGraphics
import Foundation

/// macOS can read every name on a bill in small print and pass over the whole column of amounts
/// beside them. Read again in two halves, a page's print is larger to it. That's only done for a
/// list without a single amount, so the second reading has none to contradict. One of the two
/// readings is kept whole: they're never mixed, so nothing is said that wasn't read.
enum SecondReading {
    /// Whether a page looks like a list that lost all its amounts: some short lines, and nothing
    /// that may be an amount.
    static func isWorthwhile(after text: String) -> Bool {
        let lines = Self.lines(of: text), short = lines.count { $0.count <= 40 && $0.split(whereSeparator: \.isWhitespace).count <= 5 }
        return short >= 3 && short * 5 >= lines.count * 2 && !lines.contains(where: mayHaveAmount)
    }

    /// The second only if the first has no amount and the second does, with nearly all the words
    /// of the first, and every line of it that has a number or a sign.
    static func better(of first: String, and second: String) -> String {
        guard isWorthwhile(after: first), lines(of: second).contains(where: mayHaveAmount),
              characters(second) * 10 >= characters(first) * 9 else { return first }
        let known = words(in: first), others = words(in: second)
        guard known.reduce(0, { $0 + min($1.value, others[$1.key] ?? 0) }) * 4 >= known.values.reduce(0, +) * 3 else { return first }
        var left = lines(of: second)
        for line in lines(of: first).map(plain) where line.contains(where: \.isNumber) || isSign(line.first) || isSign(line.last) {
            guard let index = left.firstIndex(where: { says($0, line) }) else { return first }
            left.remove(at: index)
        }
        return second
    }

    /// Whether a line has a currency, two decimals, a number with no more than a unit ("300", "CHF 16",
    /// "12 euros"), or only a minus. A date or a time is none of these.
    private static func mayHaveAmount(_ line: String) -> Bool {
        let line = line.replacing(/\b[0-9]{1,2}(?:[.\/][0-9]{1,2}[.\/](?:[0-9]{4}|[0-9]{2})|:[0-9]{2})(?![0-9.,])/, with: "")
        if line.contains(/\p{Sc}|[0-9]\s*[.,·•]\s*[0-9]{2}(?![0-9])/) { return true }
        let plain = plain(line)
        guard plain.contains(where: \.isNumber) else { return plain.count == 1 && isSign(plain.first) }
        return plain.count(where: \.isLetter) <= 3 || plain.first?.isNumber == true && line.split { !$0.isLetter }.count == 1
    }

    /// Whether a line is `plain`, or that with an amount after it: "Item 12" isn't "Item 1".
    private static func says(_ line: String, _ plain: String) -> Bool {
        var rest = line.lowercased()[...]
        for character in plain {
            rest = rest.drop(while: \.isWhitespace)
            guard rest.popFirst() == character else { return false }
        }
        return rest.first.map { !$0.isLetter && !$0.isNumber && !".,:/%".contains($0) } ?? true
    }

    private static func isSign(_ character: Character?) -> Bool { character.map { "-‐‑–—−()".contains($0) } ?? false }

    /// Lines with something in them, with wide figures and signs as ordinary ones.
    private static func lines(of text: String) -> [String] {
        text.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map(String.init)
    }

    private static func plain(_ line: String) -> String { line.filter { !$0.isWhitespace }.lowercased() }

    private static func words(in text: String) -> [Substring: Int] {
        text.lowercased()[...].split { !$0.isLetter }.filter { $0.count > 1 }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private static func characters(_ text: String) -> Int { text.count { !$0.isWhitespace } }

    /// A picture's upper and lower half, cut where the least is printed near the middle: between
    /// two lines, on light paper or dark.
    static func halves(of image: CGImage) -> (upper: CGImage, lower: CGImage)? {
        let width = 200, height = image.height
        guard height >= 100, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rows = height * 2 / 5..<height * 3 / 5
        // How much each row changes from left to right.
        let changes = rows.map { row in
            (1..<width).reduce(0) { $0 + abs(Int(pixels[row * width + $1]) - Int(pixels[row * width + $1 - 1])) }
        }
        // The middle of the calmest few rows.
        let reach = max(2, height / 600)
        var sum = changes[0..<2 * reach + 1].reduce(0, +), least = (sum: sum, row: reach)
        for row in reach + 1..<changes.count - reach {
            sum += changes[row + reach] - changes[row - reach - 1]
            if sum < least.sum { least = (sum, row) }
        }
        let cut = rows.lowerBound + least.row
        guard let upper = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cut)),
              let lower = image.cropping(to: CGRect(x: 0, y: cut, width: image.width, height: height - cut)) else { return nil }
        return (upper, lower)
    }
}
