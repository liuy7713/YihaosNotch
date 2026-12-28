import CoreGraphics
import Foundation
import RegexBuilder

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
    /// of the first, and every line of it that has a number or a sign, unchanged. A sign or a
    /// currency by itself is no amount, and may belong to any number near it.
    static func better(of first: String, and second: String) -> String {
        var left = lines(of: second)
        guard isWorthwhile(after: first), left.contains(where: hasAmount), !left.contains(where: isOnlySymbols),
              characters(second) * 10 >= characters(first) * 9 else { return first }
        let known = words(in: first), others = words(in: second)
        guard known.reduce(0, { $0 + min($1.value, others[$1.key] ?? 0) }) * 4 >= known.values.reduce(0, +) * 3 else { return first }
        let before = lines(of: first).map(plain)
        // What may go with the number above it: no letters, or a code such as "CR" that's new.
        let loose = left.map { line in line.count(where: \.isLetter) <= 3 && !before.contains(where: plain(line).hasPrefix) }
        for line in before where line.contains(where: \.isNumber) || isSign(line.first) || isSign(line.last) {
            guard let index = left.indices.first(where: { index in
                // A fragment above it may be the number's as well: ".50" over "Total 125".
                (index == 0 || !loose[index - 1] || left[index - 1].isEmpty || isWhole(left[index - 1])) && says(left[index], line, then: index + 1 < left.count && loose[index + 1] ? left[index + 1] : "")
            }) else { return first }
            left[index] = ""
        }
        return second
    }

    /// Whether a line may be an amount: that, a number with no more than a unit ("300", "CHF 16",
    /// "12 euros"), or a symbol by itself.
    private static func mayHaveAmount(_ line: String) -> Bool {
        if hasAmount(line) || line.contains(/\p{Sc}/) || isOnlySymbols(line) { return true }
        let line = withoutOthers(line), plain = plain(line)
        guard plain.contains(where: \.isNumber) else { return false }
        return plain.count(where: \.isLetter) <= 3 || plain.first?.isNumber == true && line.split { !$0.isLetter }.count == 1
    }

    /// Whether a line has figures with a currency or with two decimals.
    private static func hasAmount(_ line: String) -> Bool {
        withoutOthers(line).contains(/\p{Sc}\s*[0-9]|[0-9]\s*\p{Sc}|[0-9]\s*[.,·•]\s*[0-9]{2}(?![0-9])/)
    }

    /// Whether a line is one amount, with nothing missing before it.
    private static func isWhole(_ line: String) -> Bool {
        line.wholeMatch(of: /\s*[-(]?\s*\p{Sc}?\s*[0-9][0-9,. ]*[.,][0-9]{2}\s*\p{Sc}?\s*[-)]?\s*/) != nil
    }

    private static func isOnlySymbols(_ line: String) -> Bool {
        let line = plain(line)
        return line.count <= 2 && line.allSatisfy { isSign($0) || $0.isCurrencySymbol }
    }

    /// Without the figures that aren't amounts: dates, times, percentages and versions.
    private static func withoutOthers(_ line: String) -> String {
        line.contains(where: \.isNumber) ? line.replacing(others, with: "") : line
    }

    // Only ever read. Made once, as that takes longer than looking at a line with it.
    private nonisolated(unsafe) static let others = Regex {
        ChoiceOf {
            /\b[0-9]{1,2}(?:[.\/][0-9]{1,2}[.\/](?:[0-9]{4}|[0-9]{2})|:[0-9]{2})(?![0-9.,])/
            /\b[0-9]{4}-[0-9]{2}-[0-9]{2}\b/
            /\b[0-9]{1,2}\s*(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s*[0-9]{4}\b/.ignoresCase()
            /\b[0-9]+(?:[.,][0-9]+)?\s*%/
            /\bv(?:er(?:sion)?)?\.?\s*[0-9]+(?:\.[0-9]+)+/.ignoresCase()
        }
    }

    /// Whether a line is `plain`, with nothing after it or a price that can't be part of it: after
    /// a number, one that starts with its currency. What follows may be on the next line.
    private static func says(_ line: String, _ plain: String, then next: String) -> Bool {
        var rest = line.lowercased()[...]
        for character in plain {
            rest = rest.drop(while: \.isWhitespace)
            guard rest.popFirst() == character else { return false }
        }
        let after = rest + " " + next
        if after.allSatisfy(\.isWhitespace) { return true }
        let price = /\s+\p{Sc}[0-9][0-9.,]*(?:\s.*)?/, bare = /\s*(?:\p{Sc}\s*)?[0-9][0-9.,]*\s*/
        return after.wholeMatch(of: price) != nil || plain.last?.isNumber != true && hasAmount(after) && after.wholeMatch(of: bare) != nil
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
