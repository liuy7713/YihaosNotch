import Foundation

/// Several MP3s put end to end in one file (a recorder's parts, a downloaded mix). The first may
/// begin with a note of its own length, and macOS then takes that for the whole file's.
enum JoinedMP3 {
    /// A copy in `folder` without that note, for macOS to read to its end; nil if `file` isn't
    /// one of these. (Of its own disk, a copy takes no time or room.)
    static func whole(_ file: URL, in folder: URL) throws -> URL? {
        guard file.pathExtension.lowercased() == "mp3", let data = try? Data(contentsOf: file, options: .alwaysMapped),
              let note = lengthNote(in: data) else { return nil }
        let copy = folder.appendingPathComponent(".\(UUID().uuidString).mp3")
        try FileManager.default.copyItem(at: file, to: copy)
        // As the original may be locked or read-only.
        try FileManager.default.setAttributes([.immutable: false, .posixPermissions: 0o600], ofItemAtPath: copy.path)
        let handle = try FileHandle(forWritingTo: copy)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(note))
        try handle.write(contentsOf: Data(count: 4))
        return copy
    }

    /// Where the note is, if there's more sound after what it counts.
    static func lengthNote(in data: Data) -> Int? {
        data.withUnsafeBytes { bytes in
            func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(bytes[at + $1]) } }
            /// Past the tags that begin or end an MP3.
            func sound(from start: Int) -> Int? {
                var at = start
                for _ in 0..<4 where at + 10 < bytes.count {
                    if bytes[at] == 0x54, bytes[at + 1] == 0x41, bytes[at + 2] == 0x47 { // "TAG"
                        at += 128
                    } else if bytes[at] == 0x49, bytes[at + 1] == 0x44, bytes[at + 2] == 0x33 { // "ID3"
                        at += 10 + (6..<10).reduce(0) { $0 << 7 | Int(bytes[at + $1] & 0x7F) }
                    }
                }
                guard at + 200 < bytes.count, bytes[at] == 0xFF, bytes[at + 1] & 0xE0 == 0xE0 else { return nil }
                return at
            }
            guard let first = sound(from: 0) else { return nil }
            // After the frame's four bytes and what stereo and MPEG version make of the next: 9 to 32.
            for at in [first + 13, first + 21, first + 36] {
                guard [0x58696E67, 0x496E666F].contains(number(at)) else { continue } // "Xing", "Info"
                let says = number(at + 4)
                guard says & 2 != 0 else { return nil }
                let length = number(at + (says & 1 != 0 ? 12 : 8))
                return length > 0 && sound(from: first + length) != nil ? at : nil
            }
            return nil
        }
    }
}
