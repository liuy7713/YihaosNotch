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
        /// What's different in the folders that are still there.
        var inside: [URL: SavedOutput.Differences] = [:]

        /// How many of the folders' files aren't in them any more.
        var missingInside: Int { inside.values.reduce(0) { $0 + $1.missing.count } }
        /// Folders with something in them that wasn't made here, or that may have.
        func isMixed(_ url: URL) -> Bool { inside[url]?.hasOthers == true }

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

    /// Still there, and still what was made.
    var there: [URL] {
        let lost = Set(changes.gone + changes.replaced + changes.unreachable)
        return urls.filter { !lost.contains($0) }
    }

    /// To look at in Finder. When none of them is left, what's in their place, as that may be
    /// one the user has edited: it's only pointed at, and `changesText` says what it is.
    var toShow: [URL] { there.isEmpty ? changes.replaced : there }

    /// To hand to another app: not a folder that would take someone else's files with it.
    var available: [URL] { there.filter { !changes.isMixed($0) } }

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
        // "Left out" is of a drag that still takes others.
        let isUnsure = { (url: URL) in known[url] == nil }
        said += lines(changes.replaced.filter(isUnsure),
                      "may have been replaced as it was saved, so \(available.isEmpty ? "it can't be dragged from here" : "it's left out").",
                      "may have been replaced as they were saved, so \(available.isEmpty ? "they can't be dragged from here" : "they're left out").")
        said += lines(changes.replaced.filter { !isUnsure($0) },
                      "was replaced or saved again by another app since, so \(available.isEmpty ? "it can't be dragged from here" : "it's left out").",
                      "were replaced or saved again by another app since, so \(available.isEmpty ? "they can't be dragged from here" : "they're left out").")
        said += lines(changes.unreachable, "can't be reached right now.", "can't be reached right now.")
        if changes.missingInside > 0 {
            said.append(changes.missingInside == 1 ? "A file has moved out of the folder since."
                : "\(changes.missingInside) files have moved out of the folder since.")
        }
        let mixed = urls.filter(changes.isMixed)
        if let folder = mixed.first {
            let added = mixed.contains { changes.inside[$0]?.added.isEmpty == false }
            let replaced = mixed.contains { changes.inside[$0]?.replaced.isEmpty == false }
            let which = mixed.count == 1 ? "“\(folder.lastPathComponent)”" : "\(mixed.count) of the folders"
            let others = added ? "weren't made here" : "were replaced or saved again by another app since"
            said.append(added || replaced
                ? "\(which) now \(mixed.count == 1 ? "has" : "have") files that \(others). Drag what you need from Finder."
                : "What's in \(which) can't be checked right now. Drag what you need from Finder.")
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
                guard let was = output.known[url], !was.isAnother(than: now) else {
                    changes.replaced.append(url)
                    continue
                }
                let record = output.records.first { $0.url == url }
                // A folder that couldn't be listed as it landed: what's its own isn't known.
                let inside = record?.differences() ?? .init(isUnknown: ConvertCatalog.isFolder(url))
                if inside != .init() { changes.inside[url] = inside }
            }
        }
        return changes
    }
}
