import AppKit
import os
import UniformTypeIdentifiers

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// Word, RTF, OpenDocument, HTML, plain text and Markdown to PDF, Word, text or HTML.
/// Microsoft Word does it when it's installed and the setting allows (it lays the
/// document out exactly as Word would print it), or Pages for Word files without Word
/// (it keeps pictures, page breaks and most of the layout); otherwise macOS's text
/// system does, which keeps text, fonts and tables but not the layout.
enum Documents {
    /// Word and OpenDocument files are zipped and often big with pictures; the size limit
    /// is for text that has to be laid out.
    static func isZipped(_ file: URL) -> Bool { ["docx", "odt", "rtfd"].contains(file.pathExtension.lowercased()) }

    /// Converts `input` to `out`. Returns a note when Word was wanted but couldn't help, or
    /// when pictures were lost without it.
    static func convert(_ input: URL, to target: ConvertTarget, useWord: Bool, out: URL) async throws -> String? {
        let name = input.lastPathComponent
        let isMarkdown = ConvertCatalog.kind(of: input) == .markdown
        var markdown: String?
        if isMarkdown { markdown = try TextDecoding.text(of: input) }
        let title = input.deletingPathExtension().lastPathComponent
        let folder = input.deletingLastPathComponent()

        if target == .html, let markdown {
            // Image paths stay as written, relative to the page: no full paths (with
            // the user's name in them) end up in a file that gets shared.
            let html = MarkdownHTML.document(markdown, title: title, base: nil)
            try html.write(to: out, atomically: true, encoding: .utf8)
            return nil
        }

        var note: String?
        switch ConvertCatalog.app(for: input, to: target, useWord: useWord) {
        case .word:
            if let markdown {
                // Word reads HTML well; images beside the Markdown file are copied
                // along so Word can reach them.
                if await WordAutomation.convertMarkdown(markdown, title: title, folder: folder, to: target, out: out) {
                    return nil
                }
            } else if await WordAutomation.convert(input, to: target, out: out) {
                return nil
            }
            // Stop pressed while Word was busy: nothing is saved.
            try Task.checkCancellation()
            note = "Made without Word, which didn't respond."
        // Pages opens only Word's own.
        case .pages where !TextSystem.isMisnamed(input):
            do {
                try await IWorkAutomation.convert(input, with: .pages, to: target == .pdf ? .pdf : .word, out: out)
                return nil
            } catch let error as ConvertError {
                try Task.checkCancellation()
                note = if case .notAllowed = error {
                    "Made without Pages, which this app isn't allowed to control."
                } else {
                    "Made without Pages, which couldn't open it."
                }
            }
        default:
            break
        }

        // The text system lays out on the main thread; a huge log or CSV would freeze
        // the notch for minutes.
        let size = (try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > TextSystem.sizeLimit, !isZipped(input) { throw ConvertError.tooLarge(name) }

        // Packed, a small file can hold any amount of text, all of which macOS would lay out.
        let unpacked = try mainPart(of: input)

        // Read once each: every part is a program of its own to start.
        let isWord = input.pathExtension.lowercased() == "docx"
        let list = isWord ? try? XLSX.part("word/_rels/document.xml.rels", in: input, name: name) : nil
        let main = isWord ? unpacked : nil
        var lostPictures = target != .text && hasUnreadPictures(input, list: list)
        let lostParts = try list.flatMap { try unreadParts(input, list: $0) }
        let lostNumbers = main.map { hasNumbers($0, in: input) } ?? false
        let once = try main.flatMap { try WordBoxes.withoutRepeats($0, of: input, in: out.deletingLastPathComponent()) }
        defer { if let once { try? FileManager.default.removeItem(at: once) } }
        // Only macOS's reader and the layout need the main thread: a long page is taken apart
        // and put together again before that.
        let page: TextSystem.Page?, plain: String?
        if let markdown {
            page = .init(MarkdownHTML.document(markdown, title: title, base: folder, remoteImages: false))
            plain = nil
        } else {
            switch try TextSystem.written(in: input) {
            case .html(let html): (page, plain) = (.init(html), nil)
            case .plain(let text): (page, plain) = (nil, text)
            case nil: (page, plain) = (nil, nil)
            }
        }
        try Task.checkCancellation()
        let keptPictures = try await MainActor.run {
            let text = if let page {
                try TextSystem.read(page, name: name, base: isMarkdown ? nil : input)
            } else if let plain {
                TextSystem.read(plain: plain)
            } else {
                try TextSystem.read(once ?? input, name: name)
            }
            switch target {
            case .pdf: try TextSystem.printPDF(text, to: out, name: name)
            case .word: try TextSystem.writeWord(text, to: out, name: name)
            default: try TextSystem.writeText(text, to: out)
            }
            return text.containsAttachments(in: NSRange(location: 0, length: text.length))
        }
        // Its Word files have none, even of the pictures it does read.
        if target == .word, keptPictures { lostPictures = true }
        let missing = lostParts.map { "Its \($0) were left out." }
        let numbers = lostNumbers ? "Its numbered lists have bullets instead." : nil
        let parts = missing == nil && numbers == nil ? nil : [missing, numbers].compactMap(\.self).joined(separator: " ")
        guard lostPictures else {
            let said = [note, parts].compactMap(\.self)
            return said.isEmpty ? nil : said.joined(separator: " ")
        }
        if let note { return [note, "Its pictures were left out.", parts].compactMap(\.self).joined(separator: " ") }
        let pages = ConvertCatalog.pagesOpensExtensions.contains(input.pathExtension.lowercased())
        return ["Its pictures were left out: they need Microsoft Word\(pages ? " or Pages" : "").", parts]
            .compactMap(\.self).joined(separator: " ")
    }

    /// The most text one part of a zipped document may have, tags included: a book has a few megabytes.
    private static let unpackedLimit = 100_000_000

    /// Throws if a part that macOS reads has more; otherwise the one with the text, if it's zipped.
    private static func mainPart(of input: URL) throws -> Data? {
        let parts: [String] = switch TextSystem.documentType(of: input) {
        case .officeOpenXML: ["word/document.xml", "word/styles.xml", "word/numbering.xml"]
        case .openDocument: ["content.xml", "styles.xml"]
        default: []
        }
        var main: Data?
        for part in parts {
            try Task.checkCancellation()
            do {
                let data = try XLSX.part(part, in: input, name: input.lastPathComponent, limit: unpackedLimit)
                if part == parts[0] { main = data }
            } catch ConvertError.unreadable {
                // macOS may still read it.
            }
        }
        return main
    }

    /// What a Word file says outside its main text, which macOS's text system passes over
    /// without a word: "footnotes and headers". Nil if there's nothing in them to miss.
    /// `list` is what the Word file says its parts are.
    private static func unreadParts(_ input: URL, list: Data) throws -> String? {
        let name = input.lastPathComponent
        let targets = String(decoding: list, as: UTF8.self).matches(of: /Target="(?:\/word\/)?((footnotes|endnotes|header|footer)[0-9]*\.xml)"/)
            .map { (file: String($0.output.1), kind: String($0.output.2)) }
        var found: Set<String> = []
        // Long documents have a header for every section: a few are enough to know.
        for (file, kind) in targets.prefix(12) where !found.contains(kind) {
            try Task.checkCancellation()
            guard let data = try? XLSX.part("word/\(file)", in: input, name: name) else { continue }
            // Word writes a file of notes that has only the line above them.
            let words = texts(in: data).joined(separator: " ")
            // "Page 2 of 7" isn't missed.
            let isPageNumber = words.replacing(/\b(?:page|of)\b/.ignoresCase(), with: "").contains(where: \.isLetter) == false
            if kind.hasSuffix("notes") ? words.contains(where: { !$0.isWhitespace }) : !isPageNumber { found.insert(kind) }
        }
        let names = [("footnotes", "footnotes"), ("endnotes", "endnotes"), ("header", "headers"), ("footer", "footers")]
            .filter { found.contains($0.0) }.map(\.1)
        return names.isEmpty ? nil : names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    /// Whether it has numbered lists, which macOS's text system gives bullets.
    private static func hasNumbers(_ main: Data, in input: URL) -> Bool {
        // (Not with a pattern: a long document's main part is tens of megabytes.)
        let mark = Data("<w:numId w:val=\"".utf8)
        var used: Set<String> = [], at = main.startIndex
        while let found = main.range(of: mark, in: at..<main.endIndex) {
            used.insert(String(decoding: main[found.upperBound...].prefix { $0 != UInt8(ascii: "\"") }, as: UTF8.self))
            at = found.upperBound
        }
        guard !used.isEmpty, let list = try? XLSX.part("word/numbering.xml", in: input, name: input.lastPathComponent)
        else { return false }
        // Each list is of a kind, which says what its first level has.
        var kinds: Set<String> = [], formats: [String: String] = [:], isUsed = false, kind: String?
        XMLWalker.walk(list, start: { (element: String, attributes: [String: String]) -> Void in
            switch element {
            case "num": (isUsed, kind) = (attributes["numId"].map(used.contains) ?? false, nil)
            case "abstractNumId": if isUsed, let value = attributes["val"] { kinds.insert(value) }
            case "abstractNum": kind = attributes["abstractNumId"]
            case "numFmt": if let id = kind, formats[id] == nil { formats[id] = attributes["val"] }
            default: break
            }
        })
        return kinds.contains { !["bullet", "none", nil].contains(formats[$0]) }
    }

    /// The words in a part of a Word file, as they're split up there.
    private static func texts(in part: Data) -> [String] {
        var texts: [String] = [], isText = false
        XMLWalker.walk(part, start: { element, _ in
            isText = element == "t"
            if isText { texts.append("") }
            return true
        }, end: { if $0 == "t" { isText = false } }, text: { if isText { texts[texts.count - 1] += $0 } })
        return texts
    }

    /// Whether the document has pictures where macOS's text system passes them over without
    /// a word. Not known of a .doc.
    /// `list` is what a Word file says its parts are.
    private static func hasUnreadPictures(_ input: URL, list: Data?) -> Bool {
        func has(_ text: String, in data: Data?) -> Bool { data?.range(of: Data(text.utf8)) != nil }
        let name = input.lastPathComponent
        return switch input.pathExtension.lowercased() {
        case "docx": has("/relationships/image", in: list)
        case "odt": has("<draw:image", in: try? XLSX.part("content.xml", in: input, name: name))
        case "rtf": has("\\pict", in: try? Data(contentsOf: input))
        default: false
        }
    }
}

/// macOS's own text system: reads what TextEdit reads, writes PDF by "printing" and
/// Word by its .docx writer.
@MainActor
enum TextSystem {
    /// Bigger documents are refused rather than laid out on the main thread.
    nonisolated static let sizeLimit = 25_000_000

    /// `name` is the original's, when `url` is a copy of it.
    static func read(_ url: URL, name: String? = nil) throws -> NSAttributedString {
        // Told what it is. Left to guess, macOS opens other kinds too, whatever the name says.
        guard let type = documentType(of: url) else { throw ConvertError.unreadable(name ?? url.lastPathComponent) }
        do {
            return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
        } catch {
            throw ConvertError.unreadable(name ?? url.lastPathComponent)
        }
    }

    enum Written: Sendable {
        case html(String), plain(String)
    }

    /// What a web page or plain text file says, also one that's named like a Word or OpenDocument
    /// file, as some websites save theirs; nil for any other kind.
    nonisolated static func written(in url: URL) throws -> Written? {
        if isMisnamed(url) { return try writtenInMisnamed(url) }
        if isHTML(url) { return .html(try TextDecoding.text(of: url, isHTML: true)) }
        guard isPlainText(url) else { return nil }
        let text = try TextDecoding.text(of: url)
        // macOS takes a log or a script that begins like a page for one; a .txt never.
        let isPage = url.pathExtension.lowercased() != "txt" && text.prefix(200).trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().hasPrefix("<!doctype html")
        return isPage ? .html(text) : .plain(text)
    }

    /// Which of the kinds that macOS reads it is, by what it begins with: Word's and OpenDocument
    /// files are saved under each other's names, and RTF as .doc. Nil for anything else.
    nonisolated static func documentType(of url: URL) -> NSAttributedString.DocumentType? {
        switch url.pathExtension.lowercased() {
        case "rtf": return .rtf
        case "rtfd": return .rtfd
        default: break
        }
        guard let start = start(of: url) else { return nil }
        if start.starts(with: Array("{\\rtf".utf8)) { return .rtf }
        if start.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return .docFormat }
        if start.starts(with: Array("PK".utf8)) {
            // OpenDocument files begin with a part of this name, or should.
            if start.dropFirst(30).starts(with: Array("mimetype".utf8)) { return .openDocument }
            let isOpen = url.pathExtension.lowercased() == "odt" && (try? XLSX.part("content.xml", in: url, name: "")) != nil
            return isOpen ? .openDocument : .officeOpenXML
        }
        // Word 2003's XML, with or without UTF-8's mark in front.
        let xml = start.starts(with: [0xEF, 0xBB, 0xBF]) ? start.dropFirst(3) : start
        let marks = ["schemas.microsoft.com/office/word/2003/wordml", "progid=\"Word.Document\""]
        return xml.starts(with: Array("<?xml".utf8)) && marks.contains { start.range(of: Data($0.utf8)) != nil } ? .wordML : nil
    }

    /// Whether it's named like a Word or OpenDocument file and isn't any kind of document.
    nonisolated static func isMisnamed(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()),
              ConvertCatalog.wordTypes.contains(where: type.conforms(to:)) else { return false }
        return start(of: url) != nil && documentType(of: url) == nil
    }

    private nonisolated static func writtenInMisnamed(_ url: URL) throws -> Written {
        let name = url.lastPathComponent
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size <= sizeLimit else { throw ConvertError.tooLarge(name) }
        // A property list, as Safari saves pages in with all that belongs to them. No document is one.
        guard start(of: url)?.starts(with: Array("bplist".utf8)) != true else { throw ConvertError.unreadable(name) }
        let text = try TextDecoding.text(of: url, isHTML: true)
        let head = text.prefix(1000).lowercased()
        guard !head.contains("<!doctype plist"), !head.contains("<plist") else { throw ConvertError.unreadable(name) }
        let isPage = head.drop(while: \.isWhitespace).first == "<" && (head.contains("<!doctype html") || head.contains("<html"))
        return isPage ? .html(text) : .plain(text)
    }

    /// Nil for a folder, or what can't be read.
    private nonisolated static func start(of url: URL) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: 4000)
    }

    /// In the font macOS reads such files in.
    static func read(plain text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.userFont(ofSize: 12) ?? .systemFont(ofSize: 12)])
    }

    /// HTML with anything that would load from the web taken out: converting never goes
    /// online. macOS's reader is only ever given one of these. Making one takes a while for a
    /// long page, and doesn't need the main thread.
    struct Page: Sendable {
        fileprivate let data: Data
        init(_ html: String) { data = Data(TextSystem.offline(html).utf8) }
    }

    nonisolated static func isHTML(_ url: URL) -> Bool {
        ConvertCatalog.kind(of: url) == .document && UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .html) == true
    }

    nonisolated static func isPlainText(_ url: URL) -> Bool {
        ConvertCatalog.kind(of: url) == .document && UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .plainText) == true
    }

    static func read(_ page: Page, name: String, base: URL? = nil) throws -> NSAttributedString {
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
            .timeout: 10,
        ]
        if let base { options[.baseURL] = base }
        guard let text = try? NSAttributedString(data: page.data, options: options, documentAttributes: nil)
        else { throw ConvertError.unreadable(name) }
        return text
    }

    /// Without scripts, frames, linked stylesheets and pictures on the web.
    nonisolated static func offline(_ html: String) -> String { OfflineHTML.page(html) }

    /// Paginates onto the default paper size (A4 or Letter, as the region has it).
    static func printPDF(_ text: NSAttributedString, to url: URL, name: String) throws {
        let info = NSPrintInfo(dictionary: [
            .jobDisposition: NSPrintInfo.JobDisposition.save,
            .jobSavingURL: url,
        ])
        info.paperSize = NSPrintInfo.shared.paperSize
        for edge in [\NSPrintInfo.topMargin, \.bottomMargin, \.leftMargin, \.rightMargin] {
            info[keyPath: edge] = 56
        }
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        // Otherwise a short document lands in the middle of the page.
        info.isVerticallyCentered = false

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        // TextKit 1: only its layout draws table borders when printing.
        let view = NSTextView(usingTextLayoutManager: false)
        // Dark mode would print default-coloured text white.
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 100)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.drawsBackground = false
        view.textStorage?.setAttributedString(text)
        if let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            view.setFrameSize(NSSize(width: width, height: max(layout.usedRect(for: container).height, 20)))
        }
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run(), FileManager.default.fileExists(atPath: url.path) else {
            throw ConvertError.failed(name)
        }
        try WholeFile.checkPDF(url, named: name)
    }

    static func writeWord(_ text: NSAttributedString, to url: URL, name: String) throws {
        do {
            let data = try text.data(from: NSRange(location: 0, length: text.length),
                                     documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            try data.write(to: url)
        } catch {
            throw ConvertError.failed(name)
        }
    }

    static func writeText(_ text: NSAttributedString, to url: URL) throws {
        // A page break and a break within a paragraph would show as nothing, with the words either
        // side run together, and a picture as a mark for something missing.
        let plain = text.string.replacing("\u{0C}", with: "\n").replacing("\u{2028}", with: "\n").replacing("\u{FFFC}", with: "")
        try plain.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Converts with Microsoft Word over AppleScript. Word is sandboxed, so it only works
/// in one folder of ours (~/Library/Caches/com.yihao.YihaosNotch/Word): the first time,
/// Word asks once for access to it, and macOS asks once whether this app may control
/// Word. Anything going wrong (Word missing, declined, too slow) returns false, and
/// the text system takes over.
enum WordAutomation {
    static let bundleID = "com.microsoft.Word"

    static var folder: URL { ConvertApp.word.folder }

    /// Set after Word first converts something: from then on it isn't brought to the
    /// front (the first time it may need to show its access dialog).
    private static let workedKey = "wordConversionWorked"

    static func convert(_ input: URL, to target: ConvertTarget, out: URL) async -> Bool {
        guard let turn = try? await AppUse.current.turn(for: .word) else { return false }
        defer { turn.end() }
        let work = folder
        let id = UUID().uuidString
        let source = work.appendingPathComponent("\(id).\(input.pathExtension)")
        do {
            try ConvertApp.prepare(work)
            try copy(input, to: source)
            ConvertApp.markStaged(source)
        } catch {
            try? FileManager.default.removeItem(at: source)
            return false
        }
        return await run(source, id: id, to: target, out: out, in: turn)
    }

    /// The copy that Word is given. A web page has nothing in it to load, and text says what it's
    /// written in. Any other document is as it was: what it links to is up to Word.
    static func copy(_ input: URL, to source: URL) throws {
        // Long lists and logs are as they are: too much to go through here.
        let size = (try? FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int) ?? 0
        let isLong = size > TextSystem.sizeLimit && TextSystem.isPlainText(input)
        switch isLong ? nil : try TextSystem.written(in: input) {
        case .html(let html):
            // Word would load the page's web images and stylesheets: not in here.
            try TextDecoding.declaringUTF8(TextSystem.offline(html)).write(to: source, atomically: true, encoding: .utf8)
        case .plain(let text) where !TextDecoding.isUTF8(text, asIn: input):
            // With a mark, as Excel gets.
            try ("\u{FEFF}" + text).write(to: source, atomically: true, encoding: .utf8)
        default:
            try ConvertApp.copy(input, to: source)
        }
    }

    static func convertMarkdown(_ markdown: String, title: String, folder base: URL, to target: ConvertTarget,
                                out: URL) async -> Bool {
        guard let turn = try? await AppUse.current.turn(for: .word) else { return false }
        defer { turn.end() }
        let work = folder
        let id = UUID().uuidString
        let source = work.appendingPathComponent("\(id).html")
        var copied: [URL] = []
        do {
            try ConvertApp.prepare(work)
            // No web images: Word would fetch them. Nor pictures from outside the
            // document's folder.
            let page = MarkdownHTML.document(markdown, title: title, base: base, remoteImages: false)
            let (html, images) = localImages(in: page, base: base) { "\(id)-\($0).\($1.pathExtension)" }
            for image in images {
                let copy = work.appendingPathComponent(image.name)
                copied.append(copy)
                try ConvertApp.copy(image.from, to: copy)
                ConvertApp.markStaged(copy)
            }
            try html.write(to: source, atomically: true, encoding: .utf8)
            ConvertApp.markStaged(source)
        } catch {
            for url in [source] + copied { try? FileManager.default.removeItem(at: url) }
            return false
        }
        return await run(source, with: copied, id: id, to: target, out: out, in: turn)
    }

    /// Local images, by their full file URLs, become copies next to the page, named
    /// by `name` (from their number and URL). Only image files of a sensible size in
    /// the document's folder (`base`): anything else becomes its description, so Word
    /// is never pointed at another file.
    static func localImages(in html: String, base: URL, name: (Int, URL) -> String)
        -> (html: String, copies: [(from: URL, name: String)]) {
        var html = html
        var copies: [(from: URL, name: String)] = []
        let pattern = try! NSRegularExpression(pattern: #"<img src="(file://[^"]+)" alt="([^"]*)">"#)
        // From the end, so earlier ranges stay where they were.
        for match in pattern.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let tag = Range(match.range, in: html), let src = Range(match.range(at: 1), in: html),
                  let alt = Range(match.range(at: 2), in: html)
            else { continue }
            // The attribute is HTML: "R&D.png" is written "R&amp;D.png".
            guard let url = URL(string: MarkdownHTML.unescape(String(html[src]))), MarkdownHTML.isInside(url, folder: base),
                  isCopyableImage(url)
            else {
                html.replaceSubrange(tag, with: String(html[alt]))
                continue
            }
            let copy = name(copies.count, url)
            copies.append((url, copy))
            html.replaceSubrange(src, with: MarkdownHTML.escape(copy))
        }
        return (html, copies)
    }

    private static func isCopyableImage(_ url: URL) -> Bool {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= 50_000_000,
              values.contentType?.conforms(to: .image) == true
        else { return false }
        return true
    }

    static let tidyHandler = OfficeScript.tidyHandler(bundleID: bundleID, kind: "document")

    // Word's `open` returns nothing (setting a variable to it leaves it undefined),
    // so the copy is found by its file, as PowerPoint's is. Variable names
    // must not be Word terms ("saved", "path", "name" are). Whatever happens, `tidy`
    // closes the copy afterwards.
    static let script = tidyHandler + """

        on run argv
            set inFile to POSIX file (item 1 of argv)
            set outPath to item 2 of argv
            set didSave to false
            set failure to "not open"
            tell application id "\(bundleID)"
                with timeout of 150 seconds
                    try
                        -- The first time, Word asks for access to the folder.
                        if item 4 of argv is "front" then activate
                        open inFile read only true add to recent files false confirm conversions false
                        repeat 30 times
                            set ourList to my ourNames(item -3 of argv)
                            if ourList is not {} then exit repeat
                            delay 1
                        end repeat
                        if ourList is {} then error "not open"
                        set theDoc to document (item 1 of ourList as text)
                        if item 3 of argv is "pdf" then
                            save as theDoc file name outPath file format format PDF add to recent files false
                        else
                            save as theDoc file name outPath file format format document default add to recent files false
                        end if
                        set didSave to true
                    on error errorText
                        set failure to errorText
                    end try
                end timeout
            end tell
            my tidy(item -2 of argv, item -1 of argv)
            if didSave then return "ok"
            error failure
        end run
        """

    /// Has Word convert `source` and removes it and `copied` afterwards, though not before Word has
    /// closed it: where it is tells it from what isn't ours.
    private static func run(_ source: URL, with copied: [URL] = [], id: String, to target: ConvertTarget, out: URL,
                            in turn: AppUse.Turn) async -> Bool {
        let result = folder.appendingPathComponent("\(id)-out.\(target.fileExtension)")
        let files = [source, result] + copied
        var tidied = false
        defer { if !tidied { for file in files { try? FileManager.default.removeItem(at: file) } } }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let ours = OfficeScript.arguments(source: source, result: result, wasRunning: wasRunning)
        let firstTime = !UserDefaults.standard.bool(forKey: workedKey)
        let output = await Osascript.run(script, arguments: [
            source.path, result.path, target == .pdf ? "pdf" : "docx",
            firstTime ? "front" : "back",
        ] + ours, deadline: 160)
        guard output == "ok", FileManager.default.fileExists(atPath: result.path) else {
            // Stopped or timed out part-way (Word may be waiting on its access
            // dialog): the copy may still be open, and be saved yet.
            tidied = true
            ConvertApp.tidy(handler: tidyHandler, named: "tidyLater", arguments: Array(ours.suffix(2)),
                            quitting: !wasRunning, removing: files, in: turn)
            log.error("Word conversion failed")
            return false
        }
        do {
            try FileManager.default.moveItem(at: result, to: out)
        } catch {
            return false
        }
        UserDefaults.standard.set(true, forKey: workedKey)
        if !wasRunning { turn.cleanUp { await ConvertApp.waitUntilQuit(.word) } }
        return true
    }
}
