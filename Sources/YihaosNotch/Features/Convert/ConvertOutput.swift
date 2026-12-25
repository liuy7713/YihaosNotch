import Foundation

/// What a conversion saved, for as long as it's offered: right after it, and as the last
/// conversion in the tray for a while. Only where the files are and which files they were;
/// never their contents.
struct ConvertOutput: Equatable, Identifiable, Sendable {
    let id = UUID()
    /// In the order they were converted, or the one folder holding a big batch.
    let urls: [URL]
    /// Which files they were as they landed.
    let known: [URL: FileIdentity]
    /// The same with a folder's contents.
    let records: [SavedOutput]
    /// How many files were made: more than `urls` when they're in a folder.
    let count: Int
    /// A big batch, saved as one folder.
    let isBatch: Bool
    let isFolder: Bool
    let report: ConvertReport
    /// Where they went: "to Downloads", "next to the original", "to 2 folders".
    let place: String
    let size: Int64
    /// What the originals took up.
    let sizeBefore: Int64
    /// When it was first in front of the user.
    var seen: Date?
    /// What has happened to them since, as far as it's been looked at.
    var changes = Changes()

    struct Changes: Equatable, Sendable {
        var gone: [URL] = []
        var replaced: [URL] = []
        var unreachable: [URL] = []
        /// How many of a folder's files aren't in it any more.
        var missingInside = 0

        var isEmpty: Bool { self == Changes() }
    }

    init(_ outcome: ConvertService.Outcome, target: ConvertTarget) {
        urls = outcome.made
        known = outcome.known
        records = outcome.saved
        count = outcome.converted
        isBatch = outcome.batch
        isFolder = outcome.batch || (outcome.made.count == 1 && outcome.madeFolders == 1)
        place = ConvertService.savedDescription(of: outcome.made, from: outcome.sources)
        report = ConvertReport(outcome, target: target, place: place)
        size = outcome.bytesAfter
        sizeBefore = outcome.bytesBefore
    }

    /// "To Downloads · 1.2 MB (was 3.4 MB)", under the title.
    var line: String {
        let after = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let before = ByteCountFormatter.string(fromByteCount: sizeBefore, countStyle: .file)
        let sizes = "\(after) (was \(before))"
        if isBatch, let folder = urls.first {
            return "\(place.capitalizedFirst), in “\(folder.lastPathComponent)” · \(sizes)"
        }
        // Already in the title.
        return report.title.hasSuffix(place) ? sizes : "\(place.capitalizedFirst) · \(sizes)"
    }

    /// Never one that was put in a result's place.
    var available: [URL] {
        let lost = Set(changes.gone + changes.replaced + changes.unreachable)
        return urls.filter { !lost.contains($0) }
    }

    /// Says what a drag takes; nil when there's nothing left to.
    var dragLabel: String? {
        let left = available
        if left.isEmpty { return nil }
        if left.count < urls.count { return left.count == 1 ? "Drag the other one" : "Drag the other \(left.count)" }
        if left.count > 1 { return "Drag all \(left.count)" }
        if isFolder { return "Drag folder" }
        return left[0].pathExtension.lowercased() == "pdf" ? "Drag PDF" : "Drag it anywhere"
    }

    /// What has happened to them, said before a drag takes fewer.
    var changesText: String? {
        func lines(_ urls: [URL], _ one: String, _ many: String) -> [String] {
            guard let first = urls.first else { return [] }
            return [urls.count == 1 ? "\(first.lastPathComponent) \(one)" : "\(urls.count) of them \(many)"]
        }
        var said = lines(changes.gone, "has moved or gone since it was saved.", "have moved or gone since they were saved.")
        said += lines(changes.replaced, "was replaced by another file since, so it's left out.",
                      "were replaced by other files since, so they're left out.")
        said += lines(changes.unreachable, "can't be reached right now.", "can't be reached right now.")
        if changes.missingInside > 0 {
            said.append(changes.missingInside == 1 ? "A file has moved out of the folder since."
                : "\(changes.missingInside) files have moved out of the folder since.")
        }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// Looks at them on disk. Off the main thread: a disconnected server can take a long time.
    @concurrent
    static func look(at output: ConvertOutput) async -> Changes {
        var changes = Changes()
        for url in output.urls {
            switch FileIdentity.lookup(url) {
            case .gone: changes.gone.append(url)
            case .unreachable: changes.unreachable.append(url)
            case .found(let now):
                // One that couldn't be looked at as it landed can't be told from another.
                guard let was = output.known[url], !was.isReplaced(by: now) else {
                    changes.replaced.append(url)
                    continue
                }
                guard let contents = output.records.first(where: { $0.url == url })?.contents else { continue }
                changes.missingInside += contents.values.filter { FileIdentity.lookup($0.url) == .gone }.count
            }
        }
        return changes
    }
}
