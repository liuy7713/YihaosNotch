import AppKit
import Foundation
import Testing
@testable import YihaosNotch

/// The same words saved in every way come out the same, or not at all: never as gibberish.
struct TextEncodingTests {
    private let own = OwnFolder("TextEncodingTests")
    private var folder: URL { own.url }

    static func encoding(_ number: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(number.rawValue)))
    }

    struct Sample: Sendable, CustomTestStringConvertible {
        var name: String
        var text: String
        var encoding: String.Encoding
        /// What a web page calls it.
        var charset: String
        var mark: [UInt8] = []
        var data: Data { Data(mark) + text.data(using: encoding)! }
        var testDescription: String { name }
    }

    static let simplified = "合同到期前一个月通知。押金在十四天内退还，维修费用由房东承担。\n请在六点以前关闭北门。"
    static let traditional = "合約到期前一個月通知。押金在十四天內退還，維修費用由房東承擔。\n請在六點以前關閉北門。"
    static let japanese = "契約は三月に終わります。鍵は受付に返してください。\n雨の日は北門を閉めます。"
    static let french = "Les clés sont rendues à la réception après l’été.\nLe café ouvre à six heures, même à Noël."

    static let samples = [
        Sample(name: "GB18030", text: simplified, encoding: encoding(.GB_18030_2000), charset: "gb2312"),
        Sample(name: "GBK", text: simplified, encoding: encoding(.dosChineseSimplif), charset: "GBK"),
        Sample(name: "Big5", text: traditional, encoding: encoding(.dosChineseTrad), charset: "big5"),
        Sample(name: "Shift-JIS", text: japanese, encoding: encoding(.dosJapanese), charset: "Shift_JIS"),
        Sample(name: "Windows-1252", text: french, encoding: .windowsCP1252, charset: "iso-8859-1"),
        Sample(name: "UTF-16 with a mark", text: simplified, encoding: .utf16LittleEndian, charset: "utf-16", mark: [0xFF, 0xFE]),
        Sample(name: "UTF-16 the other way round", text: french, encoding: .utf16BigEndian, charset: "utf-16", mark: [0xFE, 0xFF]),
        Sample(name: "UTF-16 without a mark", text: simplified, encoding: .utf16LittleEndian, charset: "utf-16"),
        Sample(name: "English in UTF-16 without a mark", text: "The gate is shut at six.\nKeys go back.", encoding: .utf16BigEndian, charset: "utf-16"),
        Sample(name: "UTF-8", text: simplified, encoding: .utf8, charset: "utf-8"),
        Sample(name: "UTF-8 with a mark", text: french, encoding: .utf8, charset: "utf-8", mark: [0xEF, 0xBB, 0xBF]),
    ]

    private func write(_ data: Data, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func converted(_ file: URL, to target: ConvertTarget) async throws -> String {
        let out = folder.appendingPathComponent("\(UUID().uuidString).\(target == .html ? "html" : "txt")")
        do { _ = try await Documents.convert(file, to: target, useWord: false, out: out) } catch ConvertError.unreadable where mayTryAgain(file) {
            _ = try await Documents.convert(file, to: target, useWord: false, out: out)
        }
        return try String(contentsOf: out, encoding: .utf8)
    }

    /// `text` is all there, line by line.
    private func expect(_ text: String, in result: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for line in text.components(separatedBy: .newlines) { #expect(result.contains(line), "\(result)", sourceLocation: sourceLocation) }
        #expect(!result.contains("\u{FFFD}") && !result.contains("\0"), sourceLocation: sourceLocation)
    }

    @Test(arguments: samples) func aTextFileReadsTheSame(_ sample: Sample) async throws {
        let file = try write(sample.data, "note.txt")
        // Exactly, with its line breaks.
        #expect(try await converted(file, to: .text) == sample.text)
    }

    @Test(arguments: samples) func markdownReadsTheSame(_ sample: Sample) async throws {
        var note = sample
        note.text = "# " + sample.text.replacing("\n", with: "\n\n")
        let file = try write(note.data, "note.md")
        expect(sample.text, in: try await converted(file, to: .html))
    }

    /// Whether the page says what it's in, in either way, or doesn't.
    @Test(arguments: samples, ["", "<meta charset=\"%\">", "<META http-equiv='Content-Type' content='text/html; charset=%'>"])
    func aWebPageReadsTheSame(_ sample: Sample, declaration: String) async throws {
        var page = sample
        page.text = "<html><head>\(declaration.replacing("%", with: sample.charset))<title>x</title></head><body><p>"
            + sample.text.replacing("\n", with: "</p><p>") + "</p></body></html>"
        expect(sample.text, in: try await converted(try write(page.data, "page.html"), to: .text))
    }

    /// Word gets a copy it needn't guess about. (Only the copy: Word isn't opened here.)
    @Test(arguments: samples, ["<meta charset=\"%\">", "<meta content=\"text/html; charset=%\" http-equiv=content-type>", "<?xml version=\"1.0\" encoding=\"%\"?>"])
    func theCopyForWordSaysItIsUTF8(_ sample: Sample, declaration: String) throws {
        let said = declaration.replacing("%", with: sample.charset), isXML = said.hasPrefix("<?")
        var page = sample
        page.text = (isXML ? said + "\n" : "") + "<html><head lang=\"x\">\(isXML ? "" : said)</head><body>\(sample.text)</body></html>"
        let copy = folder.appendingPathComponent("copy.html")
        try WordAutomation.copy(try write(page.data, "page.html"), to: copy)
        let made = try String(contentsOf: copy, encoding: .utf8)
        expect(sample.text, in: made)
        #expect(made.contains("<html><head lang=\"x\"><meta charset=\"utf-8\">"), "\(made)")
        #expect(made.components(separatedBy: "charset").count == 2 && !made.contains("encoding="))
    }

    @Test func aPageWithoutAHeadStillSaysItIsUTF8() {
        #expect(TextDecoding.declaringUTF8("<!DOCTYPE html><p>é") == "<!DOCTYPE html><meta charset=\"utf-8\"><p>é")
        #expect(TextDecoding.declaringUTF8("<p>é") == "<meta charset=\"utf-8\"><p>é")
        #expect(TextDecoding.declaringUTF8("<HTML lang=de><p>é") == "<HTML lang=de><meta charset=\"utf-8\"><p>é")
    }

    @Test(arguments: samples) func theCopyOfATextFileForWordIsUTF8(_ sample: Sample) throws {
        let copy = folder.appendingPathComponent("copy.txt")
        try WordAutomation.copy(try write(sample.data, "note.txt"), to: copy)
        let made = try Data(contentsOf: copy)
        // One that's UTF-8 already is left as it is.
        #expect(sample.name == "UTF-8" ? made == sample.data : made == Data([0xEF, 0xBB, 0xBF]) + Data(sample.text.utf8))
    }

    /// Bytes that nothing can be made of for sure.
    static let unclear: [(name: String, data: Data)] = {
        // Half a character at the end of UTF-16.
        let odd = Data([0xFF, 0xFE]) + "The gate is shut".data(using: .utf16LittleEndian)! + Data([0x41])
        let noise = Data((0..<400).map { UInt8(($0 * 97 + 13) % 256) })
        // Two characters that are as good in Chinese, Korean or Japanese.
        return [("short", "北京".data(using: encoding(.GB_18030_2000))!), ("odd", odd), ("noise", noise)]
    }()

    /// UTF-8 with its last character cut in two, or a byte gone wrong: all the rest is right.
    @Test func textWithAByteGoneWrongIsStillRead() async throws {
        let cut = Data("Le café est à côté, près de la clé".utf8.dropLast())
        var damaged = Data((Self.simplified + Self.french).utf8)
        damaged.insert(0xFF, at: 30)
        for (name, data) in [("cut", cut), ("damaged", damaged)] {
            #expect(String(data: data, encoding: .utf8) == nil)
            for ending in ["txt", "md", "html"] {
                #expect(try TextDecoding.text(of: try write(data, "\(name).\(ending)"), isHTML: ending == "html")
                    == String(decoding: data, as: UTF8.self))
            }
        }
    }

    /// Gibberish is worse than saying so.
    @Test(arguments: unclear.indices) func whatCantBeToldIsRefused(_ index: Int) async throws {
        let (name, data) = Self.unclear[index]
        for ending in ["txt", "md", "html"] {
            let file = try write(data, "\(name).\(ending)")
            let reason = ConvertError.unclearText("\(name).\(ending)")
            await #expect(throws: reason) { try await converted(file, to: ending == "md" ? .html : .text) }
        }
        #expect(ConvertError.unclearText("a.txt").description == "Couldn't tell how the text in a.txt is stored. Save it as UTF-8 and try again.")
    }

    /// The same text is told apart from its look-alikes at any length, or refused.
    @Test(arguments: samples) func aShorterFileIsNeverMisread(_ sample: Sample) {
        // UTF-16 with neither a mark nor a space can be the same bytes as other text.
        let least = sample.name.contains("without") ? 12 : 1
        for length in least...sample.text.count {
            var short = sample
            short.text = String(sample.text.prefix(length))
            let read = try? TextDecoding.text(from: short.data, named: "x")
            #expect(read == nil || read == short.text, "\(short.text) as \(read ?? "")")
        }
    }

    /// Greek, Russian, Korean and Polish were never asked for, but mustn't pass for French.
    @Test(arguments: [
        ("Το συμβόλαιο λήγει τον Μάρτιο. Τα κλειδιά επιστρέφονται.", String.Encoding.windowsCP1253),
        ("Договор заканчивается в марте. Ключи нужно вернуть в офис.", .windowsCP1251),
        ("계약은 삼월에 끝납니다. 열쇠는 안내에 돌려주세요.", encoding(.dosKorean)),
        ("Zażółć gęślą jaźń przy łóżku. Umowa kończy się w marcu.", .windowsCP1250),
    ]) func otherLanguagesArentTakenForFrench(text: String, encoding: String.Encoding) {
        let read = try? TextDecoding.text(from: text.data(using: encoding)!, named: "x")
        #expect(read == nil || read == text)
    }

    /// A page that says it's Western because its editor always does.
    @Test func aWrongDeclarationIsntBelieved() throws {
        let page = "<html><head><meta charset=\"iso-8859-1\"></head><body>\(Self.simplified)</body></html>"
        let data = try #require(page.data(using: Self.encoding(.GB_18030_2000)))
        #expect(try TextDecoding.text(from: data, named: "x", isHTML: true) == page)
        // Said beyond the start of the page, it isn't looked for.
        let late = Data(repeating: 0x20, count: 3000) + Data("<meta charset=\"big5\">".utf8) + Data([0xB1, 0xB1, 0xBE, 0xA9])
        #expect(throws: ConvertError.self) { try TextDecoding.text(from: late, named: "x", isHTML: true) }
    }

    /// TextEdit notes what it saved a file as.
    @Test func whatTheAppThatSavedItNotedIsUsed() async throws {
        let text = "北京"
        let file = try write(text.data(using: Self.encoding(.GB_18030_2000))!, "short.txt")
        let note = Array("GB18030;1586".utf8)
        #expect(setxattr(file.path, "com.apple.TextEncoding", note, note.count, 0, 0) == 0)
        #expect(try await converted(file, to: .text) == text)
    }

    @Test func lineBreaksAndPlainTextStayAsTheyWere() async throws {
        for text in ["One\r\nTwo\r\n", "One\rTwo", "\tOne\n\n\u{0C}Two  \n", "", "café"] {
            #expect(try TextDecoding.text(from: Data(text.utf8), named: "x") == text)
            let file = try write(Data(text.utf8), "plain.txt")
            guard case .plain(let plain) = try TextSystem.written(in: file) else { throw CocoaError(.fileReadUnknown) }
            // As macOS itself reads it, with the same font.
            try await MainActor.run {
                let (ours, theirs) = (TextSystem.read(plain: plain), try NSAttributedString(url: file, options: [:], documentAttributes: nil))
                #expect(ours.isEqual(to: theirs))
            }
        }
        let windows = Self.french.replacing("\n", with: "\r\n") + "\r\n"
        #expect(try TextDecoding.text(from: windows.data(using: .windowsCP1252)!, named: "x") == windows)
        // Text with a stray zero or a few colours in it is still text.
        let log = String(repeating: "\u{1B}[31mfailed\u{1B}[0m at six\n", count: 20) + "\0"
        #expect(try TextDecoding.text(from: Data(log.utf8), named: "x") == log)
    }

    /// The limits are where they were, and a long file in one line is told by its beginning.
    @Test func longFiles() async throws {
        let long = String(repeating: Self.simplified.replacing("\n", with: ""), count: 2000)
        #expect(try TextDecoding.text(from: long.data(using: Self.encoding(.GB_18030_2000))!, named: "x") == long)
        for ending in ["txt", "html", "md"] {
            let file = folder.appendingPathComponent("long.\(ending)")
            #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(TextSystem.sizeLimit) + 1)
            try handle.close()
            await #expect(throws: ConvertError.tooLarge("long.\(ending)")) { try await converted(file, to: .text) }
        }
    }
}

/// macOS gives up on a page after ten seconds, which a busy Mac can take: once more then, and the
/// check says so. Not where these tests run apart from the rest, with nothing else to blame.
private func mayTryAgain(_ file: URL) -> Bool {
    guard ProcessInfo.processInfo.environment["WEB_PAGES_ALONE"] == nil else { return false }
    print("A second try was needed for \(file.lastPathComponent).")
    return true
}

/// Here because these are done one at a time: another looks at what's left in the folder
/// that text files pass through.
extension AskReadingTests {
    @Test func readsTheSameWordsHoweverTheyWereSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func read(_ file: URL) async throws -> FileText {
            do { return try await AskReading.text(of: file) { _ in } } catch ConvertError.unreadable where mayTryAgain(file) {
                return try await AskReading.text(of: file) { _ in }
            }
        }
        // Asking takes a text apart into sentences.
        func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        for ending in ["txt", "md", "html"] {
            let file = folder.appendingPathComponent("note.\(ending)")
            // Told apart as for a conversion, which is held to all of them above.
            for sample in TextEncodingTests.samples where everyCase || ["GBK", "Windows-1252", "UTF-16 without a mark"].contains(sample.name) {
                try sample.data.write(to: file)
                let words = try await read(file).passages.map(\.text).joined()
                #expect(bare(words) == bare(sample.text), "\(sample.name), \(ending)")
            }
            for (name, data) in TextEncodingTests.unclear {
                try data.write(to: file)
                await #expect(throws: ConvertError.unclearText(file.lastPathComponent), "\(name)") { _ = try await AskReading.text(of: file) { _ in } }
            }
        }
    }
}
