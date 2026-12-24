import Foundation

/// Finds the amounts in a summary or answer whose sign people should look at: Apple's model
/// may leave out a minus, and a dash with a space after it may not be one. (It can also be
/// an empty cell, a bullet, or be between a name and its price.) It doesn't change them.
enum SignCheck {
    /// What's before or right after a figure.
    private enum Sign {
        case none
        /// A dash that may be its minus: "- £385", or one on the line above.
        case unclear
        /// "-£385", "minus £385", "£385-".
        case minus
    }

    /// The amounts to check, as the reply has them: with a minus where the file's dash may
    /// not be one, and any other way where the file has a dash. Nothing else in the file
    /// makes up for that: the same figure may be there for something else.
    static func amounts(in reply: [String], against text: FileText) -> [String] {
        var said: [(figure: Found, isNegative: Bool)] = []
        for line in reply {
            for figure in figures(in: line) where figure.isAmount || figure.key.count >= 3 {
                said.append((figure, sign(of: figure, in: line) == .minus))
            }
        }
        guard !said.isEmpty else { return [] }

        let keys = Set(said.map(\.figure.key))
        var dashed = Set<String>(), unclear = Set<String>()
        for (index, passage) in text.passages.enumerated() where passage.text.contains(where: \.isNumber) {
            if Task.isCancelled { return [] }
            let found = figures(in: passage.text).filter { keys.contains($0.key) }
            guard !found.isEmpty else { continue }
            // Which of them the model was given with a minus.
            let model = text.forModel[index]
            let given = Set(figures(in: model).filter { sign(of: $0, in: model) == .minus }.map(\.key))
            for figure in found {
                let sign = sign(of: figure, in: passage.text), isGiven = given.contains(figure.key)
                if sign == .unclear || sign == .none && isGiven { unclear.insert(figure.key) }
                if sign == .minus || isGiven || sign == .unclear && !isListed(figure, at: index, in: text) { dashed.insert(figure.key) }
            }
        }
        var result: [Found] = []
        for (figure, isNegative) in said where (isNegative ? unclear : dashed).contains(figure.key) {
            if !result.contains(where: { $0.key == figure.key && $0.currency == figure.currency }) { result.append(figure) }
        }
        return result.map { $0.currency + $0.digits }
    }

    /// "- £385 from the raffle", in a list of such lines on its page. Not "- £385" alone.
    private static func isListed(_ figure: Found, at index: Int, in text: FileText) -> Bool {
        let passage = text.passages[index]
        guard isFirst(figure, in: passage.text), hasWords(after: figure, in: passage.text) else { return false }
        let near = text.passages[max(0, index - 4)..<min(text.passages.count, index + 5)].filter { $0.page == passage.page }
        return near.flatMap { $0.text.components(separatedBy: "\n") }.count(where: Figure.startsWithDash) >= 2
    }

    /// Whether its line goes on with more than a currency.
    private static func hasWords(after figure: Found, in text: String) -> Bool {
        text[figure.range.upperBound...].prefix { !$0.isNewline }.split { !$0.isLetter }.contains { !Figure.isCurrency($0) }
    }

    /// "The file has a dash next to £385. Check if it's a minus."
    static func note(for amounts: [String]) -> String? {
        switch amounts.count {
        case 0: nil
        case 1: "The file has a dash next to \(amounts[0]). Check if it's a minus."
        case 2, 3: "The file has a dash next to \(amounts.dropLast().joined(separator: ", ")) and \(amounts.last!). Check if they're minuses."
        default: "The file has a dash next to \(amounts.count) of these amounts. Check if they're minuses."
        }
    }

    // MARK: Figures

    private struct Found {
        /// The currency sign right before it, if any: "US$".
        var currency: String
        var digits: String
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
            let rest = withoutCurrency(before), currency = before[rest.endIndex...]
            let isAmount = !currency.isEmpty || digits.contains(/[.,][0-9]/)
                || after.first.map { $0.isCurrencySymbol || "%‰°元".contains($0) } == true || Figure.isCurrency(after.prefix { $0.isLetter })
            let isTight = currency.last?.isCurrencySymbol == true && !currency.contains(where: isGap)
            return Found(currency: isTight ? String(currency) : "", digits: digits, key: key, range: match.range, isAmount: isAmount)
        }
    }

    /// Without the currency at its end: "- USD " and "- US$" as "- ".
    private static func withoutCurrency(_ before: Substring) -> Substring {
        var rest = before.trimmingSuffix(while: isGap)
        let end = rest.endIndex
        while let last = rest.last, last.isCurrencySymbol { rest = rest.dropLast() }
        let word = String(rest.reversed().prefix { $0.isASCII && $0.isLetter || $0 == "." }.reversed())
        // "GBP", or the "US" of "US$".
        let isRegion = rest.endIndex < end && (1...3).contains(word.count) && word.allSatisfy(\.isUppercase)
        if isRegion || Figure.isCurrency(word.replacing(".", with: "")) { rest = rest.dropLast(word.count) }
        return rest.endIndex == end ? before : rest
    }

    private static func isGap(_ character: Character) -> Bool { character.isWhitespace || character == "*" }
    private static func isDash(_ character: Character) -> Bool { Figure.dashes.contains(character) }

    /// Whether only a dash and a currency come before it on its line.
    private static func isFirst(_ figure: Found, in text: String) -> Bool {
        let line = withoutCurrency(text[..<figure.range.lowerBound]).reversed().prefix { !$0.isNewline }
        return line.contains(where: isDash) && line.allSatisfy { isGap($0) || isDash($0) }
    }

    // MARK: Signs

    /// Not "10–15", "2026-12-24", or a dash in a sentence.
    private static func sign(of figure: Found, in text: String) -> Sign {
        if figure.isAmount, endsInMinus(text[figure.range.upperBound...]) { return .minus }
        let upToCurrency = withoutCurrency(text[..<figure.range.lowerBound])
        let upToDash = upToCurrency.trimmingSuffix(while: isGap)
        // Said in words.
        if ["minus", "negative", "负", "負"].contains(where: { upToDash.lowercased().hasSuffix($0) }) { return .minus }
        guard let dash = upToDash.last, isDash(dash) else { return .none }
        let isTight = upToDash.endIndex == upToCurrency.endIndex, before = upToDash.dropLast()
        guard let last = before.last else { return isTight ? .minus : .unclear }
        if !isGap(last) {
            // "10-15", "COVID-19", "+/-5", but "利润-¥1,860", "Balance:-£385", "£-385" and "GBP-385".
            let isApart = !last.isLetter && !last.isNumber && !isDash(last) && !"%/._".contains(last)
            guard isApart || FileText.isIdeograph(last) || Figure.isCurrency(String(before.reversed().prefix { $0.isLetter }.reversed()))
            // "Savings-£385"
            else { return last.isLetter && upToCurrency.endIndex < figure.range.lowerBound ? .unclear : .none }
            return isTight ? .minus : .unclear
        }

        let line = String(before.reversed().prefix { !$0.isNewline }.reversed())
        guard let end = line.last(where: { !isGap($0) }) else { return isTight ? .minus : .unclear }
        // "£500 -£600" is odd for a range.
        if isTight { return figure.isAmount || !(end.isNumber || end == "%") ? .minus : .none }
        guard figure.isAmount, dash != "—" else { return .none }
        // "£500 - £600" and "5% - 10%", but not "Flat 12 - £600", "24/12/2026 - £600" or "VAT 20% - £600".
        if end.isNumber || end == "%", figures(in: line).last?.isAmount == true,
           (end == "%") == (text[figure.range.upperBound...].first == "%") { return .none }
        // "less – £35 a month": more likely a dash in a sentence than a minus.
        return dash == "–" && hasWords(after: figure, in: text) ? .none : .unclear
    }

    /// "385.00-" and "385 GBP-", as some banks write it, at the end of a line or a cell.
    private static func endsInMinus(_ after: Substring) -> Bool {
        var rest = after
        while let first = rest.first, first == "%" || first == "*" || first.isCurrencySymbol { rest = rest.dropFirst() }
        let word = rest.drop { $0 == " " }.prefix { $0.isLetter }
        if Figure.isCurrency(word) { rest = rest[word.endIndex...] }
        guard let dash = rest.first, isDash(dash), dash != "—" else { return false }
        rest = rest.dropFirst().drop { $0 == "*" }
        guard let next = rest.first else { return true }
        // Not "£385- rent", or "£385- £500".
        return next.isNewline || next == "\t" || rest.hasPrefix("  ")
    }
}

private extension Substring {
    func trimmingSuffix(while isIn: (Character) -> Bool) -> Substring {
        var text = self
        while let last = text.last, isIn(last) { text = text.dropLast() }
        return text
    }
}
