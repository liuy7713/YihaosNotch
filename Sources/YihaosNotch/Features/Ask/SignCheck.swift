import Foundation

/// Apple's model may leave out a minus it was given. This finds the amounts in what it
/// wrote that have a dash before them in the file but not in the reply, so that people can
/// look. It doesn't change them: a dash can also be an empty cell, or be between a name
/// and its price.
enum SignCheck {
    /// The amounts to check, as the reply has them.
    static func amounts(in reply: [String], against text: FileText) -> [String] {
        var unsigned: [(shown: String, key: String)] = []
        for line in reply {
            for figure in figures(in: line) where figure.isAmount || figure.key.count >= 3 {
                if !isDashed(figure, in: line, isList: false), !unsigned.contains(where: { $0.key == figure.key }) {
                    unsigned.append((figure.shown, figure.key))
                }
            }
        }
        guard !unsigned.isEmpty else { return [] }

        let passages = text.passages.map(\.text)
        var dashed = Set<String>()
        for (index, passage) in passages.enumerated() where passage.contains(where: \.isNumber) {
            let found = figures(in: passage).filter { figure in unsigned.contains { $0.key == figure.key } && !dashed.contains(figure.key) }
            guard !found.isEmpty else { continue }
            let near = passages[max(0, index - 4)..<min(passages.count, index + 5)].flatMap { $0.components(separatedBy: "\n") }
            let isList = near.count { hasBullet($0) && !(text.isFromScan && Figure.isAll(of: $0)) } >= 2
            for figure in found where isDashed(figure, in: passage, isList: isList) { dashed.insert(figure.key) }
        }
        return unsigned.filter { dashed.contains($0.key) }.map(\.shown)
    }

    /// "The file has a dash before £385. Check if it's a minus."
    static func note(for amounts: [String]) -> String? {
        switch amounts.count {
        case 0: nil
        case 1: "The file has a dash before \(amounts[0]). Check if it's a minus."
        case 2, 3: "The file has a dash before \(amounts.dropLast().joined(separator: ", ")) and \(amounts.last!). Check if they're minuses."
        default: "The file has a dash before \(amounts.count) of these amounts. Check if they're minuses."
        }
    }

    private static let dashes = "-‐‑‒–—−"

    private struct Found {
        /// With the currency sign right before it.
        var shown: String
        /// To compare it by: "1240" for "1,240.00".
        var key: String
        var range: Range<String.Index>
        /// It has a currency, a "%" or decimals.
        var isAmount: Bool
    }

    private static func figures(in text: String) -> [Found] {
        text.matches(of: /[0-9]+(?:[.,:][0-9]+)*/).compactMap { match in
            let digits = String(match.output)
            // A time, or a date.
            guard !digits.contains(":"), digits.count(where: { $0 == "." }) < 2 else { return nil }
            var key = digits.replacing(",", with: "")
            if key.contains(".") { key = String(key.reversed().drop { $0 == "0" }.drop { $0 == "." }.reversed()) }
            let before = text[..<match.range.lowerBound], after = text[match.range.upperBound...].drop { $0 == " " }
            let symbol = before.last.flatMap { $0.isCurrencySymbol ? String($0) : nil } ?? ""
            let word = after.prefix { $0.isLetter }
            let isAmount = withoutCurrency(before).hadOne || digits.contains(/[.,][0-9]/) || after.first.map { $0.isCurrencySymbol || "%‰°元".contains($0) } == true
                || Figure.isCurrency(word)
            return Found(shown: symbol + digits, key: key, range: match.range, isAmount: isAmount)
        }
    }

    /// Without the currency at its end: "- USD " as "- ".
    private static func withoutCurrency(_ before: Substring) -> (rest: Substring, hadOne: Bool) {
        var rest = before.trimmingSuffix(while: isGap)
        let start = rest.endIndex
        while let last = rest.last, last.isCurrencySymbol { rest = rest.dropLast() }
        let word = rest.reversed().prefix { $0.isASCII && $0.isLetter || $0 == "." }.reversed()
        if Figure.isCurrency(String(word).replacing(".", with: "")) { rest = rest.dropLast(word.count) }
        return rest.endIndex == start ? (before, false) : (rest, true)
    }

    private static func isGap(_ character: Character) -> Bool { character.isWhitespace || character == "*" }

    private static func hasBullet(_ line: String) -> Bool {
line.first.map(dashes.contains) == true && line.dropFirst().first?.isWhitespace == true
    }

    /// Whether there's a dash before a figure that may be its minus: not "10–15",
    /// "2026-12-24", a bullet, or a dash in a sentence.
    private static func isDashed(_ figure: Found, in text: String, isList: Bool) -> Bool {
        let (upToCurrency, _) = withoutCurrency(text[..<figure.range.lowerBound])
        let upToDash = upToCurrency.trimmingSuffix(while: isGap)
        // Said in words.
        if ["minus", "negative", "负", "負"].contains(where: { upToDash.lowercased().hasSuffix($0) }) { return true }
        guard let dash = upToDash.last, dashes.contains(dash) else { return false }
        let gap = upToCurrency[upToDash.endIndex...], before = upToDash.dropLast()
        guard let last = before.last else { return gap.isEmpty || !isList }
        // "10-15", "COVID-19", but "利润-¥1,860" and "Balance:-£385".
        if !isGap(last) { return FileText.isIdeograph(last) || ":：(（".contains(last) }

        let line = before.reversed().prefix { !$0.isNewline }
        let isFirst = line.allSatisfy(isGap)
        if isFirst {
            // Alone on its line, or tight, it isn't a bullet.
            return gap.isEmpty || gap.contains(where: \.isNewline) || !isList
        }
        // "£500 - £600"
        if line.first(where: { !isGap($0) }).map({ $0.isNumber || "%)".contains($0) }) == true { return false }
        if gap.isEmpty { return true }
        // "Savings - £385.00" at the end of a row, but not "less – £35 a month".
        let rest = text[figure.range.upperBound...].prefix { !$0.isNewline }
        return figure.isAmount && dash != "—" && !rest.split { !$0.isLetter }.contains { !Figure.isCurrency($0) }
    }
}

private extension Substring {
    func trimmingSuffix(while isIn: (Character) -> Bool) -> Substring {
        var text = self
        while let last = text.last, isIn(last) { text = text.dropLast() }
        return text
    }
}
