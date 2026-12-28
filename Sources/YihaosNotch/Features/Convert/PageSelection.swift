import Foundation

/// The pages typed in the box, such as "1, 4-6", in the order they were typed.
struct PageSelection: Equatable, Sendable {
    /// Counted from 1, as they're typed.
    let pages: [Int]

    enum Problem: Error, Equatable {
        /// Nothing typed yet.
        case empty
        /// "4-": the rest is still to come.
        case unfinished
        case notAPage(String)
        case outOfRange(String, last: Int)
        case twice(Int)
        /// Something else was pasted.
        case tooLong
    }

    /// In bytes: every other page of a PDF of 4,000. It's read on the main thread, more than
    /// once as the box is drawn.
    static let longest = 10_000

    /// `last` is how many pages there are. Commas, spaces and Chinese commas come between
    /// pages, and any dash makes a range: "6-4" is 6, 5, 4.
    init(_ text: String, last: Int) throws(Problem) {
        guard text.utf8.count <= Self.longest else { throw .tooLong }
        var plain = "", spaced = false
        // Full-width digits and commas, as a Chinese keyboard types them.
        for character in text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text {
            if character.isWhitespace {
                spaced = true
            } else if "-‐‑‒–—−~".contains(character) {
                // "4 - 6" is one range.
                spaced = false
                plain.append("-")
            } else {
                if spaced, plain.last != "-" { plain.append(" ") }
                spaced = false
                plain.append(",;、､".contains(character) ? "," : character)
            }
        }
        let parts = plain.split { $0 == "," || $0 == " " }.map(String.init)
        guard !parts.isEmpty else { throw .empty }

        var pages: [Int] = []
        var seen: Set<Int> = []
        for (index, part) in parts.enumerated() {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if ends.count == 2, ends[1].isEmpty, index == parts.count - 1, Self.isNumber(ends[0]) {
                _ = try Self.page(ends[0], last: last)
                throw .unfinished
            }
            guard ends.count <= 2, ends.allSatisfy(Self.isNumber) else { throw .notAPage(part) }
            let from = try Self.page(ends[0], last: last)
            let to = try Self.page(ends[ends.count - 1], last: last)
            for page in stride(from: from, through: to, by: from <= to ? 1 : -1) {
                // Nearly always a slip: "1-5, 3".
                guard seen.insert(page).inserted else { throw .twice(page) }
                pages.append(page)
            }
        }
        self.pages = pages
    }

    private static func isNumber(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func page(_ text: String, last: Int) throws(Problem) -> Int {
        // One too long for a number is out of range too.
        guard let page = Int(text), (1...max(last, 1)).contains(page) else { throw .outOfRange(text, last: last) }
        return page
    }

    /// "1, 4-6", however it was typed.
    var text: String {
        var runs: [(from: Int, to: Int)] = []
        for page in pages {
            if let run = runs.last, abs(page - run.to) == 1,
               run.from == run.to || (page > run.to) == (run.to > run.from) {
                runs[runs.count - 1].to = page
            } else {
                runs.append((page, page))
            }
        }
        return runs.map { run in
            switch abs(run.to - run.from) {
            case 0: "\(run.from)"
            case 1: "\(run.from), \(run.to)"
            default: "\(run.from)-\(run.to)"
            }
        }.joined(separator: ", ")
    }

    /// What follows the original's name: "page 3", "pages 1, 4-6", or only how many when
    /// that would make a long name.
    var fileSuffix: String {
        if pages.count == 1 { return "page \(pages[0])" }
        return text.count <= 24 ? "pages \(text)" : "\(pages.count) pages"
    }
}
