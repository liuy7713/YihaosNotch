import Foundation

/// Markdown to HTML with Foundation's own parser (GitHub-flavoured: tables,
/// strikethrough, task lists), so no Markdown library ships with the app. The parser
/// marks each run of text with the blocks it sits in, innermost first; this rebuilds
/// the nesting from those.
enum MarkdownHTML {
    /// A complete page with a plain, readable style. `remoteImages` false replaces
    /// images on the web with their description, so converting fetches nothing, and
    /// does the same for pictures on this Mac outside `base` (the document's folder):
    /// a PDF or Word file made from it carries only the pictures that belong to it.
    static func document(_ markdown: String, title: String, base: URL?, remoteImages: Bool = true) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>
        body { font: 11pt -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif; line-height: 1.5; color: #1d1d1f; max-width: 46em; margin: 2em auto; padding: 0 1em; }
        h1, h2, h3, h4 { line-height: 1.25; margin: 1.2em 0 0.5em; }
        h1 { font-size: 22pt; } h2 { font-size: 17pt; } h3 { font-size: 14pt; }
        code { font: 10pt Menlo, Consolas, monospace; background: #f2f2f4; padding: 0 3px; }
        pre { background: #f2f2f4; padding: 10px 12px; }
        pre code { background: none; padding: 0; }
        blockquote { margin-left: 0; padding-left: 1em; border-left: 3px solid #d2d2d7; color: #555; }
        table { border-collapse: collapse; }
        th, td { border: 1px solid #d2d2d7; padding: 4px 10px; }
        th { background: #f5f5f7; }
        img { max-width: 100%; }
        </style></head>
        <body>
        \(body(markdown, base: base, remoteImages: remoteImages))
        </body></html>
        """
    }

    static func body(_ markdown: String, base: URL?, remoteImages: Bool = true) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options, baseURL: base) else {
            return "<pre>\(escape(markdown))</pre>"
        }
        var html = ""
        /// Blocks currently open, outermost first, with the tag that closes each.
        var open: [(block: PresentationIntent.IntentType, close: String)] = []

        for run in parsed.runs {
            // Nobody quotes a quote this deep, and macOS's reader of web pages would take very long.
            let path = Array((run.presentationIntent?.components ?? []).reversed().prefix(50))
            var shared = 0
            while shared < open.count, shared < path.count, open[shared].block.identity == path[shared].identity {
                shared += 1
            }
            for entry in open[shared...].reversed() { html += entry.close }
            open.removeSubrange(shared...)
            for index in path.indices.dropFirst(shared) {
                let tags = tags(for: path[index], in: path[..<index], first: path[(index + 1)...].first)
                html += tags.open
                open.append((path[index], tags.close))
            }
            let text = String(parsed[run.range].characters)
            let innermost = open.last?.block.kind
            if case .codeBlock? = innermost {
                html += escape(text)
            } else if case .thematicBreak? = innermost {
                continue
            } else {
                html += inline(text, run: run, base: base, remoteImages: remoteImages)
            }
        }
        for entry in open.reversed() { html += entry.close }
        return html
    }

    /// Only the words, a line for each paragraph, list item and table row. What's crossed
    /// out still says so: "~~£900~~ £750".
    static func words(_ markdown: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return markdown }
        var words = ""
        var row: Int?, cell: Int?, block: Int?
        var isCrossedOut = false
        for run in parsed.runs {
            let path = run.presentationIntent?.components ?? []
            // Innermost first: a table's cell, its row, and the table.
            let isCell = path.first.map { if case .tableCell = $0.kind { true } else { false } } ?? false
            let line = isCell ? path.dropFirst().first?.identity : path.first?.identity
            if case .thematicBreak? = path.first?.kind { continue }
            let intent = run.inlinePresentationIntent ?? []
            let isSamePlace = isCell ? path.first?.identity == cell : line == block
            if isCrossedOut, !isSamePlace || !intent.contains(.strikethrough) {
                words += "~~"
                isCrossedOut = false
            }
            if isCell, line == row {
                if path.first?.identity != cell { words += " | " }
            } else if !words.isEmpty, isCell || line != block {
                words += "\n"
            }
            (row, cell, block) = isCell ? (line, path.first?.identity, nil) : (nil, nil, line)
            if !isCrossedOut, intent.contains(.strikethrough) {
                words += "~~"
                isCrossedOut = true
            }
            let text = String(parsed[run.range].characters)
            // HTML in it: what's between the tags.
            let isHTML = !intent.isDisjoint(with: [.inlineHTML, .blockHTML])
            words += isHTML ? text.replacing(/<\/?(?:del|s|strike)(?:\s[^>]*)?>/.ignoresCase(), with: "~~").replacing(/<[^>]*>/, with: "") : text
        }
        return isCrossedOut ? words + "~~" : words
    }

    private static func inline(_ text: String, run: AttributedString.Runs.Run, base: URL?,
                               remoteImages: Bool) -> String {
        if let image = run.imageURL {
            let allowed = image.isFileURL ? remoteImages || base.map { isInside(image, folder: $0) } == true
                : remoteImages
            if allowed {
                return "<img src=\"\(escape(image.absoluteString))\" alt=\"\(escape(text))\">"
            }
            return escape(text)
        }
        let intent = run.inlinePresentationIntent ?? []
        if intent.contains(.lineBreak) { return "<br>\n" }
        if intent.contains(.softBreak) { return "\n" }
        // The one bit of HTML that's common in notes. The rest stays as it's written.
        if intent.contains(.inlineHTML), text.wholeMatch(of: /<br\s*\/?>/.ignoresCase()) != nil { return "<br>" }
        var html = escape(text)
        if intent.contains(.code) { html = "<code>\(html)</code>" }
        if intent.contains(.emphasized) { html = "<em>\(html)</em>" }
        if intent.contains(.stronglyEmphasized) { html = "<strong>\(html)</strong>" }
        if intent.contains(.strikethrough) { html = "<del>\(html)</del>" }
        if let link = run.link, !["javascript", "vbscript", "data"].contains(link.scheme?.lowercased()) { html = "<a href=\"\(escape(link.absoluteString))\">\(html)</a>" }
        return html
    }

    /// Opening and closing tags for `block`, given the blocks around it (outermost
    /// first): a table cell needs its row (header or not) and its table (alignment). `first` is
    /// what's first in it: a list carries on from the number its first item has.
    private static func tags(for block: PresentationIntent.IntentType,
                             in outer: ArraySlice<PresentationIntent.IntentType>,
                             first: PresentationIntent.IntentType?) -> (open: String, close: String) {
        switch block.kind {
        case .paragraph: return ("<p>", "</p>\n")
        case .header(let level):
            let level = min(max(level, 1), 6)
            return ("<h\(level)>", "</h\(level)>\n")
        case .orderedList:
            if case .listItem(let number)? = first?.kind, number != 1 { return ("<ol start=\"\(number)\">\n", "</ol>\n") }
            return ("<ol>\n", "</ol>\n")
        case .unorderedList: return ("<ul>\n", "</ul>\n")
        case .listItem: return ("<li>", "</li>\n")
        case .codeBlock(let language):
            let open = language.map { "<pre><code class=\"language-\(escape($0))\">" } ?? "<pre><code>"
            return (open, "</code></pre>\n")
        case .blockQuote: return ("<blockquote>\n", "</blockquote>\n")
        case .thematicBreak: return ("<hr>\n", "")
        case .table: return ("<table>\n", "</table>\n")
        case .tableHeaderRow, .tableRow: return ("<tr>", "</tr>\n")
        case .tableCell(let column):
            let isHeader = outer.last.map { if case .tableHeaderRow = $0.kind { true } else { false } } ?? false
            let tag = isHeader ? "th" : "td"
            var style = ""
            if let table = outer.dropLast().last, case .table(let columns) = table.kind, columns.indices.contains(column) {
                switch columns[column].alignment {
                case .center: style = " style=\"text-align: center\""
                case .right: style = " style=\"text-align: right\""
                default: break
                }
            }
            return ("<\(tag)\(style)>", "</\(tag)>")
        @unknown default: return ("", "")
        }
    }

    /// Whether `url` is in `folder` or below it once symbolic links are followed, so a
    /// link inside the folder to a picture elsewhere doesn't count.
    static func isInside(_ url: URL, folder: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        var folderPath = folder.standardizedFileURL.resolvingSymlinksInPath().path
        if !folderPath.hasSuffix("/") { folderPath += "/" }
        return path.hasPrefix(folderPath)
    }

    /// Undoes `escape`, for reading back an attribute this wrote ("R&amp;D.png" is
    /// "R&D.png"). The ampersand goes last, so "&amp;lt;" stays "&lt;".
    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }

    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }
}
