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
    }

    let passages: [Passage]
    /// Some of it was read from the picture of a page, which isn't perfect.
    let isFromScan: Bool
    /// The words of each passage, in the form they're compared in.
    private let words: [[String]]
    /// How many passages each word is in.
    private let spread: [String: Int]
    private let averageLength: Double
    /// What it's written in, when that's clear.
    let language: NLLanguage?

    /// `pages` are the pages of a PDF, or one text for anything else.
    init(pages: [String], isFromScan: Bool = false) {
        self.isFromScan = isFromScan
        passages = pages.enumerated().flatMap { index, page in
            Self.split(page).map { Passage(text: $0, page: pages.count > 1 ? index + 1 : nil) }
        }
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

    /// What a list puts before its lines isn't part of them.
    private static let bullets = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "•◦▪‣●○"))

    static func split(_ page: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        return unwrapped(page).flatMap { paragraph in
            tokenizer.string = paragraph
            return tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex)
                .map { paragraph[$0].trimmingCharacters(in: bullets) }
        }
        .flatMap(cut)
        .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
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
        while rest.count > longest {
            let limit = rest.index(rest.startIndex, offsetBy: longest)
            // At a space if there's one near the end of it.
            let near = rest.index(limit, offsetBy: -80)
            let end = rest[near..<limit].lastIndex(where: \.isWhitespace) ?? limit
            result.append(rest[..<end].trimmingCharacters(in: .whitespaces))
            rest = rest[end...].drop(while: \.isWhitespace)
        }
        if !rest.isEmpty { result.append(String(rest)) }
        return result
    }

    // MARK: Matching

    /// The words of each text: "keeps" and "kept" are both "keep"; Chinese and Japanese,
    /// written without spaces, go by pairs of characters.
    /// Of a question, only the words that say what it's about: not "what", "is" or "the".
    static func words(in texts: [String], language: NLLanguage?, question: Bool = false) -> [[String]] {
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        return texts.map { text in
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

    /// The passage closest to a question. With `sharing`, only one that has at least that
    /// share of its telling words: one word in common can be a coincidence.
    func closest(to query: String, sharing share: Double = 0, among read: [Int]? = nil) -> Passage? {
        let read = read.map(Set.init)
        guard let best = matches(for: query).first(where: { read?.contains($0) ?? true }) else { return nil }
        if share > 0 {
            let line = Set(words[best])
            // Of the question or of its translation, whichever has more.
            let most = query.components(separatedBy: "\n").map { part in
                let asked = telling(in: part)
                return Double(asked.intersection(line).count) / Double(max(asked.count, 1))
            }.max() ?? 0
            guard most >= share else { return nil }
        }
        return passages[best]
    }

    /// The passages of `read` closest to an answer, best first. The answer's words count for
    /// more than the question's: those are also in the heading above it.
    private func matches(for query: String, answer: String, among read: [Int]) -> [Int] {
        let asked = telling(in: query)
        let scores = zip(scores(for: asked), self.scores(for: telling(in: answer).subtracting(asked))).map { $0 + 2 * $1 }
        let read = Set(read)
        return Self.best(scores).filter(read.contains)
    }

    /// The passage that bears out an answer, of the ones that were read to give it: it has
    /// the answer's figures and most of its words. nil when none clearly does.
    func source(of answer: String, to query: String, among read: [Int]) -> Passage? {
        // The question's own figures ("Can I claim 3500?") needn't be there.
        let figures = Self.figures(in: answer).subtracting(Self.figures(in: query))
        let said = telling(in: answer).filter { word in !word.contains(where: \.isNumber) && !Self.verdicts.contains(word) }
        let new = said.subtracting(telling(in: query))
        // In another language than the file's, only figures can be compared.
        let comparable = (Self.language(of: answer) ?? language) == language
        guard comparable ? !(said.isEmpty && figures.isEmpty) : !figures.isEmpty else { return nil }
        return matches(for: query, answer: answer, among: read).prefix(8).first { index in
            guard figures.isSubset(of: Self.figures(in: passages[index].text)) else { return false }
            guard comparable, !said.isEmpty else { return true }
            let line = Set(words[index])
            return Double(said.intersection(line).count) >= Double(said.count) / 2
                && (new.isEmpty || !figures.isEmpty || !new.isDisjoint(with: line))
        }
        .map { passages[$0] }
    }

    private static let verdicts: Set<String> = ["yes", "no", "not"]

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

    /// The text of some passages, by their places in `passages`.
    func text(of indices: [Int]) -> String { Self.joined(indices.map { passages[$0].text }) }

    private static func joined(_ texts: [String]) -> String { texts.joined(separator: "\n") }

    /// The first passages, up to `budget`.
    func opening(budget: Int) -> String { parts(budget: budget).first ?? "" }

    /// The whole text in parts of at most `budget`.
    func parts(budget: Int) -> [String] { Self.parts(of: passages.map(\.text), budget: budget) }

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
