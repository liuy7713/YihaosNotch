import Foundation

/// Something a conversion saved, as it was the moment it landed: which file it is
/// (not just its name), and for a folder, everything in it. Stop and Undo move only
/// what still matches to the Bin, so a file saved over it since, or added to its
/// folder, stays where it is.
struct SavedOutput: Sendable, Equatable {
    /// The file itself, whatever it's called: its disk, its number on that disk and
    /// when it was made. A file saved in its place has another.
    struct Identity: Sendable, Hashable {
        let device: Int64
        let inode: UInt64
        let born: Int
        let bornNanoseconds: Int
        let isFolder: Bool

        private var file: FileIdentity {
            FileIdentity(volume: nil, device: device, inode: inode, born: born, bornNanoseconds: bornNanoseconds)
        }

        /// Another file was put in its place, or may have been: by the stricter rule, as this is
        /// for what's claimed as made here and handed on.
        func isAnother(than other: Identity) -> Bool { isFolder != other.isFolder || file.isAnother(than: other.file) }

        /// Surely the same file: on another disk nothing says so.
        func isSame(as other: FileIdentity) -> Bool { device == other.device && !file.isAnother(than: other) }
    }

    /// How a folder's contents differ from what was saved, at any depth, by their paths in it.
    struct Differences: Equatable, Sendable {
        var missing: Set<String> = []
        var added: Set<String> = []
        var replaced: Set<String> = []
        /// Some of it couldn't be looked at, or couldn't be when it was saved.
        var isUnknown = false

        /// Handing over the folder could hand over something that wasn't made here.
        var hasOthers: Bool { !added.isEmpty || !replaced.isEmpty || isUnknown }
    }

    /// A file's size and when it was last written to: some apps save into the same file, which
    /// keeps its identity. Says nothing about a folder, whose contents are looked at instead.
    struct Writing: Sendable, Equatable {
        let size: Int64
        /// Exactly as the disk says it. One that keeps the time less finely has always rounded it
        /// already; what's saved there is dated back, so that writing to it shows even so (see
        /// `ExclusiveCopy.dateBack`).
        let seconds: Int
        let nanoseconds: Int
    }

    let url: URL
    let identity: Identity
    let writing: Writing
    /// A folder's contents by name; nil for a file.
    let contents: [String: SavedOutput]?

    /// What's at `url` now; nil if nothing is, or it's a folder that can't be listed
    /// (what's in it is unknown, so none of it is claimed).
    static func record(_ url: URL) -> SavedOutput? {
        guard let (identity, writing) = look(at: url) else { return nil }
        guard identity.isFolder else { return SavedOutput(url: url, identity: identity, writing: writing, contents: nil) }
        guard let names = names(in: url) else { return nil }
        var contents: [String: SavedOutput] = [:]
        for name in names {
            if let child = record(url.appendingPathComponent(name)) { contents[name] = child }
        }
        return SavedOutput(url: url, identity: identity, writing: writing, contents: contents)
    }

    /// This, where `made` was just moved to, with only what was in that: anything can be put in
    /// a folder from the moment it's there. And as it was written then: what somebody has written
    /// since is theirs. Nil if it's another file already, or may be one: on another disk than
    /// `made` it's a copy, which nothing ties to it.
    func only(_ made: SavedOutput) -> SavedOutput? {
        guard made.identity.device == identity.device, !made.identity.isAnother(than: identity) else { return nil }
        guard let contents, let theirs = made.contents else {
            return SavedOutput(url: url, identity: identity, writing: made.writing, contents: contents)
        }
        let own = contents.compactMap { name, child in theirs[name].flatMap { child.only($0) }.map { (name, $0) } }
        return SavedOutput(url: url, identity: identity, writing: made.writing, contents: Dictionary(uniqueKeysWithValues: own))
    }

    /// Everything in `made` is in this too, at any depth, and as long as it is there: a copy that
    /// lacks something mustn't pass for the whole. False if some of `made` can't be listed.
    /// Goes by the lengths in this record, which `only` takes from when it was made: ask one of
    /// how things are now.
    func isWhole(of made: URL) -> Bool {
        guard let there = Self.look(at: made), there.identity.isFolder == identity.isFolder else { return false }
        guard let contents else { return there.writing.size == writing.size }
        guard let names = Self.names(in: made) else { return false }
        return names.allSatisfy { contents[$0]?.isWhole(of: made.appendingPathComponent($0)) ?? false }
    }

    /// Its name is still that of the very same file or folder, whatever is in it by now. False if
    /// that can't be told.
    var isThere: Bool { Self.look(at: url)?.identity == identity }

    /// What can go to the Bin: all of it while it's as it was saved. A folder that has
    /// gained or lost something gives only the parts that are still as saved, so the
    /// folder and everything else in it stay. Nothing once it's been replaced, written to or
    /// gone, nor from a folder that can't be listed now (what's in it is unknown).
    func removable() -> [URL] {
        guard let now = Self.look(at: url), now.identity == identity else { return [] }
        guard let contents else { return now.writing == writing ? [url] : [] }
        guard let names = Self.names(in: url) else { return [] }
        let parts = contents.values.sorted { $0.url.path < $1.url.path }.map { ($0.url, $0.removable()) }
        if Set(names) == Set(contents.keys), parts.allSatisfy({ $0.1 == [$0.0] }) {
            return [url]
        }
        return parts.flatMap(\.1)
    }

    /// What's different in the folder now; none for a file.
    func differences() -> Differences {
        var found = Differences()
        compare(at: "", &found)
        return found
    }

    private func compare(at path: String, _ found: inout Differences) {
        guard let contents else { return }
        guard let names = Self.names(in: url).map(Set.init) else {
            found.isUnknown = true
            return
        }
        for name in names where contents[name] == nil { found.added.insert(path + name) }
        for (name, child) in contents {
            guard names.contains(name) else {
                found.missing.insert(path + name)
                continue
            }
            guard let now = Self.look(at: child.url)?.identity else {
                found.isUnknown = true
                continue
            }
            if child.identity.isAnother(than: now) {
                found.replaced.insert(path + name)
            } else {
                child.compare(at: path + name + "/", &found)
            }
        }
    }

    /// A folder's contents, without what macOS itself leaves in it (that isn't anyone's
    /// work). Nil if it can't be listed.
    static func names(in folder: URL) -> [String]? {
        guard let all = everything(in: folder) else { return nil }
        return all.filter { !isMarks($0, beside: all, in: folder) }
    }

    /// Asked of the system itself: FileManager leaves out every name that begins with "._",
    /// whatever it is.
    private static func everything(in folder: URL) -> Set<String>? {
        guard let listing = opendir(folder.path) else { return nil }
        defer { closedir(listing) }
        var names: Set<String> = []
        while true {
            errno = 0
            guard let entry = readdir(listing) else { return errno == 0 ? names : nil }
            let start = UnsafeRawPointer(entry) + MemoryLayout<dirent>.offset(of: \.d_name)!
            let name = String(cString: start.assumingMemoryBound(to: CChar.self))
            if name != ".", name != ".." { names.insert(name) }
        }
    }

    /// Finder's view settings, and the tags and such of the file beside it, which disks that
    /// can't keep those with a file have in one of their own ("._photo.jpg", told by how it
    /// begins, as anything can be called that).
    private static func isMarks(_ name: String, beside names: Set<String>, in folder: URL) -> Bool {
        let isSettings = name == ".DS_Store"
        guard isSettings || (name.hasPrefix("._") && names.contains(String(name.dropFirst(2)))) else { return false }
        let url = folder.appendingPathComponent(name)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        if isSettings { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)).map(Array.init) == [0, 5, 0x16, 7]
    }

    /// Doesn't follow a symbolic link: a link put in its place isn't it.
    private static func look(at url: URL) -> (identity: Identity, writing: Writing)? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return (Identity(info), Writing(info))
    }

    /// What was just made at `url`, as `info` says of it.
    static func made(at url: URL, _ info: stat, contents: [String: SavedOutput]? = nil) -> SavedOutput {
        SavedOutput(url: url, identity: Identity(info), writing: Writing(info), contents: contents)
    }
}

private extension SavedOutput.Identity {
    init(_ info: stat) {
        self.init(device: Int64(info.st_dev), inode: UInt64(info.st_ino),
                  born: Int(info.st_birthtimespec.tv_sec), bornNanoseconds: Int(info.st_birthtimespec.tv_nsec),
                  isFolder: info.st_mode & S_IFMT == S_IFDIR)
    }
}

private extension SavedOutput.Writing {
    init(_ info: stat) {
        self.init(size: Int64(info.st_size), seconds: Int(info.st_mtimespec.tv_sec), nanoseconds: Int(info.st_mtimespec.tv_nsec))
    }
}
