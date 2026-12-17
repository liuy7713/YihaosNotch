import Foundation

/// Looks for pages of a TIFF whose picture isn't all in the file, as in a scan that was
/// cut short while it was copied. ImageIO says nothing and gives a black page for those.
/// (A picture that's there but scrambled can't be told from one that was meant.)
enum TIFFPages {
    enum Verdict: Equatable {
        /// Every page's picture is in the file; how many pages there are.
        case intact(pages: Int)
        /// The first page that isn't all there, counted from 1.
        case damaged(page: Int)
        /// It couldn't be read, or isn't laid out in a way this knows.
        case unknown
    }

    static func check(_ url: URL) throws -> Verdict {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .unknown }
        return try check(data)
    }

    /// Throws only when it's stopped.
    static func check(_ data: Data) throws -> Verdict {
        guard let reader = Reader(data), reader.firstDirectory != 0 else { return .unknown }
        var seen: Set<Int> = []
        var directory = reader.firstDirectory
        var number = 1
        var known = true
        // Each page's directory leads to the next one's; 0 ends it.
        while directory != 0 {
            try Task.checkCancellation()
            guard seen.insert(directory).inserted else { return .damaged(page: number) }
            guard let page = reader.page(at: directory) else { return .damaged(page: number) }
            switch page.state(size: data.count) {
            case .whole: break
            case .damaged: return .damaged(page: number)
            case .unclear: known = false
            }
            directory = page.next
            number += 1
        }
        return known ? .intact(pages: number - 1) : .unknown
    }

    private struct Page {
        enum State { case whole, damaged, unclear }

        /// Where the picture's parts are, strips or tiles, and how long each is.
        var offsets: [Int] = []
        var lengths: [Int] = []
        /// Its other numbers, by tag.
        var fields: [Int: [Int]] = [:]
        var next = 0

        private func field(_ tag: Int) -> Int? { fields[tag]?.first }
        private var compressed: Bool { field(259) ?? 1 != 1 }
        /// How many times over the parts cover the page: once per colour when each colour
        /// is kept apart.
        private var planes: Int { field(284) == 2 ? field(277) ?? 1 : 1 }

        func state(size: Int) -> State {
            // Each part has a length. With some over or missing, ImageIO may read others
            // from the wrong place, and says nothing of that either.
            guard offsets.count == lengths.count else { return .damaged }
            // The oldest JPEG scans keep their picture in a way of their own.
            guard !offsets.isEmpty else { return .unclear }
            var state = State.whole
            for (offset, length) in zip(offsets, lengths) {
                // Left out on purpose (blank map tiles), or not: it comes out black.
                if offset == 0, length == 0 {
                    state = .unclear
                } else if offset >= size || length > size - offset || (length == 0 && compressed) {
                    return .damaged
                }
            }
            guard let expected = expectedParts else { return .unclear }
            // Too few to reach the foot of the page: ImageIO fills the rest with whatever is
            // at the start of the file, and other readers with black.
            if offsets.count < expected { return .damaged }
            if offsets.count > expected || isShort { return .unclear }
            return state
        }

        /// How many parts cover the whole page; nil if it doesn't say enough to tell.
        private var expectedParts: Int? {
            guard let width = field(256), let height = field(257), width > 0, height > 0, planes > 0,
                  // Layers of a volume, each with parts of its own.
                  field(32997) ?? 1 == 1 else { return nil }
            func parts(_ length: Int, _ each: Int) -> Int { length / each + (length % each == 0 ? 0 : 1) }
            let count: Int
            if fields[322] != nil || fields[323] != nil {
                guard let across = field(322), let down = field(323), across > 0, down > 0 else { return nil }
                let (tiles, overflow) = parts(width, across).multipliedReportingOverflow(by: parts(height, down))
                guard !overflow else { return nil }
                count = tiles
            } else {
                // Without it, one strip holds the page.
                let rows = field(278) ?? height
                guard rows > 0 else { return nil }
                count = parts(height, rows)
            }
            let (total, overflow) = count.multipliedReportingOverflow(by: planes)
            return overflow ? nil : total
        }

        /// Uncompressed, and the lengths don't add up to the page's pixels.
        private var isShort: Bool {
            // YCbCr (6) may keep fewer colours than pixels.
            guard !compressed, fields[322] == nil, field(262) != 6,
                  let width = field(256), let height = field(257) else { return false }
            let samples = field(277) ?? 1
            let depths = fields[258] ?? [1]
            let bits = depths.count == samples ? depths.reduce(0, +) : (depths.first ?? 1) * samples
            let (rowBits, overflow) = width.multipliedReportingOverflow(by: bits)
            guard !overflow, rowBits > 0 else { return false }
            let (needed, tooMany) = (rowBits / 8).multipliedReportingOverflow(by: height)
            let (held, tooLong) = lengths.reduce((0, false)) { sum, length in
                let (total, overflow) = sum.0.addingReportingOverflow(length)
                return (total, sum.1 || overflow)
            }
            return tooMany || (!tooLong && held < needed)
        }
    }

    /// TIFF's numbers: either byte order, with 32-bit offsets or (BigTIFF) 64-bit ones.
    private struct Reader {
        let data: Data
        let littleEndian: Bool
        let big: Bool
        private(set) var firstDirectory = 0

        init?(_ data: Data) {
            guard data.count >= 16 else { return nil }
            self.data = data
            let order = [data[data.startIndex], data[data.startIndex + 1]]
            guard order == [0x49, 0x49] || order == [0x4D, 0x4D] else { return nil }
            littleEndian = order[0] == 0x49
            let low = Int(data[data.startIndex + 2]), high = Int(data[data.startIndex + 3])
            let version = littleEndian ? low | high << 8 : low << 8 | high
            guard version == 42 || version == 43 else { return nil }
            big = version == 43
            guard let first = number(at: big ? 8 : 4, bytes: big ? 8 : 4) else { return nil }
            firstDirectory = first
        }

        /// nil outside the file, or for a number no file could hold.
        func number(at offset: Int, bytes: Int) -> Int? {
            guard offset >= 0, offset <= data.count - bytes else { return nil }
            var value: UInt64 = 0
            for index in 0..<bytes {
                let byte = UInt64(data[data.startIndex + offset + (littleEndian ? bytes - 1 - index : index)])
                value = value << 8 | byte
            }
            return Int(exactly: value)
        }

        func page(at directory: Int) -> Page? {
            let countSize = big ? 8 : 2, entrySize = big ? 20 : 12, word = big ? 8 : 4
            guard let count = number(at: directory, bytes: countSize), count <= data.count / entrySize else { return nil }
            var page = Page()
            for index in 0..<count {
                let entry = directory + countSize + index * entrySize
                guard let tag = number(at: entry, bytes: 2) else { return nil }
                switch tag {
                // Strips' and tiles' offsets, then their lengths.
                case 273, 324:
                    guard let values = values(of: entry, word: word) else { return nil }
                    page.offsets += values
                case 279, 325:
                    guard let values = values(of: entry, word: word) else { return nil }
                    page.lengths += values
                // Width, height, bits, compression, kind of colour, samples, rows per strip,
                // colours apart, tile width and height, depth.
                case 256, 257, 258, 259, 262, 277, 278, 284, 322, 323, 32997:
                    page.fields[tag] = values(of: entry, word: word)
                default: break
                }
            }
            guard let next = number(at: directory + countSize + count * entrySize, bytes: word) else { return nil }
            page.next = next
            return page
        }

        /// An entry's numbers: beside it when they fit, otherwise where it points.
        private func values(of entry: Int, word: Int) -> [Int]? {
            guard let type = number(at: entry + 2, bytes: 2), let count = number(at: entry + 4, bytes: word) else { return nil }
            let size: Int
            switch type {
            case 3: size = 2
            case 4, 13: size = 4
            case 16, 18: size = 8
            default: return []
            }
            guard count <= data.count / size else { return nil }
            let inline = entry + 4 + word
            guard let start = count * size <= word ? inline : number(at: inline, bytes: word) else { return nil }
            guard start <= data.count - count * size else { return nil }
            var values: [Int] = []
            values.reserveCapacity(count)
            for index in 0..<count {
                guard let value = number(at: start + index * size, bytes: size) else { return nil }
                values.append(value)
            }
            return values
        }
    }
}
