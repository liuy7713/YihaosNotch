import Foundation

/// The line of the file closest to an answer, with where it is. It's never called where the
/// answer came from: comparing words can't tell, and it may even say the opposite.
struct ClosestLine: Equatable, Sendable {
    let file: URL
    /// As it's in the file.
    let text: String
    /// Counted from the first page; nil in anything but a PDF.
    let page: Int?
    /// The file has several pages, so the number says something.
    let isNumbered: Bool
    let isFromScan: Bool
    /// That an amount in the answer may have lost its minus.
    let signNote: String?

    static let scanNote = "Read from a scan, so check names and numbers."

    /// "Lease.pdf, page 3".
    var place: String { file.lastPathComponent + (isNumbered ? page.map { ", page \($0)" } ?? "" : "") }

    /// The line and everything worth knowing about it, to paste elsewhere.
    var copyText: String {
        (["The closest line in \(place):", "“\(text)”"] + notes).joined(separator: "\n")
    }

    var notes: [String] { [signNote, isFromScan ? Self.scanNote : nil].compactMap(\.self) }

    /// Where the line is in a page's own text, to mark it: only when that's the one place it
    /// can be.
    ///
    /// A passage isn't always a piece of the page as it stands: `FileText` joins its lines,
    /// makes one word again of one broken by a hyphen, and leaves out bullets and rules. It
    /// never touches the letters and digits. So only those are compared: the passage's own
    /// place always matches, and if there's a second match, or one that differs only in a
    /// hyphen or a minus, it can't be told which is the one.
    static func range(of line: String, in page: String) -> NSRange? {
        let wanted = Letters(line), there = Letters(page)
        // A word or two could be anywhere.
        guard wanted.all.count >= 6, wanted.all.count <= there.all.count else { return nil }
        var found: Int?
        for start in 0...(there.all.count - wanted.all.count)
        where there.all[start] == wanted.all[0] && there.all[start..<start + wanted.all.count].elementsEqual(wanted.all) {
            guard found == nil else { return nil }
            found = start
        }
        guard let found else { return nil }
        // With the marks at either end of it: a "£", a minus, a full stop.
        let first = there.places[found], last = there.places[found + wanted.all.count - 1], scalars = page.unicodeScalars
        let from = extend(scalars[..<first].reversed().prefix(200).map(\.self), by: line.unicodeScalars.prefix { !Letters.isOne($0) }.reversed())
        let to = extend(Array(scalars[scalars.index(after: last)...].prefix(200)), by: line.unicodeScalars.reversed().prefix { !Letters.isOne($0) }.reversed())
        let range = NSRange(scalars.index(first, offsetBy: -from)..<scalars.index(last, offsetBy: 1 + to), in: page)
        return (page as NSString).rangeOfComposedCharacterSequences(for: range)
    }

    /// How many of `next` to take for all of `marks` to be in there, whatever's blank between
    /// them; none if they aren't there.
    private static func extend(_ next: [Unicode.Scalar], by marks: some Sequence<Unicode.Scalar>) -> Int {
        var rest = marks.filter { !$0.properties.isWhitespace }[...], taken = 0
        for (index, scalar) in next.enumerated() {
            if rest.isEmpty { break }
            if scalar == rest.first { rest.removeFirst(); taken = index + 1 } else if !scalar.properties.isWhitespace { return 0 }
        }
        return rest.isEmpty ? taken : 0
    }

    /// Whether what macOS would mark is the line, for it counts characters in its own way.
    static func isLine(_ line: String, _ marked: String?) -> Bool {
        marked.map { Letters($0).all == Letters(line).all } ?? false
    }

    /// The letters and digits of a text, and where each is.
    struct Letters {
        private(set) var all: [Unicode.Scalar] = []
        private(set) var places: [String.Index] = []

        init(_ text: String) {
            for index in text.unicodeScalars.indices where Self.isOne(text.unicodeScalars[index]) {
                all.append(text.unicodeScalars[index])
                places.append(index)
            }
        }

        static func isOne(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: true
            default: false
            }
        }
    }
}
