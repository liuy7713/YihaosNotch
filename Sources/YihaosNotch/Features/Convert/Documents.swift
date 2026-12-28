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
        case .pages:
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

        // Read once each: every part is a program of its own to start.
        let isWord = input.pathExtension.lowercased() == "docx"
        let list = isWord ? try? XLSX.part("word/_rels/document.xml.rels", in: input, name: name) : nil
        let main = isWord ? try? XLSX.part("word/document.xml", in: input, name: name) : nil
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
            let words = String(decoding: data, as: UTF8.self).matches(of: /<w:t(?: [^>]*)?>([^<]*)<\/w:t>/).map(\.output.1).joined(separator: " ")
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
        let text = String(decoding: list, as: UTF8.self)
        // Each list is of a kind, which says what its first level has.
        let kinds = text.matches(of: /<w:num w:numId="([0-9]+)".*?<w:abstractNumId w:val="([0-9]+)"/.dotMatchesNewlines())
            .filter { used.contains(String($0.output.1)) }.map { String($0.output.2) }
        let formats = Dictionary(text.matches(of: /<w:abstractNum [^>]*?w:abstractNumId="([0-9]+)".*?<w:numFmt w:val="([A-Za-z]+)"/
            .dotMatchesNewlines()).map { (String($0.output.1), String($0.output.2)) }, uniquingKeysWith: { first, _ in first })
        return kinds.contains { !["bullet", "none", nil].contains(formats[$0]) }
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
        do {
            return try NSAttributedString(url: url, options: [:], documentAttributes: nil)
        } catch {
            throw ConvertError.unreadable(name ?? url.lastPathComponent)
        }
    }

    enum Written: Sendable {
        case html(String), plain(String)
    }

    /// What a web page or plain text file says; nil for any other kind.
    nonisolated static func written(in url: URL) throws -> Written? {
        if isHTML(url) { return .html(try TextDecoding.text(of: url, isHTML: true)) }
        guard isPlainText(url) else { return nil }
        let text = try TextDecoding.text(of: url)
        // macOS takes a log or a script that begins like a page for one; a .txt never.
        let isPage = url.pathExtension.lowercased() != "txt" && text.prefix(200).trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().hasPrefix("<!doctype html")
        return isPage ? .html(text) : .plain(text)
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
        defer { try? FileManager.default.removeItem(at: source) }
        return await run(source, id: id, to: target, out: out, in: turn)
    }

    /// The copy that Word is given, which it can read without guessing and without going online.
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
            try FileManager.default.copyItem(at: input.resolvingSymlinksInPath(), to: source)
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
        defer {
            try? FileManager.default.removeItem(at: source)
            for url in copied { try? FileManager.default.removeItem(at: url) }
        }
        do {
            try ConvertApp.prepare(work)
            // No web images: Word would fetch them. Nor pictures from outside the
            // document's folder.
            let page = MarkdownHTML.document(markdown, title: title, base: base, remoteImages: false)
            let (html, images) = localImages(in: page, base: base) { "\(id)-\($0).\($1.pathExtension)" }
            for image in images {
                let copy = work.appendingPathComponent(image.name)
                copied.append(copy)
                try FileManager.default.copyItem(at: image.from.resolvingSymlinksInPath(), to: copy)
                ConvertApp.markStaged(copy)
            }
            try html.write(to: source, atomically: true, encoding: .utf8)
            ConvertApp.markStaged(source)
        } catch {
            return false
        }
        return await run(source, id: id, to: target, out: out, in: turn)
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

    /// Closes every document with the id in its name, then quits if asked and nothing
    /// else is open.
    private static let tidyHandler = """
        on tidy(theId, quitting)
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    try
                        set docNames to name of every document
                        repeat with i from (count of docNames) to 1 by -1
                            if (item i of docNames as text) contains theId then close document i saving no
                        end repeat
                    end try
                    try
                        if quitting is "quit" and (count of documents) is 0 then quit saving no
                    end try
                end timeout
            end tell
        end tidy
        """

    // Word's `open` returns nothing (setting a variable to it leaves it undefined),
    // so the copy is found by the id in its name, as PowerPoint's is. Variable names
    // must not be Word terms ("saved", "path", "name" are). Whatever happens, `tidy`
    // closes the copy afterwards.
    static let script = tidyHandler + """

        on run argv
            set inFile to POSIX file (item 1 of argv)
            set outPath to item 2 of argv
            set theId to item 6 of argv
            set didSave to false
            set failure to "not open"
            tell application id "\(bundleID)"
                with timeout of 150 seconds
                    try
                        -- The first time, Word asks for access to the folder.
                        if item 4 of argv is "front" then activate
                        open inFile read only true add to recent files false confirm conversions false
                        set theDoc to missing value
                        repeat 30 times
                            set docNames to name of every document
                            repeat with i from 1 to count of docNames
                                if (item i of docNames as text) contains theId then
                                    set theDoc to document i
                                    exit repeat
                                end if
                            end repeat
                            if theDoc is not missing value then exit repeat
                            delay 1
                        end repeat
                        if theDoc is missing value then error "not open"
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
            my tidy(theId, item 5 of argv)
            if didSave then return "ok"
            error failure
        end run
        """

    private static func run(_ source: URL, id: String, to target: ConvertTarget, out: URL, in turn: AppUse.Turn) async -> Bool {
        let result = folder.appendingPathComponent("\(id)-out.\(target.fileExtension)")
        defer { try? FileManager.default.removeItem(at: result) }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let firstTime = !UserDefaults.standard.bool(forKey: workedKey)
        let output = await Osascript.run(script, arguments: [
            source.path, result.path, target == .pdf ? "pdf" : "docx",
            firstTime ? "front" : "back", wasRunning ? "stay" : "quit", id,
        ], deadline: 160)
        guard output == "ok", FileManager.default.fileExists(atPath: result.path) else {
            // Stopped or timed out part-way (Word may be waiting on its access
            // dialog): the copy may still be open, and be saved yet.
            ConvertApp.tidy(handler: tidyHandler, arguments: [id, wasRunning ? "stay" : "quit"], quitting: !wasRunning,
                            removing: [result], in: turn)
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
