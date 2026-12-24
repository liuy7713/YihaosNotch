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

    @concurrent
    static func text(of file: URL, progress: @escaping Converters.Progress) async throws -> FileText {
        let pages: [String]
        var isFromScan = false
        if ConvertCatalog.kind(of: file) == .pdf {
            let read = try await TextReading.pages(of: file, progress: progress)
            pages = read.pages
            isFromScan = read.scanned > 0
        } else if ConvertCatalog.kind(of: file) == .markdown {
            // Not through HTML, as converting does: macOS reads that on the main thread,
            // which on a busy Mac can hold up the notch for ten seconds, and then fail.
            guard let data = try? Data(contentsOf: file) else { throw ConvertError.unreadable(file.lastPathComponent) }
            guard data.count <= TextSystem.sizeLimit else { throw ConvertError.tooLarge(file.lastPathComponent) }
            pages = [MarkdownHTML.words(String(decoding: data, as: UTF8.self))]
        } else {
            let folder = try AskLeftovers.makeFolder()
            // Nothing of the file is left behind.
            defer { try? FileManager.default.removeItem(at: folder) }
            // Without Word: it adds nothing to the words, and may ask for permission.
            let made = try await Converters.convert(file, to: .text, options: .init(useWord: false), into: folder,
                                                    progress: progress)
            pages = [try String(contentsOf: made.url, encoding: .utf8)]
        }
        try Task.checkCancellation()
        let text = FileText(pages: pages, isFromScan: isFromScan)
        guard !text.passages.isEmpty else { throw ConvertError.noText(file.lastPathComponent) }
        return text
    }
}

/// The folders a document's text passes through. Each goes as soon as it's been read; if the
/// app was killed first, at the next launch.
enum AskLeftovers {
    private static let prefix = "YihaosNotch-ask-"

    /// Named after this process, so that another copy of the app can tell it's in use.
    static func makeFolder(in parent: URL = FileManager.default.temporaryDirectory, process: Int32 = getpid()) throws -> URL {
        let folder = parent.appendingPathComponent("\(prefix)\(process)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Removes those of copies that aren't running any more.
    @concurrent
    static func sweep(_ parent: URL = FileManager.default.temporaryDirectory) async {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            guard let process = Int32(name.dropFirst(prefix.count).prefix { $0 != "-" }), process > 0,
                  process != getpid(), kill(process, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }
}
