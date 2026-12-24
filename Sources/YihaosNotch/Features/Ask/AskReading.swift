import Foundation
import PDFKit

/// Gets a dropped file's words out of it, the way converting it to text would.
enum AskReading {
    /// Documents, one at a time. Not spreadsheets or slides: their words say little
    /// without the layout.
    static func canRead(_ files: [URL]) -> Bool {
        guard files.count == 1, let kind = ConvertCatalog.kind(of: files[0]) else { return false }
        switch kind {
        case .pdf, .markdown: return true
        // A Pages file needs Pages, which is why text may not be on offer. (Text files
        // are text already.)
        case .document:
            let isPages = ConvertCatalog.iWorkExtensions[files[0].pathExtension.lowercased()] != nil
            return !isPages || ConvertCatalog.targets(for: files).contains(.text)
        default: return false
        }
    }

    /// Changes when the file does, so its words are read again.
    struct Stamp: Equatable, Sendable {
        let size: Int?
        let modified: Date?

        init(_ url: URL) {
            var url = url
            url.removeAllCachedResourceValues()
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            size = values?.fileSize
            modified = values?.contentModificationDate
        }
    }

    @concurrent
    static func text(of file: URL, progress: @escaping Converters.Progress) async throws -> FileText {
        let pages: [String]
        if ConvertCatalog.kind(of: file) == .pdf {
            pages = try await TextReading.pages(of: file, progress: progress).pages
        } else {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("ask-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Nothing of the file is left behind.
            defer { try? FileManager.default.removeItem(at: folder) }
            // Without Word: it adds nothing to the words, and may ask for permission.
            let made = try await Converters.convert(file, to: .text, options: .init(useWord: false), into: folder,
                                                    progress: progress)
            pages = [try String(contentsOf: made.url, encoding: .utf8)]
        }
        try Task.checkCancellation()
        let text = FileText(pages: pages)
        guard !text.passages.isEmpty else { throw ConvertError.noText(file.lastPathComponent) }
        return text
    }
}
