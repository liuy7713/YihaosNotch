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
    /// can be. Spaces and line breaks aren't the same in both.
    static func range(of line: String, in page: String) -> NSRange? {
        func dense(_ text: String) -> [(Character, String.Index)] {
            text.indices.compactMap { text[$0].isWhitespace ? nil : (text[$0], $0) }
        }
        let wanted = dense(line).map(\.0), there = dense(page)
        // A word or two could be anywhere.
        guard wanted.count >= 6, wanted.count <= there.count else { return nil }
        var found: Int?
        for start in 0...(there.count - wanted.count)
        where there[start].0 == wanted[0] && wanted.indices.allSatisfy({ there[start + $0].0 == wanted[$0] }) {
            guard found == nil else { return nil }
            found = start
        }
        guard let found else { return nil }
        let end = page.index(after: there[found + wanted.count - 1].1)
        return NSRange(there[found].1..<end, in: page)
    }
}
