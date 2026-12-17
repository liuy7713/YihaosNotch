import Foundation

/// Which file a path led to: its disk, its number on that disk and when it was made.
/// Follows links, as reading it would.
struct FileIdentity: Sendable, Hashable {
    let device: Int64
    let inode: UInt64
    let born: Int
    let bornNanoseconds: Int

    /// Another file was put in its place. Saving a document often writes a new file too,
    /// but one that takes on the old one's creation date, so that counts as an edit.
    /// (Foundation copies the date with rounding: a few nanoseconds out.)
    func isReplaced(by other: FileIdentity) -> Bool {
        guard (device, inode) != (other.device, other.inode) else { return false }
        let apart = Double(born - other.born) + Double(bornNanoseconds - other.bornNanoseconds) / 1e9
        return abs(apart) > 0.001
    }

    enum Lookup: Equatable {
        case found(FileIdentity)
        case gone
        /// It may well be there: its disk isn't connected, or reading it isn't allowed now.
        case unreachable
    }

    static func lookup(_ url: URL) -> Lookup {
        var info = stat()
        if stat(url.path, &info) == 0 {
            return .found(FileIdentity(device: Int64(info.st_dev), inode: UInt64(info.st_ino),
                                       born: Int(info.st_birthtimespec.tv_sec),
                                       bornNanoseconds: Int(info.st_birthtimespec.tv_nsec)))
        }
        guard errno == ENOENT || errno == ENOTDIR else { return .unreachable }
        return isOnMissingDisk(url) ? .unreachable : .gone
    }

    /// On a disk that has been ejected or disconnected: its folder in /Volumes is gone.
    static func isOnMissingDisk(_ url: URL, exists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> Bool {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 3, parts[1] == "Volumes" else { return false }
        return !exists("/Volumes/\(parts[2])")
    }
}

/// How the held files are now, against how they were when they were dropped.
struct HeldCheck: Sendable, Equatable {
    var found: [URL: FileIdentity] = [:]
    var gone: Set<URL> = []
    var replaced: Set<URL> = []
    var unreachable: Set<URL> = []

    /// Off the main thread: a disconnected server can take a long time to say so.
    @concurrent
    static func run(_ files: [URL], known: [URL: FileIdentity]) async -> HeldCheck {
        var check = HeldCheck()
        for file in files {
            if Task.isCancelled { break }
            switch FileIdentity.lookup(file) {
            case .found(let identity):
                check.found[file] = identity
                if known[file]?.isReplaced(by: identity) == true { check.replaced.insert(file) }
            case .gone: check.gone.insert(file)
            case .unreachable: check.unreachable.insert(file)
            }
        }
        return check
    }
}

/// What has happened to held files since they were dropped, to say under them until the
/// panel closes.
struct HeldNews: Equatable {
    var gone: [String] = []
    var replaced: [String] = []
    var unreachable: [String] = []
    /// It was found as a conversion was about to start, which didn't.
    var stoppedConverting = false

    var text: String? {
        var lines: [String] = []
        if let first = gone.first {
            lines.append(gone.count == 1 ? "\(first) has moved or gone, so it was taken out."
                : "\(gone.count) files have moved or gone, so they were taken out: \(Self.list(gone)).")
        }
        if let first = replaced.first {
            lines.append(replaced.count == 1 ? "\(first) was replaced since you dropped it; the new one will be used."
                : "\(replaced.count) files were replaced since you dropped them; the new ones will be used: \(Self.list(replaced)).")
        }
        if let first = unreachable.first {
            lines.append(unreachable.count == 1 ? "\(first) can't be reached right now."
                : "\(unreachable.count) files can't be reached right now: \(Self.list(unreachable)).")
        }
        guard !lines.isEmpty else { return nil }
        if stoppedConverting { lines.insert("Nothing was converted yet.", at: 0) }
        return lines.joined(separator: " ")
    }

    private static func list(_ names: [String]) -> String { names.joined(separator: ", ") }
}

/// What the held files are as a set. Worked out when the set changes rather than as it's
/// drawn: with hundreds of files that would slow dragging one to another place.
struct HeldTraits: Equatable {
    /// "3 PDFs".
    var description = ""
    /// They can become one PDF, so their order matters.
    var merges = false
    var allVideos = false
    /// The first file of each kind.
    var samples: [URL] = []

    init() {}

    init(files: [URL], targets: [ConvertTarget]) {
        description = ConvertCatalog.describe(files)
        merges = targets.contains(.pdf) && ConvertCatalog.combines(files, into: .pdf)
        var kinds: Set<ConvertKind> = []
        for file in files {
            if let kind = ConvertCatalog.kind(of: file), kinds.insert(kind).inserted { samples.append(file) }
        }
        allVideos = kinds == [.movie]
    }
}
