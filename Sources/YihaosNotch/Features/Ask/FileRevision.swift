import CryptoKit
import Foundation

/// Exactly what was in a file, to tell whether what was read is still what's there.
struct FileRevision: Sendable, Equatable {
    /// Quick to look at. The time of the last change can't be set back by whoever made it,
    /// unlike the time of the last edit; but macOS also changes it for its own marks on a file.
    struct Marks: Sendable, Equatable {
        let identity: FileIdentity
        let size: Int64
        let modified: [Int]
        let changed: [Int]
        let isFolder: Bool

        init?(_ url: URL) {
            var info = stat()
            guard case .found(let identity) = FileIdentity.lookup(url), stat(url.path, &info) == 0 else { return nil }
            self.identity = identity
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
            isFolder = info.st_mode & S_IFMT == S_IFDIR
        }
    }

    let marks: Marks
    let digest: SHA256.Digest

    /// nil when it can't be read.
    @concurrent
    static func of(_ url: URL) async -> FileRevision? {
        guard let marks = Marks(url), let digest = digest(of: url, marks) else { return nil }
        return FileRevision(marks: marks, digest: digest)
    }

    /// The same words are still in the file.
    @concurrent
    func isCurrent(_ url: URL) async -> Bool {
        guard let now = Marks(url) else { return false }
        // A change inside a folder (some Pages files are one) doesn't show on it.
        if now == marks, !now.isFolder { return true }
        guard now.isFolder == marks.isFolder, now.isFolder || now.size == marks.size else { return false }
        return Self.digest(of: url, now) == digest
    }

    private static func digest(of url: URL, _ marks: Marks) -> SHA256.Digest? {
        var hash = SHA256()
        guard marks.isFolder else { return add(url, to: &hash, size: marks.size) ? hash.finalize() : nil }
        guard let names = FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String] else { return nil }
        for name in names.sorted() {
            let file = url.appendingPathComponent(name)
            hash.update(data: Data((name + "\0").utf8))
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, !add(file, to: &hash) { return nil }
        }
        return hash.finalize()
    }

    /// What's in `file`, and with `copy` also written there on the way: the very same bytes.
    /// One that turns out longer than `size` isn't followed to its end: it's growing.
    static func digest(of file: URL, upTo size: Int64 = .max, writingTo copy: URL? = nil) throws -> SHA256.Digest {
        let from = try FileHandle(forReadingFrom: file)
        defer { try? from.close() }
        if let copy { try Data().write(to: copy, options: .withoutOverwriting) }
        let to = try copy.map(FileHandle.init(forWritingTo:))
        defer { try? to?.close() }
        var hash = SHA256(), rest = size
        while let data = try autoreleasepool(invoking: { try from.read(upToCount: 1 << 20) }), !data.isEmpty {
            try Task.checkCancellation()
            rest -= Int64(data.count)
            guard rest >= 0 else { throw CocoaError(.fileReadUnknown) }
            hash.update(data: data)
            try to?.write(contentsOf: data)
        }
        try to?.close()
        return hash.finalize()
    }

    /// With `size`, a file that turns out longer isn't followed to its end: it's growing.
    private static func add(_ file: URL, to hash: inout SHA256, size: Int64 = .max) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        var rest = size
        do {
            while let data = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !data.isEmpty {
                rest -= Int64(data.count)
                if Task.isCancelled || rest < 0 { return false }
                hash.update(data: data)
            }
            return true
        } catch {
            return false
        }
    }
}
