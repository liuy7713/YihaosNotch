import Foundation

/// Telling what belongs to a figure: its sign, its brackets, its currency or unit. "-", "£"
/// and "CR" say as much as the digits, so nothing that takes a text apart may part them.
/// When in doubt it says they belong together: too much shown does less harm than an
/// amount without its minus.
enum Figure {
    /// "CR" beside an amount says which way it goes, and "USD" what it's in.
    private static let suffixes: Set<String> = ["CR", "DR", "Cr", "Dr", "OD"]
    private static let words = Set(Locale.commonISOCurrencyCodes).union(suffixes)
        .union(["Rs", "RS", "RM", "RMB", "kr", "Kr", "zł", "Kč", "Ft", "TL"])
        .union(["minus", "Minus", "MINUS", "negative", "Negative", "负", "負", "マイナス"])

    /// Written with a full stop, which then doesn't end a sentence.
    private static let shortened: Set<String> = ["Rs", "RS", "Kr", "kr"]

    /// One of the words above, or two run together: "GBPCR".
    private static func isMoney(_ word: String) -> Bool {
        words.contains(word) || word.count == 5 && words.contains(String(word.prefix(3))) && suffixes.contains(String(word.suffix(2)))
    }

    /// The runs of letters in a text.
    private static func letters(in text: some StringProtocol) -> [String] {
        text.split { !$0.isLetter }.map { String($0) }
    }

    /// A currency or a unit, "kr" or "°C", or any other word that short.
    private static func isShort(_ word: String) -> Bool { word.count <= 3 || isMoney(word) }

    /// What a line is, beside others.
    enum Role {
        /// No letters or digits: "-", "£", ")".
        case mark
        /// A currency, or which way it goes: "USD", "CR", "US$", "- GBP".
        case code
        case figure
        case words
    }

    static func roles(of lines: [String]) -> [Role] {
        var roles = lines.map { line -> Role in
            if !line.contains(where: { $0.isLetter || $0.isNumber }) { return .mark }
            return isAll(of: line) ? .figure : isCode(line) ? .code : .words
        }
        // Between a sign and a figure, any word that short is a currency.
        for index in roles.indices.dropFirst().dropLast() where roles[index] == .words && roles[index - 1] == .mark {
            let letters = letters(in: lines[index])
            if roles[index + 1] == .figure, letters.count == 1, isShort(letters[0]) { roles[index] = .code }
        }
        return roles
    }

    /// Without the stars of bold or slanted text.
    static func plain(_ text: some StringProtocol) -> Substring {
        var plain = Substring(text)
        while let last = plain.last, "*_`".contains(last) { plain.removeLast() }
        while let first = plain.first, "*_`".contains(first) { plain.removeFirst() }
        return plain.isEmpty ? Substring(text) : plain
    }

    private static func isSign(_ character: Character) -> Bool {
        character.isCurrencySymbol || "-‐‑‒–—−+±~≈<>≤≥(（[/".contains(character)
    }

    /// Nothing but a figure and what belongs to it: "-£750", "750 GBP", "(US$750)", "5 °C".
    static func isAll(of line: some StringProtocol) -> Bool {
        guard line.contains(where: \.isNumber) else { return false }
        // One unit beside the currency: "2024 was dry" is a sentence. (In Chinese "人民币750元".)
        let units = letters(in: line).filter { !isMoney($0) }
        return units.allSatisfy(isShort) && (units.count <= 1 || units.count == 2 && units.allSatisfy { $0.allSatisfy(FileText.isIdeograph) })
    }

    /// Whether there's money, a share or a decimal in it: not a page number or a year.
    static func isAmount(in line: String) -> Bool {
        line.contains(where: \.isNumber)
            && (line.contains { $0.isCurrencySymbol || $0 == "%" } || line.contains(/[0-9][.,][0-9]/)
                || letters(in: line).contains(where: isMoney))
    }

    /// "-750", "(750)" or "750 -", but not a page number: "- 5 -".
    static func isSigned(_ line: some StringProtocol) -> Bool {
        let dashes = "-‐‑‒–—−"
        let line = plain(line.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let first = line.first, let last = line.last, line.contains(where: \.isNumber) else { return false }
        return dashes.contains(first) != dashes.contains(last) || "(（".contains(first) && ")）".contains(last)
    }

    static func isCode(_ line: some StringProtocol) -> Bool {
        let letters = letters(in: line)
        guard (1...2).contains(letters.count), !line.contains(where: \.isNumber), line.count <= 16 else { return false }
        return letters.allSatisfy(isMoney) || letters.count == 1 && letters[0].count <= 3 && line.contains(where: \.isCurrencySymbol)
    }

    static func isShortWord(_ text: some StringProtocol) -> Bool {
        let letters = letters(in: text)
        return letters.count == 1 && isShort(letters[0])
    }

    /// Only a figure, or a mark or currency that belongs to one.
    static func isPart(_ text: some StringProtocol) -> Bool {
        isAll(of: text) || isCode(text) || !text.contains { $0.isLetter || $0.isNumber }
    }

    /// Whether it begins with a figure, after any sign and currency.
    static func starts(_ text: some StringProtocol) -> Bool {
        let start = text.prefix(24)
        guard let digit = start.firstIndex(where: \.isNumber) else { return false }
        let letters = letters(in: start[..<digit])
        return letters.count <= 1 && letters.allSatisfy(isShort)
    }

    /// Whether it ends with a figure, before any sign, currency or unit.
    static func ends(_ text: some StringProtocol) -> Bool {
        if isAll(of: text) { return true }
        return text.split(whereSeparator: \.isWhitespace).last { $0.contains(where: \.isNumber) || !isPart($0) }?.contains(where: \.isNumber) == true
    }

    /// Whether a line ends in a sign or a currency, which the figure on the next completes.
    static func isAwaited(after line: some StringProtocol) -> Bool {
        guard let last = plain(line).last(where: { !$0.isWhitespace && $0 != "*" }) else { return false }
        if isSign(last) { return true }
        let word = line.split(whereSeparator: \.isWhitespace).last.map { letters(in: $0) } ?? []
        return (last.isLetter || last == "." && word.last.map(shortened.contains) == true) && word.count == 1 && isMoney(word[0]) && !suffixes.contains(word[0])
    }

    /// Whether a line goes on from a figure at the end of the one before: ") a month",
    /// "CR today". A dash only before a small letter, as most lists have a capital there.
    static func continues(_ line: some StringProtocol) -> Bool {
        let tokens = line.split(whereSeparator: \.isWhitespace)
        guard let first = tokens.first.map({ plain($0) }), !first.contains(where: \.isNumber), !starts(line) else { return false }
        if first.allSatisfy({ "-‐‑‒–—−".contains($0) }) { return tokens.dropFirst().first.flatMap { plain($0).first }?.isLowercase == true }
        return isCode(first) || !first.contains(where: \.isLetter) && first.contains { isSign($0) || ")）]%‰".contains($0) }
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
        guard let last = before.split(whereSeparator: \.isWhitespace).last.map({ plain($0) }),
              let next = after.split(whereSeparator: \.isWhitespace).first.map({ plain($0) }) else { return false }
        // "-" and "£750", "USD" and "750".
        if isAwaited(after: last), isSign(last.last!) || starts(after) { return true }
        // Written without spaces, a sentence of Chinese has only this between it and the next.
        if "。！？；".contains(last.last!) { return false }
        let lastWords = letters(in: last), nextWords = letters(in: next)
        let isMark = !next.contains { $0.isLetter || $0.isNumber }
        let nextHasFigure = next.contains(where: \.isNumber)
        func isUnit(_ word: String) -> Bool { isMoney(word) || care == .everything && isShort(word) }

        // "£750" and "-", ")" or "CR"; not a word when what's between them ends a sentence.
        let bare = last.last.map(".,;:!?".contains) == true ? last.dropLast() : last
        let endsSentence = bare.endIndex != last.endIndex
        if let end = bare.last, bare.contains(where: \.isNumber), !end.isLetter || isAll(of: String(bare)) {
            let mayBeNexts = isMark ? next.contains(where: isSign) : nextWords.first.map { !suffixes.contains($0) } == true && starts(after)
            if care != .whatsBefore || !mayBeNexts {
                if isMark || next.first.map(")）]%‰".contains) == true { return true }
                if nextWords.count == 1, !nextHasFigure, isMoney(nextWords[0]) || !endsSentence && isUnit(nextWords[0]) { return true }
            }
            // "1" and "450,00", or two halves of a figure where there's no space.
            let hasSpace = before.last?.isWhitespace == true || after.first?.isWhitespace == true
            if !hasSpace { return true }
            if !endsSentence, next.prefix(while: \.isNumber).count == 3, (1...3).contains(bare.reversed().prefix(while: \.isNumber).count) { return true }
        }
        // "Rs." and "500", "minus" and "£750", "US" and "$750".
        guard lastWords.count == 1, !last.contains(where: \.isNumber), !suffixes.contains(lastWords[0]) else { return false }
        return isUnit(lastWords[0]) && starts(after) || isMoney(lastWords[0]) && isMark && next.contains(where: isSign)
    }
}
