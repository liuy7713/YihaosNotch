import Foundation

/// Where results go: the chosen folder, or Downloads when that can't be used, under a
/// name nothing there has yet; and how to say where they went.
extension ConvertService {
    /// Files inside another app's container, which macOS guards with its own prompt.
    nonisolated static func isInAnotherApp(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
    }

    /// Moves `made` into the chosen folder under a name nothing else has. A folder
    /// that can't be written to (a read-only disk, a mail attachment) falls back to
    /// Downloads, and says so.
    nonisolated static func place(_ made: URL, beside original: URL, destination: SaveLocation, folder: String) throws -> Placed {
        let downloads = downloads
        let preferred = chosenFolder(beside: original, destination: destination, folder: folder)
        // "Next to the original" isn't for originals inside another app's storage, a
        // temporary folder macOS empties, or an app: those results go to Downloads.
        if destination == .original, isUnsuitableFolder(preferred) {
            return try save(made, into: downloads, note: "The original is kept by another app or in a temporary folder.")
        }
        do {
            return try save(made, into: preferred)
        } catch where preferred.standardizedFileURL != downloads.standardizedFileURL {
            return try save(made, into: downloads, note: "Your chosen folder couldn't be saved to.")
        }
    }

    /// Where a result was put, and what it was right before it got its name there.
    struct Placed: Sendable {
        let url: URL
        let record: SavedOutput?
        /// Why it isn't in the chosen place.
        var note: String?
    }

    /// Moving a file on its own disk keeps its number, which tells it from any other put in its
    /// place. On another disk it's a copy with a number of its own, so it's first copied to a
    /// folder there that nobody else uses, and moved from that. If the disk has no room for that
    /// folder, or couldn't move it without the risk of replacing something, it's copied straight
    /// to its name (`ExclusiveCopy`).
    nonisolated static func save(_ made: URL, into folder: URL, note: String? = nil) throws -> Placed {
        var placed: Placed?
        if isOnAnotherDisk(made, than: folder), movesExclusively(on: folder), let room = try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            defer { try? FileManager.default.removeItem(at: room) }
            let copy = room.appendingPathComponent("made").appendingPathExtension(made.pathExtension)
            if (try? FileManager.default.copyItem(at: made, to: copy)) != nil,
               SavedOutput.record(copy)?.isWhole(of: made) == true {
                ExclusiveCopy.dateBack(copy, ifRoundedIn: room)
                placed = try land(copy, named: made, into: folder)
                // Not kept twice while the rest is converted.
                try? FileManager.default.removeItem(at: made)
            } else {
                // What there is of it may be what fills the disk.
                try? FileManager.default.removeItem(at: copy)
            }
        }
        var landed = try placed ?? land(made, into: folder)
        landed.note = note
        return landed
    }

    /// Asked each time: another disk can be where one was.
    nonisolated private static func movesExclusively(on folder: URL) -> Bool {
        let values = try? URL(fileURLWithPath: folder.path).resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey])
        return values?.volumeSupportsExclusiveRenaming == true
    }

    nonisolated private static func isOnAnotherDisk(_ made: URL, than folder: URL) -> Bool {
        var one = stat(), other = stat()
        return stat(made.path, &one) == 0 && stat(folder.path, &other) == 0 && one.st_dev != other.st_dev
    }

    nonisolated private static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    nonisolated private static func chosenFolder(beside original: URL, destination: SaveLocation, folder: String) -> URL {
        switch destination {
        case .downloads: downloads
        case .original: original.deletingLastPathComponent()
        case .folder: folder.isEmpty ? downloads : URL(fileURLWithPath: folder, isDirectory: true)
        }
    }

    /// Where several files made into one PDF go, and its name: both come from the first
    /// of them. Beside a PDF it's named after, it gets a number. Worked out without
    /// looking in the folder (which could bring up macOS's prompt), so a name that's taken
    /// for another reason isn't known until it's saved.
    nonisolated static func mergedOutput(first: URL, destination: SaveLocation, folder: String) -> (folder: URL, name: String) {
        var place = chosenFolder(beside: first, destination: destination, folder: folder)
        if destination == .original, isUnsuitableFolder(place) { place = downloads }
        let base = OutputNaming.fitting(first.deletingPathExtension().lastPathComponent)
        let taken = first.pathExtension.lowercased() == "pdf"
            && first.deletingLastPathComponent().standardizedFileURL.path == place.standardizedFileURL.path
        return (place, taken ? "\(base) 2.pdf" : "\(base).pdf")
    }

    nonisolated static func isUnsuitableFolder(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        return isInAnotherApp(folder) || path.hasPrefix(temporary) || path.hasPrefix("/private/var/folders/")
            || path.hasPrefix("/var/folders/") || path.contains(".app/")
    }

    /// Moves a file to a name nothing has. What went wrong, 0 if nothing did.
    typealias Mover = @Sendable (_ from: String, _ to: String) -> Int32
    /// FileManager looks first and moves then, and what comes in between it replaces without a
    /// word; here the system does both at once, though not on every disk.
    nonisolated static let exclusiveMover: Mover = { renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno }

    /// Moves a file or folder into `folder` under a name nothing there has yet: its own, or
    /// that of `original`.
    nonisolated static func moveUnique(_ made: URL, named original: URL? = nil, into folder: URL) throws -> URL {
        try land(made, named: original, into: folder).url
    }

    /// The same, and what it was as it got its name. `copied` is told where a copy is that's yet
    /// to be looked at.
    nonisolated static func land(_ made: URL, named original: URL? = nil, into folder: URL,
                                 mover: Mover = exclusiveMover, copied: (URL) throws -> Void = { _ in }) throws -> Placed {
        let name = original ?? made
        let isFolder = (try? made.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let base = isFolder ? name.lastPathComponent : name.deletingPathExtension().lastPathComponent
        let record = SavedOutput.record(made)
        func move(inBytes: Bool) throws -> Placed {
            var taken: Set<URL> = []
            while true {
                let url = OutputNaming.available(base: base, ext: isFolder ? "" : name.pathExtension, in: folder, inBytes: inBytes) {
                    taken.contains($0) || FileManager.default.fileExists(atPath: $0.path)
                }
                switch mover(made.path, url.path) {
                case 0: return Placed(url: url, record: record)
                // Another conversion, or another app, can have saved there since it was looked at.
                case EEXIST: break
                // exFAT, FAT and some servers can't, nor can it be done from another disk.
                case ENOTSUP, EOPNOTSUPP, EXDEV:
                    if let copy = try ExclusiveCopy.make(made, at: url) {
                        try copied(url)
                        // Looked at as it is there now, before the only other one goes: still what
                        // was copied, and as long as that.
                        guard let now = SavedOutput.record(url), now.only(copy)?.isWhole(of: made) == true,
                              now.isWhole(of: made) else {
                            ExclusiveCopy.discard(copy)
                            throw POSIXError(.EIO)
                        }
                        try? FileManager.default.removeItem(at: made)
                        return Placed(url: url, record: copy)
                    }
                case let problem: throw POSIXError(POSIXErrorCode(rawValue: problem) ?? .EIO)
                }
                taken.insert(url)
            }
        }
        do { return try move(inBytes: false) } catch {
            // Some servers and other disks take less of a name.
            guard name.lastPathComponent.utf8.count > 80 else { throw error }
            return try move(inBytes: true)
        }
    }

    /// Where `results` are, to follow "Saved": "to Downloads", "next to the
    /// original" (one of `sources`), "to Desktop", or "to 2 folders" when a batch went
    /// to several places (beside originals in different folders, some to Downloads).
    /// Goes by where they are, not by the setting, which may have changed since.
    nonisolated static func savedDescription(of results: [URL], from sources: [URL],
                                             downloads: URL = FileManager.default.urls(
                                                 for: .downloadsDirectory, in: .userDomainMask)[0]) -> String {
        func folder(_ url: URL) -> String { url.deletingLastPathComponent().standardizedFileURL.path }
        var folders: [String] = []
        for result in results where !folders.contains(folder(result)) { folders.append(folder(result)) }
        let originals = Set(sources.map(folder))
        let besideOriginals = sources.count > 1 ? "next to the originals" : "next to the original"
        guard let only = folders.first, folders.count == 1 else {
            if !folders.isEmpty, folders.allSatisfy(originals.contains) { return besideOriginals }
            return "to \(folders.count) folders"
        }
        if only == downloads.standardizedFileURL.path { return "to Downloads" }
        // One PDF of files from several folders is beside only the first of them.
        if originals.contains(only), originals.count == 1 { return besideOriginals }
        return "to \(FileManager.default.displayName(atPath: only))"
    }
}
