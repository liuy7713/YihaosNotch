import Foundation

/// Copies what was made to a name nothing else has, where it can't be moved there with the
/// certainty that nothing is replaced: exFAT, FAT and some servers move over whatever has the
/// name. Every disk makes a new file or folder only if the name is free, though, so this makes
/// that first and then fills it. Until that's done it's there in part, as with Finder.
enum ExclusiveCopy {
    /// Nil if something has the name. Nothing of it is left then, nor when it throws. What it
    /// returns is known from the file itself, whatever has its name by then.
    static func make(_ made: URL, at url: URL) throws -> SavedOutput? {
        var info = stat()
        guard lstat(made.path, &info) == 0 else { throw problem() }
        let copy = info.st_mode & S_IFMT == S_IFDIR ? try folder(made, at: url) : try file(made, at: url, size: info.st_size)
        // An app that looks before it saves may have replaced it: that's theirs, and this gets
        // another name.
        guard let copy, SavedOutput.record(url)?.only(copy) != nil else { return nil }
        return copy
    }

    private static func folder(_ made: URL, at url: URL) throws -> SavedOutput? {
        guard mkdir(url.path, 0o755) == 0 else {
            if errno == EEXIST { return nil }
            throw problem()
        }
        var contents: [String: SavedOutput] = [:], info = stat()
        do {
            guard lstat(url.path, &info) == 0 else { throw problem() }
            // Every one of them, also those FileManager leaves out. What begins with "._" goes first:
            // on such a disk macOS may take that name, for what it keeps of the file beside it.
            guard let names = SavedOutput.names(in: made) else { throw problem() }
            for name in names.sorted(by: { $0.hasPrefix("._") && !$1.hasPrefix("._") }) {
                let from = made.appendingPathComponent(name), to = url.appendingPathComponent(name)
                // Somebody was quick to put one of their own in it.
                guard let copy = try make(from, at: to) else { throw POSIXError(.EEXIST) }
                contents[name] = copy
            }
        } catch {
            for copy in contents.values { discard(copy) }
            removeIfEmpty(url)
            throw error
        }
        return .made(at: url, info, contents: contents)
    }

    /// Only what's in it, not what macOS keeps beside it: such disks have that in a file of its own.
    private static func file(_ made: URL, at url: URL, size: off_t) throws -> SavedOutput? {
        let from = open(made.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard from >= 0 else { throw problem() }
        defer { close(from) }
        let to = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard to >= 0 else {
            if errno == EEXIST { return nil }
            throw problem()
        }
        defer { close(to) }
        var info = stat()
        do {
            guard fcopyfile(from, to, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw problem() }
            var times = past
            guard futimens(to, &times) == 0, fstat(to, &info) == 0 else { throw problem() }
            guard info.st_size >= size else { throw POSIXError(.EIO) }
        } catch {
            if fstat(to, &info) == 0 { discard(.made(at: url, info)) }
            throw error
        }
        // Longer: somebody has written to it already, so it stays, and this gets another name.
        return info.st_size == size ? .made(at: url, info) : nil
    }

    /// What was copied before the rest couldn't be, unless it's somebody else's by now.
    static func discard(_ copy: SavedOutput) {
        for name in copy.contents ?? [:] { discard(name.value) }
        if copy.contents != nil { removeIfEmpty(copy.url) } else if copy.removable() == [copy.url] { unlink(copy.url.path) }
    }

    /// Looked at first: a folder with nothing in it but names that begin with "._" is empty to
    /// `rmdir`, on any disk, and they go with it, whatever they are.
    private static func removeIfEmpty(_ folder: URL) {
        if SavedOutput.names(in: folder)?.isEmpty == true { rmdir(folder.path) }
    }

    /// For a disk that keeps the time of a change only to the second (as `room`, a folder just made
    /// there, shows): something written within the same second would go unnoticed.
    static func dateBack(_ copy: URL, ifRoundedIn room: URL) {
        var info = stat()
        guard lstat(room.path, &info) == 0, info.st_birthtimespec.tv_nsec == 0 else { return }
        var times = past
        func dateBack(_ one: SavedOutput) {
            for inside in (one.contents ?? [:]).values { dateBack(inside) }
            utimensat(AT_FDCWD, one.url.path, &times, AT_SYMLINK_NOFOLLOW)
        }
        SavedOutput.record(copy).map(dateBack)
    }

    /// A few seconds ago, on a second that every disk can keep: FAT has only the even ones.
    private static var past: [timespec] {
        let time = timespec(tv_sec: (time(nil) - 4) / 2 * 2, tv_nsec: 0)
        return [time, time]
    }

    private static func problem() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
