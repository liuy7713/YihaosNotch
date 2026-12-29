import Foundation
import NaturalLanguage

/// The text of a file, whatever it was saved as: today that's nearly always UTF-8, but older
/// web pages and Windows text files are often GBK, Big5, Shift-JIS or Windows-1252, which
/// read as UTF-8 give gibberish. When it can't be told for sure, there's no text rather
/// than the wrong one.
enum TextDecoding {
    /// `saved` is what the app that saved the file noted down, if it did.
    static func text(from data: Data, named name: String, isHTML: Bool = false, saved: String.Encoding? = nil) throws -> String {
        guard let text = marked(data) ?? unmarkedUTF16(data) ?? utf8(data)
            ?? declared(data, isHTML: isHTML, saved: saved) ?? recognized(data, isHTML: isHTML)
        else { throw ConvertError.unclearText(name) }
        return text
    }

    /// A text file's or a web page's text.
    static func text(of file: URL, isHTML: Bool = false) throws -> String {
        guard let data = try? Data(contentsOf: file) else { throw ConvertError.unreadable(file.lastPathComponent) }
        return try text(from: data, named: file.lastPathComponent, isHTML: isHTML, saved: savedEncoding(of: file))
    }

    /// Whether `text`, read from `file`, is plain UTF-8 there too.
    static func isUTF8(_ text: String, asIn file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file) else { return false }
        return data.count == text.utf8.count && data.elementsEqual(text.utf8)
    }

    /// What TextEdit and others note beside a file: "GB18030;1586".
    static func savedEncoding(of file: URL) -> String.Encoding? {
        var bytes = [UInt8](repeating: 0, count: 128)
        let count = getxattr(file.path, "com.apple.TextEncoding", &bytes, bytes.count, 0, 0)
        guard count > 0, let number = String(decoding: bytes.prefix(count), as: UTF8.self).split(separator: ";").last
            .flatMap({ CFStringEncoding($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { return nil }
        return encoding(number)
    }

    /// A web page that's about to be saved as UTF-8, saying so instead of what it said before.
    static func declaringUTF8(_ html: String) -> String {
        var html = html
        for old in [#"<meta\b[^>]*\bcharset\s*=[^>]*>"#, #"<\?xml\b[^>]*>\s*"#] {
            html = html.replacingOccurrences(of: old, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let place = [#"<head\b[^>]*>"#, #"<html\b[^>]*>"#, #"<!doctype\b[^>]*>"#].lazy
            .compactMap { html.range(of: $0, options: [.regularExpression, .caseInsensitive])?.upperBound }.first
        html.insert(contentsOf: #"<meta charset="utf-8">"#, at: place ?? html.startIndex)
        return html
    }

    // MARK: Files that say what they are

    private static func marked(_ data: Data) -> String? {
        // The longer marks first: one begins like another.
        for (mark, encoding) in [([0xFF, 0xFE, 0, 0], .utf32), ([0, 0, 0xFE, 0xFF], .utf32), ([0xEF, 0xBB, 0xBF], .utf8),
                                 ([0xFF, 0xFE], .utf16), ([0xFE, 0xFF], .utf16)] as [([UInt8], String.Encoding)] where data.starts(with: mark) {
            // Half a character at the end would be dropped without a word.
            guard encoding != .utf16 || data.count.isMultiple(of: 2) else { continue }
            // macOS 15 leaves UTF-8's mark in the text, where it's an invisible first character.
            let marked = encoding == .utf8 ? data.dropFirst(mark.count) : data
            if let text = String(data: marked, encoding: encoding) { return text }
        }
        return nil
    }

    private static func utf8(_ data: Data) -> String? {
        // A few words with such characters among them are more likely UTF-16 that couldn't be told.
        guard data.count >= 256 || !data.contains(where: isControl) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// UTF-16 without a mark. Much of it is valid UTF-8 too, with a zero or another character
    /// that text doesn't have in every other place, so this comes before that.
    private static func unmarkedUTF16(_ data: Data) -> String? {
        let start = data.prefix(1 << 16), odd = start.count { isControl($0) }
        guard odd > 0, data.count.isMultiple(of: 2), odd * 4 > start.count || String(data: data, encoding: .utf8) == nil else { return nil }
        // Which byte comes first shows in the spaces and line breaks. Without any, only
        // English is sure: a zero can also be the second half of a Chinese character.
        var spaces = (little: 0, big: 0), letters = (little: 0, big: 0)
        for index in stride(from: start.startIndex, to: start.endIndex - 1, by: 2) {
            let (first, second) = (start[index], start[index + 1])
            if second == 0 { if first <= 0x20 { spaces.little += 1 } else if first < 0x80 { letters.little += 1 } }
            if first == 0 { if second <= 0x20 { spaces.big += 1 } else if second < 0x80 { letters.big += 1 } }
        }
        let isLittle = spaces.little != spaces.big ? spaces.little > spaces.big : letters.little > letters.big
        guard spaces.little != spaces.big || max(letters.little, letters.big) * 4 > start.count,
              let text = String(data: data, encoding: isLittle ? .utf16LittleEndian : .utf16BigEndian),
              !text.utf8.contains(where: isControl) else { return nil }
        return text
    }

    private static func isControl(_ byte: UInt8) -> Bool { byte < 0x20 && !(0x09...0x0D).contains(byte) && byte != 0x1B }

    private static func declared(_ data: Data, isHTML: Bool, saved: String.Encoding?) -> String? {
        if let saved, let text = String(data: data, encoding: saved) { return text }
        guard isHTML else { return nil }
        let start = String(decoding: data.prefix(2048).map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self)
        guard let name = start.firstMatch(of: /<(?:meta\b[^>]*\bcharset|\?xml\b[^>]*\bencoding)\s*=\s*["']?\s*([A-Za-z0-9_:.\-]+)/.ignoresCase())?.output.1
        else { return nil }
        let known = CFStringConvertIANACharSetNameToEncoding(String(name) as CFString)
        guard known != kCFStringEncodingInvalidId else { return nil }
        let candidate = Candidate.all.first { $0.declared.contains(known) }
        let encoding = candidate?.encoding ?? encoding(known)
        // Almost anything can be read as Windows-1252, so a page only saying it is that has
        // to look like it too.
        if let candidate, candidate.leads.isEmpty, !candidate.isPlausible(sample(of: data, isHTML: true).data) { return nil }
        return String(data: data, encoding: encoding)
    }

    private static func encoding(_ number: CFStringEncoding) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(number))
    }

    // MARK: Files that don't

    /// Enough to tell by: its lines that aren't plain English letters.
    private static let sampleSize = 1 << 14
    /// With this many characters that aren't ASCII, macOS is hardly ever wrong.
    private static let isLong = 24

    private static func recognized(_ data: Data, isHTML: Bool) -> String? {
        guard !data.contains(0) else { return nil }
        // With a "�" for each byte that has gone wrong, as a browser shows it.
        if isDamagedUTF8(data) { return String(decoding: data, as: UTF8.self) }
        let (sample, isCut) = sample(of: data, isHTML: isHTML)
        // A character may have been cut in two.
        for less in 0...(isCut ? 3 : 0) {
            if let encoding = recognize(sample.dropLast(less)) { return String(data: data, encoding: encoding) }
        }
        return nil
    }

    /// What macOS takes it for, checked against every other way to read it: there has to be
    /// only one that gives everyday characters in a language written that way.
    private static func recognize(_ sample: Data) -> String.Encoding? {
        let readings = Candidate.all.compactMap { candidate in candidate.reading(of: sample).map { (candidate.encoding, $0) } }
        guard let first = readings.first else { return nil }
        let guesses = [detected(sample, among: Candidate.all.map(\.encoding)), detected(sample, among: nil)]
        if readings.allSatisfy({ $0.1 == first.1 }) { return guesses.contains(first.1) ? first.0 : nil }
        guard let guess = guesses[0], guess == guesses[1], guess.unicodeScalars.count(where: { !$0.isASCII }) >= isLong else { return nil }
        return readings.first { $0.1 == guess }?.0
    }

    private static func detected(_ sample: Data, among encodings: [String.Encoding]?) -> String? {
        var options: [StringEncodingDetectionOptionsKey: Any] = [.allowLossyKey: false]
        if let encodings {
            options[.suggestedEncodingsKey] = encodings.map(\.rawValue)
            options[.useOnlySuggestedEncodingsKey] = true
        }
        var text: NSString?
        return NSString.stringEncoding(for: sample, encodingOptions: options, convertedString: &text, usedLossyConversion: nil) == 0
            ? nil : text as String?
    }

    /// UTF-8 with a few bytes gone wrong. Any other way to read it would spoil all of it.
    private static func isDamagedUTF8(_ data: Data) -> Bool {
        var whole = 0, stray = 0
        var bytes = data.prefix(1 << 16)[...]
        while let first = bytes.popFirst() {
            guard first >= 0x80 else { continue }
            let length = switch first { case 0xC2...0xDF: 1; case 0xE0...0xEF: 2; case 0xF0...0xF4: 3; default: 0 }
            if length > 0, bytes.prefix(length).count == length, bytes.prefix(length).allSatisfy({ 0x80...0xBF ~= $0 }) {
                whole += 1
                bytes = bytes.dropFirst(length)
            } else {
                stray += 1
            }
        }
        return whole > 2 * stray
    }

    /// The lines with anything but ASCII in them, without a web page's tags, and whether the
    /// last was cut. None of these bytes is ever a part of a longer character.
    private static func sample(of data: Data, isHTML: Bool) -> (data: Data, isCut: Bool) {
        var sample = Data()
        for line in data.split(whereSeparator: { $0 == 0x0A || $0 == 0x0D || isHTML && $0 == 0x3C }) {
            let text = isHTML ? line.firstIndex(of: 0x3E).map { line[($0 + 1)...] } ?? line : line
            guard text.contains(where: { $0 >= 0x80 }) else { continue }
            let room = sampleSize - sample.count
            sample.append(text.prefix(room))
            if text.count >= room { return (sample, true) }
            sample.append(0x0A)
        }
        return (sample, false)
    }

    /// A way of writing text before UTF-8, and how to know its text from another's.
    private struct Candidate {
        var encoding: String.Encoding
        var languages: Set<NLLanguage>
        /// The first bytes of its everyday characters, when they take two.
        var leads: [ClosedRange<UInt8>] = []
        /// Names a page may give it: also those of older, smaller versions of it.
        var declared: [CFStringEncoding] = []

        private static func number(_ encoding: CFStringEncodings) -> CFStringEncoding { CFStringEncoding(encoding.rawValue) }

        static let all: [Candidate] = [
            Candidate(encoding: TextDecoding.encoding(number(.GB_18030_2000)), languages: [.simplifiedChinese, .traditionalChinese],
                      leads: [0xA1...0xA3, 0xB0...0xD7],
                      declared: [number(.GB_2312_80), number(.EUC_CN), number(.GBK_95), number(.dosChineseSimplif), number(.GB_18030_2000)]),
            Candidate(encoding: TextDecoding.encoding(number(.dosChineseTrad)), languages: [.simplifiedChinese, .traditionalChinese],
                      leads: [0xA1...0xC6], declared: [number(.big5), number(.dosChineseTrad)]),
            Candidate(encoding: TextDecoding.encoding(number(.dosJapanese)), languages: [.japanese, .simplifiedChinese, .traditionalChinese],
                      leads: [0x81...0x83, 0x88...0x97], declared: [number(.shiftJIS), number(.dosJapanese)]),
            Candidate(encoding: .japaneseEUC, languages: [.japanese, .simplifiedChinese, .traditionalChinese],
                      leads: [0xA1...0xA5, 0xB0...0xCF], declared: [number(.EUC_JP)]),
            Candidate(encoding: TextDecoding.encoding(number(.dosKorean)), languages: [.korean], leads: [0xA1...0xA3, 0xB0...0xC8],
                      declared: [number(.EUC_KR), number(.KSC_5601_87), number(.dosKorean)]),
            Candidate(encoding: .windowsCP1252,
                      languages: [.english, .french, .german, .spanish, .portuguese, .italian, .dutch, .swedish, .danish, .norwegian,
                                  .finnish, .icelandic, .catalan],
                      declared: [CFStringBuiltInEncodings.windowsLatin1.rawValue, CFStringBuiltInEncodings.isoLatin1.rawValue,
                                 CFStringBuiltInEncodings.ASCII.rawValue]),
            Candidate(encoding: .windowsCP1250, languages: [.polish, .czech, .slovak, .hungarian, .romanian, .croatian],
                      declared: [number(.windowsLatin2)]),
            Candidate(encoding: .windowsCP1251, languages: [.russian, .ukrainian, .bulgarian, .kazakh], declared: [number(.windowsCyrillic)]),
            Candidate(encoding: .windowsCP1253, languages: [.greek], declared: [number(.windowsGreek)]),
            Candidate(encoding: .windowsCP1254, languages: [.turkish], declared: [number(.windowsLatin5), number(.isoLatin5)]),
        ]

        /// `sample` read this way, if that makes sense.
        func reading(of sample: Data) -> String? {
            guard let text = String(data: sample, encoding: encoding), isPlausible(sample, text) else { return nil }
            let recognizer = NLLanguageRecognizer()
            // The English words in a Chinese text say nothing.
            recognizer.processString(leads.isEmpty ? text : String(String.UnicodeScalarView(text.unicodeScalars.filter { !$0.isASCII || !$0.properties.isAlphabetic })))
            return recognizer.dominantLanguage.map(languages.contains) == true ? text : nil
        }

        func isPlausible(_ sample: Data) -> Bool { String(data: sample, encoding: encoding).map { isPlausible(sample, $0) } ?? false }

        private func isPlausible(_ sample: Data, _ text: String) -> Bool {
            leads.isEmpty ? hasWholeWords(text) : isEveryday(sample)
        }

        /// Few rare characters, which is what Chinese read as another Chinese turns into.
        private func isEveryday(_ sample: Data) -> Bool {
            let isShiftJIS = leads[0].lowerBound < 0xA1, isBig5 = leads.count == 1
            var all = 0, everyday = 0
            var bytes = sample[...]
            while let first = bytes.popFirst() {
                guard first >= 0x80 else { continue }
                all += 1
                // Narrow kana, alone in a byte.
                if isShiftJIS, (0xA1...0xDF).contains(first) { continue }
                guard let second = bytes.popFirst() else { break }
                if leads.contains(where: { $0.contains(first) }), isShiftJIS || isBig5 || second >= 0xA1 { everyday += 1 }
            }
            return everyday * 100 >= all * 85
        }

        /// Few signs or capitals in the middle of a word, as in "Ð¡Ã¤" or "prŽs".
        private func hasWholeWords(_ text: String) -> Bool {
            var all = 0, odd = 0
            var last: Unicode.Scalar = " "
            for next in text.unicodeScalars {
                defer { last = next }
                if !next.isASCII { all += 1 }
                if next.properties.isUppercase, last.properties.isLowercase, !(next.isASCII && last.isASCII) { odd += 1 }
                if (0x80..<0xA0).contains(next.value) || next == "×" || next == "÷"
                    || Self.signs.contains(next) && last.properties.isAlphabetic { odd += 1 }
            }
            return odd * 10 <= all
        }

        private static let signs = Set("¡¢£¤¥¦§¨ª¬¯±²³´µ¶¸¹º¼½¾¿†‡ƒˆ‰‹„•".unicodeScalars)
    }
}
