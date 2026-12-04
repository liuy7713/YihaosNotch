import Foundation

/// A source that's read through a memory map (MKV) must not be on a disk that can go
/// away mid-conversion: an ejected USB stick or disk image, or a dropped network
/// share, would crash the app on the next read. Such a source is copied into the
/// job's temporary folder first, and the copy is read instead.
enum Staging {
    struct Disk: Sendable {
        /// True for the Mac's own disk, which stays.
        var isInternal: @Sendable (URL) -> Bool
        /// Bytes free on the volume of the given folder.
        var freeSpace: @Sendable (URL) -> Int64?
        var size: @Sendable (URL) -> Int64?
        /// Copies a file, saying how far it's got (0–1); throws on a read or write
        /// error, or when the task is cancelled.
        var copy: @Sendable (URL, URL, (Double) -> Void) throws -> Void

        static let live = Disk(
            isInternal: { url in
                let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey,
                                                              .volumeIsEjectableKey, .volumeIsRemovableKey])
                return values?.volumeIsLocal == true && values?.volumeIsInternal == true
                    && values?.volumeIsEjectable != true && values?.volumeIsRemovable != true
            },
            freeSpace: { folder in
                (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
            },
            size: { url in
                (try? url.resourceValues(forKeys: [.fileSizeKey])).flatMap(\.fileSize).map(Int64.init)
            },
            copy: { source, destination, progress in try chunkedCopy(source, to: destination, progress: progress) })
    }

    /// Room kept free beyond the copy and a result about as large.
    static let headroom: Int64 = 256_000_000

    /// The file to read: `input` itself on the Mac's own disk, otherwise a copy in
    /// `folder` (the caller deletes it). A failed copy leaves nothing behind and
    /// throws a conversion error; too little space throws `.noSpace`.
    static func stage(_ input: URL, in folder: URL, disk: Disk = .live,
                      progress: (Double) -> Void = { _ in }) throws -> URL {
        let name = input.lastPathComponent
        guard !disk.isInternal(input) else { return input }
        guard let size = disk.size(input) else { throw ConvertError.unreadable(name) }
        // The copy, then a result about as large.
        if let free = disk.freeSpace(folder), free < size * 2 + headroom { throw ConvertError.noSpace(name) }
        let copy = folder.appendingPathComponent(".\(UUID().uuidString).\(input.pathExtension)")
        do {
            try disk.copy(input, copy, progress)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            if error is CancellationError { throw error }
            throw ConvertError.failed(name)
        }
        return copy
    }

    /// Reads in pieces, so Stop works and a vanished source is a read error, not a
    /// crash. The copy must be exactly as long as the file was when it was opened: one
    /// that shrank or grew meanwhile (still being written, say) would make a shorter
    /// film that looks fine, so it's an error. `read` is for tests.
    static func chunkedCopy(_ source: URL, to destination: URL, chunk: Int = 8 << 20,
                            read: (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) },
                            progress: (Double) -> Void) throws {
        let reading = try FileHandle(forReadingFrom: source)
        defer { try? reading.close() }
        var info = stat()
        guard fstat(reading.fileDescriptor, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        let total = Int(info.st_size)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let writing = try FileHandle(forWritingTo: destination)
        defer { try? writing.close() }
        var copied = 0
        while true {
            try Task.checkCancellation()
            let piece = try read(reading, chunk) ?? Data()
            if piece.isEmpty { break }
            copied += piece.count
            guard copied <= total else { throw CocoaError(.fileReadCorruptFile) }
            try writing.write(contentsOf: piece)
            if total > 0 { progress(Double(copied) / Double(total)) }
        }
        guard copied == total else { throw CocoaError(.fileReadCorruptFile) }
    }
}
