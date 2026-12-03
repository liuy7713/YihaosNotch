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
    }

    let url: URL
    let identity: Identity
    /// A folder's contents by name; nil for a file.
    let contents: [String: SavedOutput]?

    /// What's at `url` now; nil if nothing is, or it's a folder that can't be listed
    /// (what's in it is unknown, so none of it is claimed).
    static func record(_ url: URL) -> SavedOutput? {
        guard let identity = identity(of: url) else { return nil }
        guard identity.isFolder else { return SavedOutput(url: url, identity: identity, contents: nil) }
        guard let names = names(in: url) else { return nil }
        var contents: [String: SavedOutput] = [:]
        for name in names {
            if let child = record(url.appendingPathComponent(name)) { contents[name] = child }
        }
        return SavedOutput(url: url, identity: identity, contents: contents)
    }

    /// What can go to the Bin: all of it while it's as it was saved. A folder that has
    /// gained or lost something gives only the parts that are still as saved, so the
    /// folder and everything else in it stay. Nothing once it's been replaced or gone,
    /// nor from a folder that can't be listed now (what's in it is unknown).
    func removable() -> [URL] {
        guard Self.identity(of: url) == identity else { return [] }
        guard let contents else { return [url] }
        guard let names = Self.names(in: url) else { return [] }
        let parts = contents.values.sorted { $0.url.path < $1.url.path }.map { ($0.url, $0.removable()) }
        if Set(names) == Set(contents.keys), parts.allSatisfy({ $0.1 == [$0.0] }) {
            return [url]
        }
        return parts.flatMap(\.1)
    }

    /// A folder's contents, without the view settings Finder leaves in it when it's
    /// opened (those aren't anyone's work). Nil if it can't be listed.
    private static func names(in folder: URL) -> [String]? {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0 != ".DS_Store" }
    }

    /// Doesn't follow a symbolic link: a link put in its place isn't it.
    private static func identity(of url: URL) -> Identity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Identity(device: Int64(info.st_dev), inode: UInt64(info.st_ino),
                        born: Int(info.st_birthtimespec.tv_sec), bornNanoseconds: Int(info.st_birthtimespec.tv_nsec),
                        isFolder: info.st_mode & S_IFMT == S_IFDIR)
    }
}
