import CryptoKit
import Foundation

/// A private copy of a file that nobody else can change, and exactly what's in it. Whether a
/// file is still what it was can only be asked before and after it's read; in between it can
/// be another one and back again. So what must come from one version is read from this.
struct FileSnapshot: Sendable {
    /// In a folder of its own, with the file's name. Whoever asked for it removes the folder.
    let url: URL
    let revision: FileRevision

    private var folder: URL { url.deletingLastPathComponent() }

    /// Copies `file` into a new folder in `parent`. On the Mac's own disk that copies nothing
    /// until one of the two changes; from another it's a real copy, on the disk.
    @concurrent
    static func take(_ file: URL, in parent: URL) async throws -> FileSnapshot {
        let name = file.lastPathComponent
        // Looked at first: if it changes from here on, they no longer match, and the digest
        // (of the copy) decides.
        guard let marks = FileRevision.Marks(file), !marks.isFolder else { throw ConvertError.unreadable(name) }
        let folder = parent.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw WholeFile.failure(in: parent, named: name)
        }
        let copy = folder.appendingPathComponent(name)
        do {
            let digest: SHA256.Digest
            if clonefile(file.path, copy.path, 0) == 0 {
                // A locked file's copy is locked too, and couldn't be removed.
                chflags(copy.path, 0)
                digest = try FileRevision.digest(of: copy)
            } else {
                digest = try FileRevision.digest(of: file, upTo: marks.size, writingTo: copy)
            }
            return FileSnapshot(url: copy, revision: FileRevision(marks: marks, digest: digest))
        } catch {
            // Asked before the copy goes, which makes room again.
            let isFull = WholeFile.failure(in: folder, named: name) == .noSpace(name)
            remove(folder)
            throw error is CancellationError ? error : isFull ? ConvertError.noSpace(name) : ConvertError.unreadable(name)
        }
    }

    func remove() { Self.remove(folder) }

    private static func remove(_ folder: URL) { try? FileManager.default.removeItem(at: folder) }
}
