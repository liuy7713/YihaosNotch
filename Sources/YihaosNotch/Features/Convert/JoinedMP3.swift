import Foundation

/// Several MP3s put end to end in one file (a recorder's parts, a downloaded mix). The first may
/// begin with a note of its own length, and macOS then takes that for the whole file's.
enum JoinedMP3 {
    enum Kind: Equatable {
        /// Nothing of the kind, or it can't be told for certain: read as it is.
        case ordinary
        /// More of the same sound follows what the note at this offset counts. If it `changes`, a
        /// later part was recorded differently: macOS stops there, and reads nothing after it either.
        case joined(note: Int, changes: Bool)
        /// More sound follows, but recorded differently: macOS can't go on with it.
        case mixed
    }

    /// A copy in `folder` without that note, for macOS to read to its end. Only the copy, a new file
    /// with the same contents, is ever written to: `file` may be a link.
    static func copy(of file: URL, without note: Int, in folder: URL) throws -> URL {
        let copy = folder.appendingPathComponent(".\(UUID().uuidString).mp3")
        do {
            try Staging.chunkedCopy(file, to: copy) { _ in }
            let handle = try FileHandle(forUpdating: copy)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(note))
            // Unless it was replaced meanwhile.
            guard let mark = try handle.read(upToCount: 4), marks.contains(Array(mark)) else { throw CocoaError(.fileReadCorruptFile) }
            try handle.seek(toOffset: UInt64(note))
            try handle.write(contentsOf: Data(count: 4))
        } catch {
            // Asked before the copy goes, which makes room again.
            let failure = WholeFile.failure(in: folder, named: file.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            throw error is CancellationError ? error : failure
        }
        return copy
    }

    private static let marks = [Array("Xing".utf8), Array("Info".utf8)]

    static func kind(of file: URL) throws -> Kind {
        guard file.pathExtension.lowercased() == "mp3", let handle = try? FileHandle(forReadingFrom: file) else { return .ordinary }
        defer { try? handle.close() }
        var bytes = try Bytes(handle)
        guard let first = try sound(from: 0, in: &bytes), let frame = try frame(at: first, in: &bytes),
              let note = try bytes.at(first + frame.note, 16), marks.contains(Array(note.prefix(4))) else { return .ordinary }
        func number(_ at: Int) -> Int { note.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
        // How many frames comes before how many bytes; either may be left out.
        let says = number(4)
        guard says & 2 != 0 else { return .ordinary }
        let end = first + number(says & 1 != 0 ? 12 : 8)
        // The usual case: it counts all there is.
        guard end > first, end < bytes.count, let next = try sound(from: end, in: &bytes),
              let follows = try frames(at: next, in: &bytes) else { return .ordinary }
        // And what it counts has to be whole frames up to there.
        var at = first
        while at < end {
            guard let one = try Self.frame(at: at, in: &bytes), one.isLike(frame) else { return .ordinary }
            at += one.length
        }
        guard at == end else { return .ordinary }
        guard follows.isLike(frame) else { return .mixed }
        return .joined(note: first + frame.note, changes: try changes(from: next, unlike: frame, in: &bytes))
    }

    /// Whether sound of another kind comes anywhere after `start`. Like macOS, it goes on past
    /// whatever isn't sound, however long that is.
    private static func changes(from start: Int, unlike frame: Frame, in bytes: inout Bytes) throws -> Bool {
        var at = start
        while true {
            if let one = try Self.frame(at: at, in: &bytes), one.isLike(frame) {
                at += one.length
                continue
            }
            guard let next = try sound(from: at, in: &bytes) else { return false }
            if next > at {
                at = next
            } else if let other = try frames(at: at, in: &bytes) {
                if !other.isLike(frame) { return true }
                at += other.length
            } else {
                guard let mark = try bytes.next(0xFF, after: at) else { return false }
                at = mark
            }
        }
    }

    /// The first of three whole frames in a row: a single one may be anything that happens to look
    /// like it.
    private static func frames(at start: Int, in bytes: inout Bytes) throws -> Frame? {
        guard let first = try frame(at: start, in: &bytes) else { return nil }
        var at = start
        for _ in 0..<3 {
            guard let one = try frame(at: at, in: &bytes), one.isLike(first), at + one.length <= bytes.count else { return nil }
            at += one.length
        }
        return first
    }

    /// Past the tags that begin or end an MP3; nil at the end of the file.
    private static func sound(from start: Int, in bytes: inout Bytes) throws -> Int? {
        var at = start
        for _ in 0..<4 {
            guard let head = try bytes.at(at, 10).map(Array.init) else { return nil }
            if head.starts(with: "TAG".utf8) {
                at += 128
            } else if head.starts(with: "ID3".utf8) {
                at += 10 + head[6...].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
            } else { break }
        }
        return at
    }

    /// One piece of sound, from the four bytes it begins with.
    private struct Frame {
        let length: Int
        /// Which MPEG, how many samples a second, and one channel or two.
        let version: Int, rate: Int, isMono: Bool
        /// Where the first one of a file may have the note.
        let note: Int

        func isLike(_ other: Frame) -> Bool { version == other.version && rate == other.rate && isMono == other.isMono }
    }

    private static func frame(at offset: Int, in bytes: inout Bytes) throws -> Frame? {
        guard let head = try bytes.at(offset, 4).map(Array.init), head[0] == 0xFF, head[1] & 0xE0 == 0xE0 else { return nil }
        // 3 is MPEG-1, 2 MPEG-2, 0 MPEG-2.5. Of the layers, 1 is the third.
        let version = Int(head[1] >> 3 & 3), layer = head[1] >> 1 & 3
        let bits = Int(head[2] >> 4), rate = Int(head[2] >> 2 & 3)
        guard version != 1, layer == 1, (1...14).contains(bits), rate < 3 else { return nil }
        let isFirst = version == 3
        let kilobits = (isFirst ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
            : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160])[bits - 1]
        let samples = [44_100, 48_000, 32_000][rate] / (isFirst ? 1 : version == 2 ? 2 : 4)
        let isMono = head[3] >> 6 == 3
        return Frame(length: (isFirst ? 144 : 72) * kilobits * 1000 / samples + Int(head[2] >> 1 & 1), version: version, rate: rate, isMono: isMono,
                     note: 4 + (isFirst ? (isMono ? 17 : 32) : (isMono ? 9 : 17)))
    }

    /// A file read a little at a time, however long it is.
    private struct Bytes {
        let count: Int
        private let handle: FileHandle
        private var start = 0, piece: [UInt8] = []

        init(_ handle: FileHandle) throws {
            self.handle = handle
            count = Int(try handle.seekToEnd())
        }

        /// Nil past the end.
        mutating func at(_ offset: Int, _ length: Int) throws -> ArraySlice<UInt8>? {
            guard offset >= 0, offset + length <= count else { return nil }
            if offset < start || offset + length > start + piece.count {
                try Task.checkCancellation()
                try handle.seek(toOffset: UInt64(offset))
                piece = try autoreleasepool { [UInt8](try handle.read(upToCount: 1 << 17) ?? Data()) }
                start = offset
            }
            guard offset + length <= start + piece.count else { return nil }
            return piece[(offset - start)..<(offset - start + length)]
        }

        /// Where the next `byte` is.
        mutating func next(_ byte: UInt8, after offset: Int) throws -> Int? {
            var at = offset + 1
            while try self.at(at, 1) != nil {
                if let found = piece[(at - start)...].firstIndex(of: byte) { return start + found }
                at = start + piece.count
            }
            return nil
        }
    }
}
