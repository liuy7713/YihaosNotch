import Foundation

/// Tells a whole file from one that lost parts on the way to a full disk. PDFKit, its
/// filters, printing and ImageIO's HEIC all say they succeeded then, and PDFKit even opens
/// what's left as a PDF with every page, some of them blank.
enum WholeFile {
    /// Throws, and removes the file, unless all of the PDF that macOS just wrote is there.
    static func checkPDF(_ url: URL, named name: String) throws {
        guard !isWholePDF(url) else { return }
        // Asked before the file goes, which makes room again.
        let error = failure(in: url.deletingLastPathComponent(), named: name)
        try? FileManager.default.removeItem(at: url)
        throw error
    }

    /// Why a file couldn't be written into `folder`: there's hardly any room, or something else.
    static func failure(in folder: URL, named name: String) -> ConvertError {
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        return free.map { Int64($0) < Staging.headroom } == true ? .noSpace(name) : .failed(name)
    }

    /// A PDF ends by saying how many bytes before its table of contents there are. Whatever
    /// was lost on the way moves the table forward, or takes the ending with it.
    ///
    /// Only for a PDF that macOS has just written, to notice a full disk. It doesn't look into
    /// the table or the pages, so it says nothing about a file from anywhere else.
    static func isWholePDF(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), size > 0 else { return false }
        func read(at offset: UInt64, _ count: Int) -> Data? {
            guard (try? file.seek(toOffset: offset)) != nil else { return nil }
            return try? file.read(upToCount: count)
        }
        guard let end = read(at: size > 1024 ? size - 1024 : 0, 1024),
              let mark = end.range(of: Data("startxref".utf8), options: .backwards) else { return false }
        let words = String(decoding: end[mark.upperBound...], as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, words[1].hasPrefix("%%EOF"), let table = UInt64(words[0]), table < size,
              let start = read(at: table, 32).map({ String(decoding: $0, as: UTF8.self) }) else { return false }
        // The table itself, or an object with it inside ("12 0 obj").
        return start.hasPrefix("xref") || start.prefixMatch(of: /\d+\s+\d+\s+obj/) != nil
    }
}
