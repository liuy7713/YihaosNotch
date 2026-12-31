import Foundation

/// A web page without anything a reader would fetch: pictures, styles, frames and scripts on
/// the web, however they're written. It's taken apart the way a browser does and put together
/// again from what's known to load nothing, so what isn't known here is left out rather than
/// let through. The words stay as they are, and so do links to click, pictures inside the
/// page and paths to files beside it.
struct OfflineHTML {
    static func page(_ html: String) -> String { cleaned(html).html }

    /// Also says whether there was anything that would have loaded.
    private static func cleaned(_ html: String, depth: Int = 0) -> (html: String, hadRemote: Bool) {
        var html = html
        return html.withUTF8 { bytes in
            var page = OfflineHTML(bytes: bytes, depth: depth)
            page.read()
            return (page.out, page.hadRemote)
        }
    }

    private typealias Bytes = Slice<UnsafeBufferPointer<UInt8>>

    private let bytes: UnsafeBufferPointer<UInt8>
    private var at = 0
    private var out = ""
    private var hadRemote = false
    /// Elements that aren't closed again from here on, so that each is only looked for once.
    private var unclosed: Set<String> = []
    /// How many drawings this is inside of.
    private let depth: Int

    private init(bytes: UnsafeBufferPointer<UInt8>, depth: Int) {
        self.bytes = bytes
        self.depth = depth
        out.reserveCapacity(bytes.count)
    }

    // MARK: What's kept

    /// Left out with all that's in them, as far as they're closed again.
    private static let removed: Set<String> = ["iframe", "frame", "object", "embed", "applet"]

    /// Attributes that are only read, never loaded.
    private static let inert: Set<String> = [
        "abbr", "align", "alink", "alt", "axis", "bgcolor", "border", "bordercolor", "cellpadding", "cellspacing", "char",
        "charoff", "charset", "checked", "class", "clear", "color", "cols", "colspan", "compact", "coords", "datetime", "dir",
        "disabled", "face", "headers", "height", "hidden", "hspace", "id", "label", "lang", "language", "link", "maxlength",
        "media", "multiple", "name", "noshade", "nowrap", "open", "placeholder", "readonly", "reversed", "rows", "rowspan",
        "rules", "scope", "selected", "shape", "size", "span", "start", "summary", "text", "title", "type", "valign", "value",
        "vlink", "vspace", "width", "wrap", "xml:lang", "bottommargin", "leftmargin", "marginheight", "marginwidth",
        "rightmargin", "topmargin",
        // Drawings.
        "cx", "cy", "d", "dx", "dy", "font-family", "font-size", "font-weight", "opacity", "points", "r", "rx", "ry",
        "stroke-width", "text-anchor", "transform", "version", "viewbox", "x", "x1", "x2", "y", "y1", "y2",
    ]

    /// Attributes that are loaded, and kept when that's from beside the page or inside it.
    private static let loaded: Set<String> = ["src", "href", "xlink:href", "background"]

    /// Attributes with CSS in them.
    private static let styled: Set<String> = ["style", "fill", "stroke"]

    // MARK: Taking it apart

    private mutating func read() {
        while at < bytes.count {
            let next = position(of: UInt8(ascii: "<"), from: at) ?? bytes.count
            out += text(at..<next)
            at = next
            guard at < bytes.count else { return }
            let first = byte(at + 1), second = byte(at + 2)
            if Self.isLetter(first) {
                at += 1
                readTag()
            } else if first == "/", Self.isLetter(second) {
                at += 2
                let name = readName()
                _ = readAttributes()
                out += "</\(Self.isName(name) ? name : "span")>"
            } else if first == "!" || first == "?" || first == "/" {
                readDeclaration()
            } else {
                // Only a sign. Written so, no reader can take it for a tag.
                out += "&lt;"
                at += 1
            }
        }
    }

    private mutating func readTag() {
        let written = readName(), name = written.lowercased()
        guard let attributes = readAttributes() else { return }
        switch name {
        case "script":
            hadRemote = hadRemote || attributes.contains { $0.name == "src" }
            _ = readContents(of: name)
        case "style":
            let style = CSS(readContents(of: name), depth: depth).cleaned()
            hadRemote = hadRemote || style.hadRemote
            let kept = attributes.filter { $0.name == "type" || $0.name == "media" }.map { " \($0.name)=\"\(quoted($0.value))\"" }
            out += "<style\(kept.joined())>\(style.css)</style>"
        case "link", "base":
            hadRemote = true
        case "meta":
            // One that sends the reader to another page, or sets something else.
            guard !attributes.contains(where: { $0.name == "http-equiv" }) else { return }
            write(written, attributes, inert: ["name", "content", "charset"])
        case _ where Self.removed.contains(name):
            hadRemote = true
            if name != "frame", !unclosed.contains(name) {
                if closing(name, from: at) == nil { unclosed.insert(name) } else { _ = readContents(of: name) }
            }
        default:
            // "<longdesc="x" style="…">" is an element with a strange name, which may have a style.
            write(Self.isName(name) ? written : "span", attributes, inert: Self.inert)
        }
    }

    private mutating func write(_ name: String, _ attributes: [Attribute], inert: Set<String>) {
        var tag = "<\(name)", known: Set<String> = [], lostPicture = false
        let isLink = ["a", "area"].contains(name.lowercased())
        // Only the first of the same name counts.
        for attribute in attributes where known.insert(attribute.name).inserted {
            if inert.contains(attribute.name) || isLink && attribute.name == "href" {
                tag += attribute.hasValue ? " \(attribute.name)=\"\(quoted(attribute.value))\"" : " \(attribute.name)"
            } else if Self.loaded.contains(attribute.name) {
                let value = Value(bytes[attribute.value])
                if Self.isLocal(value.plain, depth: depth) {
                    tag += " \(attribute.name)=\"\(value.escaped)\""
                } else {
                    hadRemote = true
                    lostPicture = lostPicture || attribute.name == "src"
                }
            } else if attribute.name == "srcset" {
                // Several, with commas between them: only plain paths.
                let value = Value(bytes[attribute.value])
                if value.plain.contains(where: { ":\\".contains($0) }) || value.plain.contains("//") {
                    hadRemote = true
                } else {
                    tag += " srcset=\"\(value.escaped)\""
                }
            } else if Self.styled.contains(attribute.name) {
                let style = CSS(Value(bytes[attribute.value]).plain, depth: depth).cleaned()
                hadRemote = hadRemote || style.hadRemote
                tag += " \(attribute.name)=\"\(Value.escape(style.css))\""
            } else if attribute.name.hasPrefix("xmlns") {
                // Only names, which Word goes by to read what it once saved.
                let value = Value(bytes[attribute.value])
                if ["http://www.w3.org/", "http://schemas.microsoft.com/", "urn:schemas-microsoft-com:"].contains(where: value.plain.hasPrefix) {
                    tag += " \(attribute.name)=\"\(value.escaped)\""
                }
            }
        }
        if lostPicture, name.lowercased() == "img" { return }
        out += tag + ">"
    }

    /// A comment (which Word may read as part of the page), the kind of document, or
    /// something else that isn't a tag.
    private mutating func readDeclaration() {
        if byte(at + 1) == "!", byte(at + 2) == "-", byte(at + 3) == "-" {
            // "<!-->" is all of one.
            var end = at + 4
            if byte(end) == ">" { at = end + 1; return }
            if byte(end) == "-", byte(end + 1) == ">" { at = end + 2; return }
            while let dash = position(of: UInt8(ascii: "-"), from: end) {
                if byte(dash + 1) == "-", byte(dash + 2) == ">" { at = dash + 3; return }
                if byte(dash + 1) == "-", byte(dash + 2) == "!", byte(dash + 3) == ">" { at = dash + 4; return }
                end = dash + 1
            }
            at = bytes.count
            return
        }
        let end = position(of: UInt8(ascii: ">"), from: at) ?? bytes.count
        let declaration = text(at..<end)
        at = min(end + 1, bytes.count)
        guard declaration.lowercased().hasPrefix("<!doctype") else { return }
        // How tables and fonts are laid out goes by it, down to the address in it.
        let isKnown = !declaration.dropFirst().contains { "<[&".contains($0) }
            && !declaration.replacing("http://www.w3.org/", with: "").contains(":")
        if !isKnown { hadRemote = true }
        out += isKnown ? declaration + ">" : "<!DOCTYPE html>"
    }

    /// Up to where `name` is closed, or to the end.
    private mutating func readContents(of name: String) -> String {
        let end = closing(name, from: at) ?? bytes.count
        defer {
            at = end
            if end < bytes.count {
                at += 2 + name.utf8.count
                _ = readAttributes()
            }
        }
        return text(at..<end)
    }

    private func closing(_ name: String, from start: Int) -> Int? {
        let name = Array(name.utf8)
        var start = start
        while let next = position(of: UInt8(ascii: "<"), from: start) {
            start = next + 1
            guard byte(next + 1) == "/", next + 2 + name.count <= bytes.count,
                  name.indices.allSatisfy({ bytes[next + 2 + $0] | 0x20 == name[$0] }) else { continue }
            let after = byte(next + 2 + name.count)
            if after == nil || after == ">" || after == "/" || Self.isSpace(after) { return next }
        }
        return nil
    }

    // MARK: Tags

    private struct Attribute {
        var name: String
        var value: Range<Int>
        var hasValue: Bool
    }

    private mutating func readName() -> String {
        let start = at
        while let next = byte(at), !Self.isSpace(next), next != "/", next != ">" { at += 1 }
        return text(start..<at)
    }

    /// Up to the end of the tag; nil when the page ends first, and the tag isn't one.
    private mutating func readAttributes() -> [Attribute]? {
        var attributes: [Attribute] = []
        while true {
            while let next = byte(at), Self.isSpace(next) || next == "/" { at += 1 }
            guard let first = byte(at) else { return nil }
            if first == ">" { at += 1; return attributes }
            let start = at
            at += 1
            while let next = byte(at), !Self.isSpace(next), next != "/", next != ">", next != "=" { at += 1 }
            let name = text(start..<at).lowercased()
            while Self.isSpace(byte(at)) { at += 1 }
            guard byte(at) == "=" else {
                attributes.append(Attribute(name: name, value: at..<at, hasValue: false))
                continue
            }
            at += 1
            while Self.isSpace(byte(at)) { at += 1 }
            let value: Range<Int>
            if let quote = byte(at), quote == "\"" || quote == "'" {
                guard let end = position(of: quote, from: at + 1) else { at = bytes.count; return nil }
                value = at + 1..<end
                at = end + 1
            } else {
                let start = at
                while let next = byte(at), !Self.isSpace(next), next != ">" { at += 1 }
                value = start..<at
            }
            attributes.append(Attribute(name: name, value: value, hasValue: true))
        }
    }

    /// As it's written, but unable to end the attribute or start a tag.
    private func quoted(_ value: Range<Int>) -> String {
        guard bytes[value].contains(where: { $0 == "\"" || $0 == "<" || $0 == ">" }) else { return text(value) }
        return text(value).replacing("\"", with: "&quot;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    private func byte(_ index: Int) -> UInt8? { index < bytes.count ? bytes[index] : nil }
    private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
    private func position(of byte: UInt8, from start: Int) -> Int? {
        start < bytes.count ? bytes[start...].firstIndex(of: byte) : nil
    }

    private static func isLetter(_ byte: UInt8?) -> Bool { byte.map { (0x61...0x7A).contains($0 | 0x20) } ?? false }
    private static func isSpace(_ byte: UInt8?) -> Bool { byte.map { [0x20, 0x0A, 0x0D, 0x09, 0x0C].contains($0) } ?? false }
    private static func isName(_ name: String) -> Bool {
        name.utf8.allSatisfy { isLetter($0) || (0x30...0x39).contains($0) || $0 == "-" || $0 == ":" || $0 == "_" }
    }

    // MARK: Addresses

    /// Whether an address is of something beside the page or inside it.
    static func isLocal(_ address: String, depth: Int = 0) -> Bool {
        // Readers pass over spaces and line breaks, some even within "http".
        let start = String(String.UnicodeScalarView(address.unicodeScalars.lazy.filter { $0.value > 0x20 && $0.value != 0x7F }.prefix(64))).lowercased()
        func isSlash(_ character: Character?) -> Bool { character == "/" || character == "\\" }
        if isSlash(start.first), isSlash(start.dropFirst().first) { return false }
        guard let colon = start.firstIndex(of: ":"), start[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
        else { return true }
        let rest = start[start.index(after: colon)...]
        switch start[..<colon] {
        case "file":
            // With a name after two slashes, or four slashes, it's on another computer.
            let path = rest.hasPrefix("//localhost/") ? rest.dropFirst(11) : rest.hasPrefix("//") ? rest.dropFirst(2) : rest
            return path.first == "/" && !isSlash(path.dropFirst().first)
        case "data": return rest.hasPrefix("image/svg") ? isLocal(drawing: address, depth: depth) : !rest.prefix(24).contains("ml")
        default: return false
        }
    }

    /// Nobody draws deeper than this.
    private static let deepest = 3

    /// A drawing written into an address may have pictures of its own.
    private static func isLocal(drawing address: String, depth: Int) -> Bool {
        guard depth < deepest else { return false }
        guard let comma = address.firstIndex(of: ",") else { return true }
        let contents = String(address[address.index(after: comma)...])
        let text = address[..<comma].lowercased().contains("base64")
            ? Data(base64Encoded: contents.removingPercentEncoding ?? contents, options: .ignoreUnknownCharacters).map { String(decoding: $0, as: UTF8.self) }
            : contents.removingPercentEncoding
        guard let text, !text.lowercased().contains("<!entity") else { return false }
        return !cleaned(text, depth: depth + 1).hadRemote
    }

    /// An attribute's value, both as a reader understands it and written so that every reader
    /// understands the same.
    private struct Value {
        private(set) var plain = ""
        private(set) var escaped = ""

        init(_ bytes: Bytes) {
            let text = String(decoding: bytes, as: UTF8.self)
            guard text.utf8.contains(UInt8(ascii: "&")) else {
                (plain, escaped) = (text, Self.escape(text))
                return
            }
            var rest = text[...]
            while let start = rest.firstIndex(of: "&") {
                add(rest[..<start])
                rest = rest[start...]
                if let match = rest.prefixMatch(of: /&#(?:[xX]([0-9a-fA-F]+)|([0-9]+));?/) {
                    let number = match.output.1.flatMap { UInt32($0, radix: 16) } ?? match.output.2.flatMap { UInt32($0) }
                    add(number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "\u{FFFD}")
                    rest = rest[match.range.upperBound...]
                } else if let match = rest.prefixMatch(of: /&([A-Za-z][A-Za-z0-9]*);/) {
                    if let known = Self.names[String(match.output.1)] {
                        add(known)
                    } else {
                        // Of the others, none is a letter or a sign that addresses are made of.
                        plain += match.output.0
                        escaped += match.output.0
                    }
                    rest = rest[match.range.upperBound...]
                } else {
                    add("&")
                    rest = rest.dropFirst()
                }
            }
            add(rest)
        }

        private mutating func add(_ text: some StringProtocol) {
            plain += text
            escaped += Self.escape(String(text))
        }

        static func escape(_ text: String) -> String {
            guard text.utf8.contains(where: { $0 == "&" || $0 == "\"" || $0 == "<" || $0 == ">" }) else { return text }
            return MarkdownHTML.escape(text)
        }

        /// All the names for characters that a plain keyboard has.
        private static let names: [String: String] = [
            "amp": "&", "AMP": "&", "lt": "<", "LT": "<", "gt": ">", "GT": ">", "quot": "\"", "QUOT": "\"", "apos": "'",
            "colon": ":", "sol": "/", "bsol": "\\", "period": ".", "num": "#", "quest": "?", "percnt": "%", "commat": "@",
            "Tab": "\t", "NewLine": "\n", "lpar": "(", "rpar": ")", "comma": ",", "semi": ";", "equals": "=", "plus": "+",
            "lowbar": "_", "UnderBar": "_", "excl": "!", "dollar": "$", "ast": "*", "midast": "*", "grave": "`",
            "DiacriticalGrave": "`", "Hat": "^", "lbrace": "{", "lcub": "{", "rbrace": "}", "rcub": "}", "lbrack": "[",
            "lsqb": "[", "rbrack": "]", "rsqb": "]", "verbar": "|", "vert": "|", "VerticalLine": "|", "fjlig": "fj",
        ]
    }

    // MARK: Styles

    /// A stylesheet without imports or addresses on the web.
    private struct CSS {
        private let bytes: [UInt8]
        private var at = 0
        private var out: [UInt8] = []
        private var hadRemote = false
        private let depth: Int

        init(_ css: String, depth: Int) { (bytes, self.depth) = (Array(css.utf8), depth) }

        func cleaned() -> (css: String, hadRemote: Bool) {
            var copy = self
            copy.read()
            return (String(decoding: copy.out, as: UTF8.self), copy.hadRemote)
        }

        private mutating func read() {
            while let next = byte(at) {
                let start = at
                switch next {
                case "/" where byte(at + 1) == "*":
                    skipComment()
                    // Something has to stay: "u/**/rl(" isn't "url(".
                    out += Array("/**/".utf8)
                case "\"", "'":
                    // Such as those in image-set().
                    let string = readString()
                    if OfflineHTML.isLocal(string, depth: depth), !string.contains("//") {
                        out += bytes[start..<at]
                    } else {
                        hadRemote = true
                        out += [next, next]
                    }
                case "@":
                    at += 1
                    if ["import", "namespace"].contains(readWord()) {
                        hadRemote = true
                        skipRule()
                    } else {
                        out += bytes[start..<at]
                    }
                // The signs of a comment, which old pages put round their styles.
                case "<" where bytes[at...].starts(with: "<!--".utf8): at += 4
                case "-" where bytes[at...].starts(with: "-->".utf8): at += 3
                case _ where Self.isWord(next):
                    let word = readWord()
                    if ["url", "src"].contains(word), byte(at) == "(" {
                        at += 1
                        if OfflineHTML.isLocal(readAddress(), depth: depth) { out += bytes[start..<at] } else { hadRemote = true }
                    } else {
                        out += bytes[start..<at]
                    }
                // Never needed, and could be taken for a tag.
                case "<": at += 1
                default:
                    out.append(next)
                    at += 1
                }
            }
        }

        private mutating func skipComment() {
            at += 2
            while at < bytes.count, !(bytes[at] == "*" && byte(at + 1) == "/") { at += 1 }
            at = min(at + 2, bytes.count)
        }

        /// To its semicolon, or past the braces that end it otherwise.
        private mutating func skipRule() {
            var depth = 0
            while let next = byte(at) {
                switch next {
                case "\"", "'": _ = readString(); continue
                case "/" where byte(at + 1) == "*": skipComment(); continue
                case "\\": at += 1
                case "(", "[", "{": depth += 1
                case ")", "]": depth -= 1
                case "}":
                    depth -= 1
                    if depth <= 0 { at += 1; return }
                case ";" where depth <= 0: at += 1; return
                default: break
                }
                at += 1
            }
            at = min(at, bytes.count)
        }

        private mutating func readString() -> String {
            let quote = bytes[at]
            var string: [UInt8] = []
            at += 1
            while let next = byte(at), next != quote {
                // It has to end on its line.
                if next == "\n" || next == "\r" { return String(decoding: string, as: UTF8.self) }
                if next == "\\" { readEscape(into: &string) } else { string.append(next); at += 1 }
            }
            at = min(at + 1, bytes.count)
            return String(decoding: string, as: UTF8.self)
        }

        private mutating func readWord() -> String {
            var word: [UInt8] = []
            while let next = byte(at), Self.isWord(next) {
                if next == "\\" { readEscape(into: &word) } else { word.append(next); at += 1 }
            }
            return String(decoding: word, as: UTF8.self).lowercased()
        }

        /// What's in the brackets, and past them.
        private mutating func readAddress() -> String {
            while let next = byte(at), OfflineHTML.isSpace(next) { at += 1 }
            var address: [UInt8] = []
            if let quote = byte(at), quote == "\"" || quote == "'" { address = Array(readString().utf8) }
            while let next = byte(at), next != ")" {
                if next == "\\" { readEscape(into: &address) } else { address.append(next); at += 1 }
            }
            at = min(at + 1, bytes.count)
            return String(decoding: address, as: UTF8.self)
        }

        /// "\68" is an "h", and so is "\h".
        private mutating func readEscape(into text: inout [UInt8]) {
            at += 1
            var number: UInt32 = 0, digits = 0
            while digits < 6, let next = byte(at), let digit = Character(Unicode.Scalar(next)).hexDigitValue {
                number = number * 16 + UInt32(digit)
                digits += 1
                at += 1
            }
            if digits > 0 {
                if OfflineHTML.isSpace(byte(at)) { at += 1 }
                text += Array(String(Character(Unicode.Scalar(number) ?? "\u{FFFD}")).utf8)
            } else if let next = byte(at) {
                // A line that goes on below.
                if next != "\n" { text.append(next) }
                at += 1
            }
        }

        private func byte(_ index: Int) -> UInt8? { index < bytes.count ? bytes[index] : nil }
        private static func isWord(_ byte: UInt8) -> Bool {
            OfflineHTML.isLetter(byte) || (0x30...0x39).contains(byte) || byte == "-" || byte == "_" || byte == "\\" || byte >= 0x80
        }
    }
}

/// Comparing a byte with "<", as it's written.
private func == (byte: UInt8?, character: Unicode.Scalar) -> Bool { byte.map { $0 == UInt8(ascii: character) } ?? false }
private func != (byte: UInt8?, character: Unicode.Scalar) -> Bool { !(byte == character) }
private func ~= (character: Unicode.Scalar, byte: UInt8) -> Bool { byte == character }
