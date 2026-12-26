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

    /// Refuses a file that's over the limit for its kind, from its size alone: on a slow disk
    /// it would take long to read to the end first, only to say so.
    @concurrent
    static func checkSize(of file: URL) async throws {
        switch ConvertCatalog.kind(of: file) {
        case .markdown: break
        // As converting does. (Pages files, and what Pages reads, have no limit.)
        case .document where !Documents.isZipped(file)
            && ConvertCatalog.app(for: file, to: .text, useWord: false) == nil: break
        default: return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > TextSystem.sizeLimit { throw ConvertError.tooLarge(file.lastPathComponent) }
    }

    @concurrent
    static func text(of file: URL, progress: @escaping Converters.Progress) async throws -> FileText {
        let pages: [String]
        var scanned: Set<Int> = []
        if ConvertCatalog.kind(of: file) == .pdf {
            let read = try await TextReading.pages(of: file, progress: progress)
            pages = read.pages
            scanned = read.scanned
        } else if ConvertCatalog.kind(of: file) == .markdown {
            // Not through HTML, as converting does: macOS reads that on the main thread,
            // which on a busy Mac can hold up the notch for ten seconds, and then fail.
            let text = try TextDecoding.text(from: try contents(of: file), named: file.lastPathComponent,
                                             saved: TextDecoding.savedEncoding(of: file))
            pages = [MarkdownHTML.words(text)]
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
        let text = FileText(pages: pages, scanned: scanned)
        guard !text.passages.isEmpty else { throw ConvertError.noText(file.lastPathComponent) }
        return text
    }

    /// What's in a file, unless it's over the limit. Never reads further than that, even in
    /// one that grows or doesn't say how big it is.
    static func contents(of file: URL, limit: Int = TextSystem.sizeLimit) throws -> Data {
        let name = file.lastPathComponent
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size <= limit else { throw ConvertError.tooLarge(name) }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw ConvertError.unreadable(name) }
        defer { try? handle.close() }
        var data = Data()
        while true {
            let next: Data?
            do { next = try handle.read(upToCount: min(1 << 20, limit + 1 - data.count)) } catch { throw ConvertError.unreadable(name) }
            guard let next, !next.isEmpty else { return data }
            data.append(next)
            guard data.count <= limit else { throw ConvertError.tooLarge(name) }
            try Task.checkCancellation()
        }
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
