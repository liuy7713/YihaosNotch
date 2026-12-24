import Foundation

/// Telling what belongs to a figure: its sign, its brackets, its currency or unit. "-", "£"
/// and "CR" say as much as the digits, so nothing that takes a text apart may part them.
/// When in doubt it says they belong together: too much shown does less harm than an
/// amount without its minus.
enum Figure {
    /// "CR" beside an amount says which way it goes, and "USD" what it's in.
    private static let suffixes: Set<String> = ["CR", "DR", "Cr", "Dr", "OD"]
    private static let words = Set(Locale.commonISOCurrencyCodes).union(suffixes)
        .union(["minus", "Minus", "MINUS", "negative", "Negative", "负", "負", "マイナス"])

    /// The runs of letters in a text.
    private static func letters(in text: some StringProtocol) -> [String] {
        text.split { !$0.isLetter }.map { String($0) }
    }

    /// A currency or a unit, "kr" or "°C", or any other word that short.
    private static func isShort(_ word: String) -> Bool { word.count <= 3 || words.contains(word) }

    private static func isSign(_ character: Character) -> Bool {
        character.isCurrencySymbol || "-‐‑‒–—−+±~≈<>≤≥(（[/".contains(character)
    }

    /// Nothing but a figure and what belongs to it: "-£750", "750 GBP", "(US$750)", "5 °C".
    static func isAll(of line: String) -> Bool {
        guard line.contains(where: \.isNumber) else { return false }
        // One unit beside the currency: "2024 was dry" is a sentence. (In Chinese "人民币750元".)
        let units = letters(in: line).filter { !words.contains($0) }
        return units.allSatisfy(isShort) && (units.count <= 1 || units.count == 2 && units.allSatisfy { $0.allSatisfy(FileText.isIdeograph) })
    }

    /// Whether there's money, a share or a decimal in it: not a page number or a year.
    static func isAmount(in line: String) -> Bool {
        line.contains(where: \.isNumber)
            && (line.contains { $0.isCurrencySymbol || $0 == "%" } || line.contains(/[0-9][.,][0-9]/)
                || letters(in: line).contains(where: words.contains))
    }

    /// A line that only says what a figure beside it is in, or which way it goes: "USD",
    /// "CR", "US$", "- GBP".
    static func isCode(_ line: String) -> Bool {
        let letters = letters(in: line)
        guard letters.count == 1, !line.contains(where: \.isNumber), line.count <= 12 else { return false }
        return words.contains(letters[0]) || letters[0].count <= 3 && line.contains(where: \.isCurrencySymbol)
    }

    /// Whether it begins with a figure, after any sign and currency.
    static func starts(_ text: some StringProtocol) -> Bool {
        let start = text.prefix(24)
        guard let digit = start.firstIndex(where: \.isNumber) else { return false }
        let letters = letters(in: start[..<digit])
        return letters.count <= 1 && letters.allSatisfy(isShort)
    }

    /// Whether a line ends in a sign or a currency, which the figure on the next completes.
    static func isAwaited(after line: some StringProtocol) -> Bool {
        guard let last = line.last(where: { !$0.isWhitespace }) else { return false }
        if isSign(last) { return true }
        let word = line.split(whereSeparator: \.isWhitespace).last.map { letters(in: $0) } ?? []
        return last.isLetter && word.count == 1 && words.contains(word[0]) && !suffixes.contains(word[0])
    }

    /// How much to keep with a figure where a text is cut.
    enum Care {
        /// Its sign, brackets and currency, and any short word, which may be a unit.
        case everything
        case signAndCurrency
        /// What's before it: a sign or currency after it may be the next one's.
        case whatsBefore
    }

    /// Whether ending a passage at `index` would part a figure from what belongs to it.
    static func isParted(_ text: some StringProtocol, at index: String.Index, care: Care = .everything) -> Bool {
        let before = text[..<index].suffix(40), after = text[index...].prefix(40)
        guard let last = before.split(whereSeparator: \.isWhitespace).last,
              let next = after.split(whereSeparator: \.isWhitespace).first else { return false }
        // "-" and "£750", "USD" and "750".
        if isAwaited(after: last), isSign(last.last!) || starts(after) { return true }
        // Written without spaces, a sentence of Chinese has only this between it and the next.
        if "。！？；".contains(last.last!) { return false }
        let lastWords = letters(in: last), nextWords = letters(in: next)
        let isMark = !next.contains { $0.isLetter || $0.isNumber }
        let nextHasFigure = next.contains(where: \.isNumber)
        func isUnit(_ word: String) -> Bool { words.contains(word) || care == .everything && isShort(word) }

        // "£750" and "-", ")" or "CR"; not a word when what's between them ends a sentence.
        let bare = last.last.map(".,;:!?".contains) == true ? last.dropLast() : last
        let endsSentence = bare.endIndex != last.endIndex
        if let end = bare.last, bare.contains(where: \.isNumber), !end.isLetter || isAll(of: String(bare)) {
            let mayBeNexts = isMark ? next.contains(where: isSign) : nextWords.first.map { !suffixes.contains($0) } == true && starts(after)
            if care != .whatsBefore || !mayBeNexts {
                if isMark || next.first.map(")）]%‰".contains) == true { return true }
                if nextWords.count == 1, !nextHasFigure, words.contains(nextWords[0]) || !endsSentence && isUnit(nextWords[0]) { return true }
            }
            // "1" and "450,00", or two halves of a figure where there's no space.
            let hasSpace = before.last?.isWhitespace == true || after.first?.isWhitespace == true
            if !hasSpace { return true }
            if !endsSentence, next.prefix(while: \.isNumber).count == 3, (1...3).contains(bare.reversed().prefix(while: \.isNumber).count) { return true }
        }
        // "Rs." and "500", "minus" and "£750", "US" and "$750".
        guard lastWords.count == 1, !last.contains(where: \.isNumber), !suffixes.contains(lastWords[0]) else { return false }
        return isUnit(lastWords[0]) && starts(after) || words.contains(lastWords[0]) && isMark && next.contains(where: isSign)
    }
}
