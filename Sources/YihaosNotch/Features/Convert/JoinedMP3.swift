import Foundation

/// Several MP3s put end to end in one file (a recorder's parts, a downloaded mix). The first may
/// begin with a note of its own length, and macOS then takes that for the whole file's.
struct JoinedMP3: Equatable {
    /// Where that note is, if macOS reads on without it: more of the same sound follows what it counts.
    var note: Int?
    /// How long all the sound in the file is. macOS may still stop before its end: where the sound
    /// is of another kind, or after much that isn't sound.
    var seconds: Double
    /// Where the sound changes to another kind, how long the shortest stretch of one kind is.
    var shortest: Double?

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

    /// What to say when what was made, so many seconds of it, lacks some.
    func missing(from made: Double) -> ConvertNote? {
        // A few pieces of sound may be damaged, or too short to hear. But where it changes to another
        // kind macOS stops, and what's left out may be a whole recording, however short.
        guard made.isFinite, seconds - made > min(1, (shortest ?? 2) / 2) else { return nil }
        func time(_ seconds: Double) -> String { Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond)) }
        let (first, all) = (time(made), time(seconds))
        return .init(kind: .incomplete, text: (first == all ? "The very end couldn't be converted." : "Only the first \(first) of \(all) could be converted.")
            + " It may be several recordings in one file.")
    }

    /// The notes of most programs, with how many bytes there are after how many frames; either may be left out.
    private static let marks = [Array("Xing".utf8), Array("Info".utf8), Array(vbri)]
    /// The one of Fraunhofer's, always at the same place.
    private static let vbri = "VBRI".utf8

    /// Nil for the usual case: a file with a note that counts all there is. Only one that has more
    /// sound than that, or less, or no such note, is gone through to its end.
    static func look(at file: URL) throws -> JoinedMP3? {
        guard file.pathExtension.lowercased() == "mp3", let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var bytes = try Bytes(handle)
        guard let first = try sound(from: 0, in: &bytes), let frame = try frame(at: first, in: &bytes) else { return nil }
        var whole: Int?
        if let (note, length) = try note(in: frame, at: first, of: &bytes), let length {
            let end = first + length
            // One that counts more than there is can't be right: the file was cut short, and may go on
            // with another.
            if end > first, end <= bytes.count {
                guard let next = try nextSound(from: end, in: &bytes) else { return nil }
                // What it counts has to be whole frames up to there, or the note is left alone.
                var at = first
                while at < end, let one = try Self.frame(at: at, in: &bytes), one.isLike(frame) { at += one.length }
                if at == end, next.isLike(frame) { whole = note }
            }
        }
        let stretches = try stretches(from: first, in: &bytes).map(\.seconds)
        return JoinedMP3(note: whole, seconds: stretches.reduce(0, +), shortest: stretches.count > 1 ? stretches.min() : nil)
    }

    /// Where the note is, and how many bytes it counts, if it says.
    private static func note(in frame: Frame, at first: Int, of bytes: inout Bytes) throws -> (at: Int, length: Int?)? {
        for at in [first + frame.note, first + 36] {
            guard let note = try bytes.at(at, 16), marks.contains(Array(note.prefix(4))) else { continue }
            func number(_ at: Int) -> Int { note.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
            if note.starts(with: vbri) { return (at, number(10)) }
            let says = number(4)
            return (at, says & 2 == 0 ? nil : number(says & 1 != 0 ? 12 : 8))
        }
        return nil
    }

    /// The sound that follows, past tags and anything else.
    private static func nextSound(from start: Int, in bytes: inout Bytes) throws -> Frame? {
        var at = start
        while let next = try sound(from: at, in: &bytes) {
            if let found = try frames(at: next, in: &bytes) { return found }
            guard let mark = try bytes.next(0xFF, after: next) else { return nil }
            at = mark
        }
        return nil
    }

    /// All the sound from `start` on, past whatever isn't sound, however long that is: how long there
    /// is of one kind before another comes.
    private static func stretches(from start: Int, in bytes: inout Bytes) throws -> [(kind: Frame, seconds: Double)] {
        var at = start, found: [(kind: Frame, seconds: Double)] = []
        while let next = try sound(from: at, in: &bytes) {
            at = next
            if let kind = try frames(at: at, in: &bytes) {
                if found.last?.kind.isLike(kind) != true { found.append((kind, 0)) }
                while let one = try frame(at: at, in: &bytes), one.isLike(kind), at + one.length <= bytes.count {
                    found[found.count - 1].seconds += one.seconds
                    at += one.length
                }
            } else {
                guard let mark = try bytes.next(0xFF, after: at) else { break }
                at = mark
            }
        }
        return found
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
        let seconds: Double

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
                     note: 4 + (isFirst ? (isMono ? 17 : 32) : (isMono ? 9 : 17)),
                     seconds: (isFirst ? 1152 : 576) / Double(samples))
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
