import Foundation
import Synchronization

/// Which file a path led to: its disk, its number on that disk and when it was made.
/// Follows links, as reading it would.
struct FileIdentity: Sendable, Hashable {
    /// The disk's own identifier, the same wherever and whenever it's connected; nil when
    /// it has none (most servers).
    var volume: String?
    /// The disk's number while it's connected; it may come back with another.
    var device: Int64
    var inode: UInt64
    var born: Int
    var bornNanoseconds: Int

    /// Made after `moment`, in seconds since 1970. (A millisecond for the rounding of the
    /// two clocks.)
    func isNewer(than moment: TimeInterval) -> Bool {
        TimeInterval(born) + TimeInterval(bornNanoseconds) / 1e9 > moment + 0.001
    }

    /// Another file was put in its place, or it can't be told that one wasn't: asking
    /// about an edited file costs a click, taking another for it could cost a document.
    ///
    /// Saving a document often writes a new file too, but one that takes on the old one's
    /// creation date (with rounding: a few nanoseconds out), so that counts as an edit.
    /// Not where dates are kept only to the second: files made together share those.
    func isReplaced(by other: FileIdentity) -> Bool {
        let apart = Double(born - other.born) + Double(bornNanoseconds - other.bornNanoseconds) / 1e9
        let sameDate = abs(apart) <= 0.001
        if let volume, let otherVolume = other.volume {
            if volume != otherVolume { return true }
        } else if device != other.device {
            // A server connected again, if it's the same in every other way.
            return inode != other.inode || !sameDate
        }
        // Some disks give a deleted file's number to a new one.
        if inode == other.inode { return !sameDate }
        return !sameDate || (bornNanoseconds == 0 && other.bornNanoseconds == 0)
    }

    /// Stricter, for what's handed on as made here: another number is enough. An app that
    /// saves by writing a new file gives it one too, but so does a file made at the same
    /// moment and put in its place, and nothing tells the two apart. Writing to a file where
    /// it is keeps its number.
    func isAnother(than other: FileIdentity) -> Bool { inode != other.inode || isReplaced(by: other) }

    enum Lookup: Equatable {
        case found(FileIdentity)
        case gone
        /// It may well be there: its disk isn't connected, or reading it isn't allowed now.
        case unreachable
    }

    static func lookup(_ url: URL) -> Lookup {
        var info = stat()
        if stat(url.path, &info) == 0 {
            // A fresh URL: one that's been asked before may answer from memory.
            let volume = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            return .found(FileIdentity(volume: volume, device: Int64(info.st_dev), inode: UInt64(info.st_ino),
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
    /// Of the rest, those with another number on their disk. Saving can do that (see
    /// `isReplaced`), but so does a file made at the same moment put in its place: they're
    /// asked about before one is handed to another app.
    var renumbered: Set<URL> = []
    /// There now, but not known to be what was dropped.
    var unverified: [URL: FileIdentity] = [:]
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

/// Which files were dropped, looked up from that moment on, in the order they came. A few at
/// a time: one on a disk that's asleep keeps a thread waiting, and with thousands at once the
/// rest of the app would have none. Ends by itself once nobody holds on to it.
final class DropLook: Sendable {
    static let atOnce = 6

    private struct State {
        var next = 0
        var found: [URL: FileIdentity?] = [:]
        var waiting: [URL: [CheckedContinuation<FileIdentity?, Never>]] = [:]
    }

    private let files: [URL]
    private let state = Mutex(State())

    init(_ files: [URL], checker: @escaping ConvertService.Checker) {
        self.files = files
        let dropped = Date.now.timeIntervalSince1970
        for _ in 0..<min(files.count, Self.atOnce) {
            // Detached, so it starts at once rather than when the panel has been drawn.
            Task.detached(priority: .userInitiated) { [weak self] in
                while let file = self?.next() {
                    let found = await checker([file], [:]).found[file]
                    // Made between the drop and this look, so it isn't what was dropped. Goes by
                    // the creation date only: macOS itself marks files as they're dropped, which
                    // counts as changing them.
                    self?.note(found.flatMap { $0.isNewer(than: dropped) ? nil : $0 }, for: file)
                }
            }
        }
    }

    /// What `file`, one of those dropped, was; nil if that couldn't be told. Waits until it's
    /// been looked at.
    func identity(of file: URL) async -> FileIdentity? {
        await withCheckedContinuation { asking in
            let known: FileIdentity?? = state.withLock {
                if let found = $0.found[file] { return .some(found) }
                $0.waiting[file, default: []].append(asking)
                return nil
            }
            if let known { asking.resume(returning: known) }
        }
    }

    private func next() -> URL? {
        state.withLock { state in
            guard state.next < files.count else { return nil }
            defer { state.next += 1 }
            return files[state.next]
        }
    }

    private func note(_ identity: FileIdentity?, for file: URL) {
        let waiting = state.withLock {
            $0.found.updateValue(identity, forKey: file)
            return $0.waiting.removeValue(forKey: file) ?? []
        }
        for asking in waiting { asking.resume(returning: identity) }
    }
}

/// What has happened to held files since they were dropped. Files that went or were
/// replaced wait here until the user has said OK: finding out in the background, with the
/// files tucked away or the panel closing again, isn't telling them.
struct HeldNews: Equatable {
    /// Taken out, as there's nothing there to convert.
    var gone: [URL] = []
    /// Still held, with the file that's there now.
    var replaced: [URL: FileIdentity] = [:]
    /// Still held, but it couldn't be looked at as it was dropped, or is newer than that.
    var unverified: [URL: FileIdentity] = [:]
    /// Nothing to agree to: these may be back any moment.
    var unreachable: [URL] = []
    /// It was found as a conversion was about to start, which didn't.
    var stoppedConverting = false

    var needsOK: Bool { !gone.isEmpty || hasChanged }
    /// A file still held isn't, or may not be, the one that was dropped.
    var hasChanged: Bool { !replaced.isEmpty || !unverified.isEmpty }

    /// `urls` were dropped again or taken out, so the user knows.
    mutating func forget(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !gone.isEmpty {
            let known = Set(urls.map(\.standardizedFileURL))
            gone.removeAll { known.contains($0.standardizedFileURL) }
        }
        for url in urls {
            replaced[url] = nil
            unverified[url] = nil
        }
        if !unreachable.isEmpty {
            let known = Set(urls)
            unreachable.removeAll(where: known.contains)
        }
        if !needsOK { stoppedConverting = false }
    }

    /// `held` are the files still there to be mistaken for these.
    func text(among held: [URL]) -> String? {
        guard needsOK || !unreachable.isEmpty else { return nil }
        let all = HeldNames(held + gone)
        func names(_ urls: some Sequence<URL>) -> [String] { urls.map(all.name(of:)).sorted() }
        let gone = names(gone), replaced = names(replaced.keys), unverified = names(unverified.keys)
        let unreachable = names(unreachable)
        var lines: [String] = []
        if let first = gone.first {
            lines.append(gone.count == 1 ? "\(first) has moved or gone, so it was taken out."
                : "\(gone.count) files have moved or gone, so they were taken out: \(Self.list(gone)).")
        }
        if let first = replaced.first {
            lines.append(replaced.count == 1 ? "\(first) was replaced since you dropped it; the new one will be used."
                : "\(replaced.count) files were replaced since you dropped them; the new ones will be used: \(Self.list(replaced)).")
        }
        if let first = unverified.first {
            lines.append(unverified.count == 1 ? "\(first) may have changed as you dropped it; what's there now will be used."
                : "\(unverified.count) files may have changed as you dropped them; what's there now will be used: \(Self.list(unverified)).")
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

/// What to call each of many files: its name, with its folder when another shares it.
/// Sorted by name once for all of them, as comparing each with every other takes seconds
/// for a few thousand.
struct HeldNames {
    /// The different files of each name.
    private var files: [String: Set<URL>] = [:]
    /// How many of those are in folders of each name.
    private var folders: [String: [String: Int]] = [:]

    init(_ urls: [URL]) {
        for url in urls {
            let name = url.lastPathComponent
            // One that's there twice isn't its own namesake.
            guard files[name, default: []].insert(url).inserted else { continue }
            folders[name, default: [:]][url.deletingLastPathComponent().lastPathComponent, default: 0] += 1
        }
    }

    func name(of url: URL) -> String {
        let name = url.lastPathComponent
        guard let sharing = files[name] else { return name }
        let itself = sharing.contains(url) ? 1 : 0
        guard sharing.count > itself else { return name }
        let folder = url.deletingLastPathComponent()
        // Folders can share a name too (two "2026"s): then the whole way there.
        let clear = folders[name]?[folder.lastPathComponent, default: 0] == itself
        return "\(name) in \(clear ? folder.lastPathComponent : (folder.path as NSString).abbreviatingWithTildeInPath)"
    }
}

/// What the held files are as a set. Worked out when the set changes rather than as it's
/// drawn: with hundreds of files that would slow dragging one to another place.
struct HeldTraits: Equatable {
    /// "3 PDFs".
    var description = ""
    /// They can become one PDF, so their order matters.
    var merges = false
    var allVideos = false
    /// The first file with each extension: that decides which app converts it, if any.
    var samples: [URL] = []

    init() {}

    init(files: [URL], targets: [ConvertTarget]) {
        description = ConvertCatalog.describe(files)
        merges = targets.contains(.pdf) && ConvertCatalog.combines(files, into: .pdf)
        var kinds: Set<ConvertKind> = [], extensions: Set<String> = []
        for (file, kind) in zip(files, ConvertCatalog.kinds(of: files)) {
            guard let kind else { continue }
            kinds.insert(kind)
            if extensions.insert(file.pathExtension.lowercased()).inserted { samples.append(file) }
        }
        allVideos = kinds == [.movie]
    }
}
