import Foundation
import NaturalLanguage

/// A file's words in short passages (a sentence, or a line that stands on its own), and
/// which of them are about a question. Works by matching words, on any Mac: it finds the
/// line an answer came from, and the parts of a long file worth reading for a question.
struct FileText: Sendable, Equatable {
    struct Passage: Sendable, Equatable {
        let text: String
        /// The page it's on, in a PDF of several.
        var page: Int?
        /// That page's words were read from its picture.
        var isFromScan = false
    }

    let passages: [Passage]
    /// The same, as the model reads them: see `Figure.onOneLine`.
    let forModel: [String]
    /// Some of it was read from the picture of a page, which isn't perfect.
    let isFromScan: Bool
    /// The words of each passage, in the form they're compared in.
    private let words: [[String]]
    /// How many passages each word is in.
    private let spread: [String: Int]
    private let averageLength: Double
    /// What it's written in, when that's clear.
    let language: NLLanguage?

    init(pages: [String], isFromScan: Bool = false) {
        self.init(pages: pages, scanned: isFromScan ? Set(pages.indices) : [])
    }

    /// `pages` are the pages of a PDF, or one text for anything else, and `scanned` which of
    /// them were read from a picture.
    init(pages: [String], scanned: Set<Int>) {
        isFromScan = !scanned.isEmpty
        let split = pages.enumerated().map { Self.split($1, isFromScan: scanned.contains($0)) }
        passages = split.enumerated().flatMap { index, page in
            page.map { Passage(text: $0, page: pages.count > 1 ? index + 1 : nil, isFromScan: scanned.contains(index)) }
        }
        forModel = split.enumerated().flatMap { Figure.onOneLine($1, isFromScan: scanned.contains($0)) }
        language = Self.language(of: passages.prefix(100).map(\.text).joined(separator: "\n"))
        words = Self.words(in: passages.map(\.text), language: language)
        spread = words.reduce(into: [:]) { counts, line in
            for word in Set(line) { counts[word, default: 0] += 1 }
        }
        averageLength = max(Double(words.reduce(0) { $0 + $1.count }) / Double(max(words.count, 1)), 1)
    }

    // MARK: Splitting

    /// Longer than this, a passage is cut: tables and lists without full stops.
    static let longest = 400

    /// What a list puts before its lines isn't part of them. (Not "●" and "○": in a form,
    /// those tell the choice that was made. The last two are Word's own.)
    private static let bullets = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "•◦▪‣\u{F0B7}\u{F0A7}"))

    /// Everything on a page is in a passage, in the order it's there, except for bullets
    /// and rules: a minus, a "£" or a tick on a line of its own can turn round what the
    /// line beside it says.
    static func split(_ page: String, isFromScan: Bool = false) -> [String] {
        // One for the whole page: making it takes far longer than using it on a line.
        let tokenizer = NLTokenizer(unit: .sentence)
        let pieces = withMarks(unwrapped(page).flatMap { sentences($0, by: tokenizer) }.flatMap(cut).filter { !isDecoration($0) })
        return isFromScan ? withAmounts(pieces) : pieces.map(\.text)
    }

    /// None once the task was stopped: a long file takes many seconds. (So does the rest of this.)
    private static func sentences(_ paragraph: String, by tokenizer: NLTokenizer) -> [String] {
        guard !Task.isCancelled else { return [] }
        tokenizer.string = paragraph
        var result: [Substring] = []
        for range in tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex) {
            // The bar at the end of a table's row.
            if isDecoration(String(paragraph[range])) { continue }
            // "Pets? ✗" is one thing said, and so is "- Rs. 500".
            if let last = result.last, !hasWords(last) || !hasWords(paragraph[range])
                || Figure.isParted(paragraph, at: range.lowerBound) {
                result[result.count - 1] = paragraph[last.startIndex..<range.upperBound]
            } else {
                result.append(paragraph[range])
            }
        }
        return result.map { $0.trimmingCharacters(in: bullets) }
    }

    private static func hasWords(_ text: some StringProtocol) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    /// A line that's only there for looks: a rule, a bar between columns, a bullet.
    private static func isDecoration(_ line: String) -> Bool {
        guard !hasWords(line) else { return false }
        let seen = line.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .spaceSeparator, .lineSeparator, .paragraphSeparator, .nonspacingMark: false
            // A picture's place in the text.
            default: $0 != "\u{FFFC}"
            }
        }
        // One or two dashes may be a minus, or say that there's nothing: also in bold.
        let dashes = seen.count { "-‐‑‒–—−".unicodeScalars.contains($0) }
        if (1...2).contains(dashes), seen.allSatisfy({ "-‐‑‒–—−*_".unicodeScalars.contains($0) }) { return false }
        return seen.allSatisfy { "|¦".unicodeScalars.contains($0) || bullets.contains($0) || (0x2500...0x257F).contains($0.value) }
            || seen.count > 2 && seen.allSatisfy { "|¦_-‐‑‒–—−=~.·•*#…".unicodeScalars.contains($0) }
    }

    /// One line, or some that can't be told apart.
    private struct Piece {
        var text: String
        var hasWords: Bool
        /// How many of its lines are only a figure.
        var numbers: Int
        /// "£24.00", "-150", "USD 24" or "4%", but not a page number.
        var isAmount: Bool

        init(_ line: String) {
            text = line
            let isFigure = Figure.isAll(of: line)
            hasWords = !isFigure && FileText.hasWords(line)
            numbers = isFigure ? 1 : 0
            isAmount = isFigure && (Figure.isAmount(in: line) || Figure.isSigned(line))
        }

        mutating func add(_ other: Piece) {
            text += "\n" + other.text
            hasWords = hasWords || other.hasWords
            numbers += other.numbers
            isAmount = isAmount || other.isAmount
        }

        /// A "£", "%", "CR" or minus of its own makes a number an amount.
        mutating func add(marks: [String], before: Bool) {
            let joined = marks.joined(separator: "\n")
            text = before ? joined + "\n" + text : text + "\n" + joined
            if numbers > 0, marks.contains(where: { $0.contains { $0.isLetter || $0.isCurrencySymbol || $0 == "%" } }) || Figure.isSigned(text) { isAmount = true }
        }
    }

    /// Longer than this, a line isn't a label or a choice in a form.
    private static let short = 60

    /// The lines with those that are only a mark put with the line they belong to, still on
    /// a line of their own. A mark beside a figure goes with it: a minus, a "£", a bracket.
    /// Where it could be either side's ("£750", "-", "£500"), all of it stays together, for
    /// whoever reads it to judge. So does a tick between two short lines, and a line that
    /// ends in a sign ("Balance -") with the figure on the next.
    private static func withMarks(_ lines: [String]) -> [Piece] {
        let roles = Figure.roles(of: lines), figures = roles.map { $0 == .figure }
        func isWord(_ index: Int) -> Bool { roles[index] == .figure || roles[index] == .words }
        func isMark(_ index: Int) -> Bool {
            if roles[index] == .mark { return true }
            guard roles[index] == .code else { return false }
            // Beside a figure, or with only a few marks in between.
            let before = lines[max(0, index - 5)..<index].indices.last(where: isWord)
            let after = lines[(index + 1)..<min(lines.count, index + 6)].indices.first(where: isWord)
            return before.map { figures[$0] } ?? false || after.map { figures[$0] || Figure.starts(lines[$0]) } ?? false
        }
        var result: [Piece] = []
        var index = 0
        while index < lines.count {
            guard isMark(index) else {
                if index > 0, let last = result.last,
                   Figure.isAwaited(after: lines[index - 1]) && Figure.starts(lines[index]) || Figure.ends(last.text) && Figure.continues(lines[index]),
                   last.text.count + lines[index].count < 2 * longest {
                    result[result.count - 1].add(Piece(lines[index]))
                } else {
                    result.append(Piece(lines[index]))
                }
                index += 1
                continue
            }
            let first = index
            while index < lines.count, isMark(index) { index += 1 }
            let marks = Array(lines[first..<index])
            let size = marks.reduce(0) { $0 + $1.count + 1 }
            guard size <= short, lines.count > marks.count else {
                // Whole columns of them say nothing about the line on either side.
                result += parts(marks, ofAtMost: longest).map(Piece.init)
                continue
            }
            let before = first > 0 ? first - 1 : nil, after = index < lines.count ? index : nil
            let isShort = (before.map { lines[$0].count <= short } ?? false, after.map { lines[$0].count <= short } ?? false)
            var goesBack = before.map { figures[$0] || Figure.isAmount(in: lines[$0]) || Figure.isAwaited(after: lines[$0]) } ?? false
            var goesOn = after.map { figures[$0] || Figure.isAmount(in: lines[$0]) } ?? false
            if marks.contains(where: isTick), isShort == (true, true) {
                (goesBack, goesOn) = (true, true)
            } else if let after, !goesOn, !goesBack, lines[after].contains(where: \.isNumber) {
                // "Deposit", "-", "3 months": nothing to pay, or a figure's sign?
                (goesBack, goesOn) = (isShort.0, true)
            } else if let after, goesOn, !figures[after] {
                // "Balance", "-", "about £750".
                goesBack = goesBack || isShort.0
            } else if !goesBack, !goesOn {
                (goesBack, goesOn) = (before != nil, before == nil)
            }
            // Not without end. A sign is mostly the next figure's.
            if goesBack, goesOn, let after, (result.last?.text.count ?? 0) + size + lines[after].count >= longest {
                goesBack = false
            }
            if goesBack { result[result.count - 1].add(marks: marks, before: false) }
            if goesOn, let after {
                var next = Piece(lines[after])
                if !goesBack {
                    next.add(marks: marks, before: true)
                    result.append(next)
                } else {
                    result[result.count - 1].add(next)
                }
                index += 1
            }
        }
        return result
    }

    /// "✓", "☒", "●": a symbol that isn't punctuation or part of a sum.
    private static func isTick(_ mark: String) -> Bool {
        mark.unicodeScalars.contains { $0.properties.generalCategory == .otherSymbol || $0 == "√" || $0 == "×" }
    }

    private static func parts(_ marks: [String], ofAtMost most: Int) -> [String] {
        marks.reduce(into: []) { parts, mark in
            if let last = parts.last, last.count + mark.count < most {
                parts[parts.count - 1] = last + "\n" + mark
            } else {
                parts.append(mark)
            }
        }
    }

    /// A scanned bill is read in pieces, "Full service" and then "£151.00", which say little
    /// apart. An amount goes with the short line before it, still on a line of its own. Not
    /// when another amount follows: those are a column, and belong to other lines.
    private static func withAmounts(_ pieces: [Piece]) -> [String] {
        var result: [String] = []
        for (index, piece) in pieces.enumerated() {
            if piece.isAmount, !piece.hasWords, piece.numbers == 1, index > 0, !pieces[index - 1].isAmount,
               index + 1 == pieces.count || !pieces[index + 1].isAmount,
               pieces[index - 1].text.count <= short, let last = pieces[index - 1].text.last, !".!?。！？".contains(last) {
                result[result.count - 1] += "\n" + piece.text
            } else {
                result.append(piece.text)
            }
        }
        return result
    }

    /// The paragraphs of a page. A PDF ends a line wherever the page did, so a line that
    /// clearly goes on (the next starts in lower case, or it's a full line of Chinese or
    /// Japanese) is joined to the next.
    private static func unwrapped(_ page: String) -> [String] {
        let lines = page.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let full = Double(lines.map(\.count).max() ?? 0) * 0.8
        var result: [String] = []
        var goesOn = false
        for line in lines {
            guard let first = line.first, let last = line.last else {
                goesOn = false
                continue
            }
            // A mark on a line of its own isn't part of a sentence.
            guard hasWords(line) else {
                result.append(line)
                goesOn = false
                continue
            }
            if goesOn, let before = result.last, let end = before.last {
                if isIdeograph(end), isIdeograph(first) {
                    result[result.count - 1] += line
                } else if first.isLowercase {
                    // A word broken over two lines is one word again.
                    let broken = end == "-" && before.dropLast().last?.isLowercase == true
                    result[result.count - 1] = (broken ? String(before.dropLast()) : before + " ") + line
                } else {
                    result.append(line)
                }
            } else {
                result.append(line)
            }
            goesOn = !".!?。！？:：;；".contains(last) && (!isIdeograph(last) || Double(line.count) >= full)
        }
        return result
    }

    private static func cut(_ text: String) -> [String] {
        var rest = Substring(text)
        var result: [String] = []
        // Not by its `count`: that goes through all that's left each time, for minutes in a file
        // that's one long line.
        while !Task.isCancelled, let limit = rest.index(rest.startIndex, offsetBy: longest, limitedBy: rest.endIndex),
              limit < rest.endIndex {
            let end = place(toCut: rest, before: limit)
            result.append(rest[..<end].trimmingCharacters(in: .whitespaces))
            rest = rest[end...].drop(while: \.isWhitespace)
        }
        if !rest.isEmpty { result.append(String(rest)) }
        return result
    }

    /// At a space if there's one near the end of it: best between two words, and otherwise
    /// further back rather than between a figure and its sign or currency.
    private static func place(toCut text: Substring, before limit: String.Index) -> String.Index {
        let near = text.index(limit, offsetBy: -80)
        let places = Array(text[text.index(after: text.startIndex)..<limit].indices.reversed())
        func isBetweenWords(_ index: String.Index) -> Bool {
            guard let last = text[..<index].last(where: { !$0.isWhitespace }),
                  let next = text[index...].first(where: { !$0.isWhitespace }) else { return false }
            return next.isLetter && (last.isLetter || ".,;:!?。，；：！？、".contains(last)) && !Figure.isParted(text, at: index)
        }
        let spaces = places.filter { text[$0].isWhitespace }
        return spaces.first { $0 >= near && isBetweenWords($0) }
            ?? spaces.first { !Figure.isParted(text, at: $0) }
            ?? spaces.first { !Figure.isParted(text, at: $0, care: .signAndCurrency) }
            // Signs and figures all the way: a sign is mostly the next figure's.
            ?? spaces.first { !Figure.isParted(text, at: $0, care: .whatsBefore) }
            ?? places.first(where: isBetweenWords) ?? spaces.first ?? limit
    }

    // MARK: Matching

    /// The words of each text: "keeps" and "kept" are both "keep"; Chinese and Japanese,
    /// written without spaces, go by pairs of characters.
    /// Of a question, only the words that say what it's about: not "what", "is" or "the".
    static func words(in texts: [String], language: NLLanguage?, question: Bool = false) -> [[String]] {
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        return texts.map { text in
            guard !Task.isCancelled else { return [] }
            tagger.string = text
            // A few words aren't enough for the tagger to tell by itself.
            if let language { tagger.setLanguage(language, range: text.startIndex..<text.endIndex) }
            var found: [String] = []
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lemma,
                                 options: [.omitPunctuation, .omitWhitespace]) { tag, range in
                if !text[range].contains(where: isIdeograph) {
                    let base = tag.map(\.rawValue).flatMap { $0.isEmpty ? nil : $0 } ?? String(text[range])
                    let kind = question ? tagger.tag(at: range.lowerBound, unit: .word, scheme: .lexicalClass).0 : nil
                    if !fillers.contains(base.lowercased()), kind.map(fillerKinds.contains) != true {
                        found.append(base.lowercased())
                    }
                }
                return true
            }
            for run in text.split(whereSeparator: { !isIdeograph($0) }) {
                let characters = Array(run)
                if characters.count == 1 { found.append(String(characters)) }
                for pair in zip(characters, characters.dropFirst()) { found.append(String([pair.0, pair.1])) }
            }
            return found
        }
    }

    private static let fillers: Set<String> = ["be", "do", "have", "how", "what", "when", "where", "who", "why", "which"]
    private static let fillerKinds: Set<NLTag> = [.determiner, .pronoun, .preposition, .conjunction, .particle]

    /// "zh" for both kinds of Chinese: a question in one is fine for a file in the other.
    static func language(of text: String) -> NLLanguage? {
        // A word or two could be anything ("MIT" is German for "with").
        guard !text.utf8.allSatisfy({ $0 < 128 }) || text.split(whereSeparator: \.isWhitespace).count > 2 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        var likely: [Substring: Double] = [:]
        for (language, chance) in recognizer.languageHypotheses(withMaximum: 5) {
            likely[language.rawValue.prefix { $0 != "-" }, default: 0] += chance
        }
        guard let best = likely.max(by: { $0.value < $1.value }), best.value > 0.7 else { return nil }
        return NLLanguage(String(best.key))
    }

    static func isIdeograph(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return switch value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: true
        default: false
        }
    }

    /// The words that say what a query is about. It may be a question and its translation,
    /// a line each, in its own language.
    private func telling(in query: String) -> Set<String> {
        Set(query.components(separatedBy: "\n").flatMap {
            Self.words(in: [$0], language: Self.language(of: $0) ?? language, question: true)[0]
        })
    }

    /// How well each passage matches (BM25: a rare word counts for more than a common
    /// one). Zero for all of them when no telling word matches.
    private func scores(for asked: Set<String>) -> [Double] {
        let count = Double(passages.count)
        // A word in very many passages ("is", "the") says nothing about where the answer is.
        let common = max(count * 0.25, 3)
        let telling = asked.filter { word in spread[word].map { Double($0) <= common } ?? false }
        guard !telling.isEmpty else { return Array(repeating: 0, count: passages.count) }
        return words.map { line in
            telling.reduce(0) { sum, word in
                let times = Double(line.count { $0 == word })
                guard times > 0 else { return sum }
                let spread = Double(spread[word] ?? 0)
                let rarity = log(1 + (count - spread + 0.5) / (spread + 0.5))
                return sum + rarity * times * 2.2 / (times + 1.2 * (0.25 + 0.75 * Double(line.count) / averageLength))
            }
        }
    }

    private static func best(_ scores: [Double]) -> [Int] {
        scores.indices.filter { scores[$0] > 0 }.sorted { (scores[$0], $1) > (scores[$1], $0) }
    }

    /// The passages that match, best first.
    func matches(for query: String) -> [Int] { Self.best(scores(for: telling(in: query))) }

    /// The passage closest to a question.
    func closest(to query: String) -> Passage? { matches(for: query).first.map { passages[$0] } }

    /// The passage of `read` closest to a question and its answer, if it has something to do
    /// with them: a word in common can be a coincidence. Comparing words can't tell whether
    /// it bears the answer out (it may say the opposite, or another amount), so it's only
    /// ever shown as the closest line, for the user to judge.
    func closest(to query: String, answer: String?, among read: [Int]) -> Passage? {
        let asked = telling(in: query)
        let said = telling(in: answer ?? "").subtracting(["yes", "no", "not"])
        let figures = Self.figures(in: answer ?? "")
        // The answer's words count for more: the question's are also in the heading above.
        let scores = zip(scores(for: asked), self.scores(for: said.subtracting(asked))).map { $0 + 2 * $1 }
        let among = Set(read)
        let candidates = Self.best(scores).filter(among.contains).prefix(8)
        func hasFigures(_ index: Int) -> Bool { figures.isSubset(of: Self.figures(in: passages[index].text)) }
        guard let best = candidates.first(where: hasFigures) ?? candidates.first else { return nil }

        let line = Set(words[best])
        func share(_ words: Set<String>) -> Double {
            words.isEmpty ? 0 : Double(words.intersection(line).count) / Double(words.count)
        }
        // Of the question or of its translation, whichever has more.
        let question = query.components(separatedBy: "\n").map { share(telling(in: $0)) }.max() ?? 0
        guard question >= 1.0 / 3 || share(said) >= 0.5 || (!figures.isEmpty && hasFigures(best)) else { return nil }
        return passages[best]
    }

    /// The numbers in a text: "1,325" is "1325", and "9:30" stays whole.
    static func figures(in text: String) -> Set<String> {
        Set(text.matches(of: /[0-9]+(?:[.,:][0-9]+)*/).map { String($0.output).replacingOccurrences(of: ",", with: "") })
    }

    // MARK: Reading in parts

    /// Roughly how much of the model's limit a text takes, on the high side. Measured with
    /// Apple's model: 3.5 to 3.9 characters of English a token, and 1.2 of Chinese.
    static func weight(of text: some StringProtocol) -> Int {
        let ideographs = text.count(where: isIdeograph)
        return Int((Double(ideographs) * 0.9 + Double(text.count - ideographs) / 3.2).rounded(.up)) + 1
    }

    var weight: Int { passages.reduce(0) { $0 + Self.weight(of: $1.text) } }

    var whole: String { Self.joined(passages.map(\.text)) }

    /// Some passages for the model, by their places in `passages`. It shows where some were
    /// left out: a label isn't followed by another one's amount.
    func text(of indices: [Int]) -> String {
        Self.joined(zip(indices, [nil] + indices).map { index, last in
            (last.map { index != $0 + 1 } == true ? "…\n" : "") + forModel[index]
        })
    }

    private static func joined(_ texts: [String]) -> String { texts.joined(separator: "\n") }

    /// The first passages, up to `budget`.
    func opening(budget: Int) -> String { parts(budget: budget).first ?? "" }

    /// The whole text in parts of at most `budget`.
    func parts(budget: Int) -> [String] { Self.parts(of: forModel, budget: budget) }

    static func parts(of texts: [String], budget: Int) -> [String] {
        var parts: [[String]] = []
        var room = 0
        for text in texts {
            let weight = weight(of: text)
            if weight > room || parts.isEmpty {
                parts.append([])
                room = budget
            }
            parts[parts.count - 1].append(text)
            room -= weight
        }
        return parts.map(joined)
    }

    /// The passages worth reading for a question, in the order they're in the file, each
    /// with the ones either side. The beginning, when nothing matches.
    func excerpt(for query: String, budget: Int, most: Int = .max) -> [Int] {
        var room = budget
        var chosen: Set<Int> = []
        func take(_ index: Int) {
            guard passages.indices.contains(index), !chosen.contains(index) else { return }
            let weight = Self.weight(of: passages[index].text)
            guard weight <= room else { return }
            room -= weight
            chosen.insert(index)
        }
        let matches = matches(for: query).prefix(most)
        for match in matches { for index in [match, match - 1, match + 1] { take(index) } }
        if matches.isEmpty { for index in passages.indices { take(index) } }
        return chosen.sorted()
    }
}
