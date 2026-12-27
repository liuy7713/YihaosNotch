import Foundation

/// A JPEG's picture by itself, byte for byte, to go into a PDF without being compressed again.
enum PlainJPEG {
    /// Leaves out what a file carries besides its picture: where and when it was taken, the
    /// caption, previews, and whatever follows it (a phone's second picture). Its colour
    /// profile stays. Nil for a file that's cut short, and for the kinds that not every PDF
    /// viewer reads alike: CMYK, RGB, 12 bits, lossless and arithmetic coding.
    static func picture(in file: Data) -> Data? {
        file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
            var plain = Data([0xFF, 0xD8]), at = 2, hasScan = false
            var channels: Int?, adobe: UInt8?
            while at + 1 < bytes.count, bytes[at] == 0xFF {
                let marker = bytes[at + 1]
                // Padding.
                if marker == 0xFF { at += 1; continue }
                if marker == 0xD9 {
                    guard hasScan, channels == 1 || adobe ?? 1 == 1 else { return nil }
                    return plain + [0xFF, 0xD9]
                }
                guard at + 4 <= bytes.count else { return nil }
                let end = at + 2 + (Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]))
                guard end >= at + 4, end <= bytes.count else { return nil }
                let body = bytes[(at + 4)..<end]
                switch marker {
                case 0xC0, 0xC1, 0xC2: // The size, and the channels.
                    guard channels == nil, let count = usualChannels(Array(body)) else { return nil }
                    channels = count
                case 0xC4, 0xDB, 0xDD, 0xDA: break // Tables, and the head of the picture's data.
                case 0xE2 where body.starts(with: Array("ICC_PROFILE\0".utf8)): break
                case 0xEE where body.starts(with: Array("Adobe".utf8)): // How the colours are stored.
                    guard body.count >= 12 else { return nil }
                    adobe = body[body.startIndex + 11]
                case 0xE0...0xEF, 0xFE:
                    at = end
                    continue
                default: return nil // Another way of coding.
                }
                plain.append(contentsOf: bytes[at..<end])
                at = end
                guard marker == 0xDA else { continue }
                guard channels != nil, let next = endOfData(bytes, from: at) else { return nil }
                plain.append(contentsOf: bytes[at..<next])
                (at, hasScan) = (next, true)
            }
            return nil
        }
    }

    /// 1 for grey and 3 for colour, at 8 bits each; nil for anything else.
    private static func usualChannels(_ frame: [UInt8]) -> Int? {
        // Bits, height and width in two bytes each, the number of channels, and three bytes for each.
        guard frame.count >= 6, frame[0] == 8, frame[1] | frame[2] != 0, frame[3] | frame[4] != 0 else { return nil }
        let count = Int(frame[5])
        guard count == 1 || count == 3, frame.count == 6 + count * 3 else { return nil }
        return count == 3 && [frame[6], frame[9], frame[12]] == Array("RGB".utf8) ? nil : count
    }

    /// Where the next marker is. Within a picture's data, FF is followed by 0, or by one of
    /// the marks that let a viewer pick up again after an error.
    private static func endOfData(_ bytes: UnsafeRawBufferPointer, from start: Int) -> Int? {
        guard let base = bytes.baseAddress else { return nil }
        var at = start
        while at < bytes.count, let found = memchr(base + at, 0xFF, bytes.count - at) {
            at = base.distance(to: UnsafeRawPointer(found))
            guard at + 1 < bytes.count else { return nil }
            switch bytes[at + 1] {
            case 0, 0xD0...0xD7: at += 2
            default: return at
            }
        }
        return nil
    }
}
