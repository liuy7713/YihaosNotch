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

    /// Every page a file lists, in turn.
    struct Scan {
        fileprivate(set) var states: [State] = []
        /// Pages from 0 that are smaller copies of another by the file's own word, as cameras,
        /// Photoshop and map programs add. Never all of them, nor one as large as the rest.
        fileprivate(set) var previews: Set<Int> = []
        /// The pages marked as such in the way ImageIO knows, and the byte that says so.
        fileprivate(set) var marks: [Int: Int] = [:]
        /// The list of pages stops short, or goes round.
        fileprivate(set) var isCutShort = false

        /// Goes by every page but those `leftOut`.
        func verdict(leavingOut leftOut: Set<Int> = []) -> Verdict {
            let kept = states.indices.filter { !leftOut.contains($0) }
            if let damaged = kept.first(where: { states[$0] == .damaged }) { return .damaged(page: damaged + 1) }
            if isCutShort { return .damaged(page: states.count + 1) }
            return kept.contains { states[$0] == .unclear } ? .unknown : .intact(pages: kept.count)
        }
    }

    enum State { case whole, damaged, unclear }

    /// nil if it isn't a TIFF this knows. Throws only when it's stopped.
    static func read(_ data: Data) throws -> Scan? {
        guard let reader = Reader(data), reader.firstDirectory != 0 else { return nil }
        var scan = Scan()
        var seen: Set<Int> = []
        var pages: [Page] = []
        var directory = reader.firstDirectory
        // No two lists share a place in the file, so all of them together fit in it. (Short ones may.)
        var room = data.count + 1 << 20
        // Each page's directory leads to the next one's; 0 ends it.
        while directory != 0 {
            try Task.checkCancellation()
            guard seen.insert(directory).inserted, let page = reader.page(at: directory, room: &room) else {
                // Lists that lie over each other: not laid out as this knows.
                if room < 0 { return nil }
                scan.isCutShort = true
                break
            }
            scan.states.append(page.state(size: data.count, header: reader.big ? 16 : 8))
            scan.marks[pages.count] = page.mark
            pages.append(page)
            directory = page.next
        }
        if let full = pages.filter({ !$0.isPreview }).compactMap(\.area).max() {
            scan.previews = Set(pages.indices.filter { pages[$0].isPreview && pages[$0].area.map { $0 < full } == true })
        }
        return scan
    }

    /// The same file with none of its pages marked as a copy, so that ImageIO gives them all.
    static func unmarked(_ data: Data, _ scan: Scan) -> Data {
        var data = data
        for byte in scan.marks.values { data[data.startIndex + byte] &= 0xFE }
        return data
    }

    private struct Page {
        /// Where the picture's parts are, strips or tiles, and how long each is.
        var offsets: [Int] = []
        var lengths: [Int] = []
        /// Its other numbers, by tag.
        var fields: [Int: [Int]] = [:]
        var next = 0
        /// "A smaller copy", said the new way or the old, and where the new way says it.
        var isPreview = false
        var mark: Int?
        var area: Int? { field(256).flatMap { width in field(257).flatMap { Self.product(width, $0) } } }

        private func field(_ tag: Int) -> Int? { fields[tag]?.first }
        private var compressed: Bool { field(259) ?? 1 != 1 }
        /// How many times over the parts cover the page: once per colour when each colour
        /// is kept apart.
        private var planes: Int { field(284) == 2 ? field(277) ?? 1 : 1 }

        func state(size: Int, header: Int) -> State {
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
                } else if offset < header {
                    // The file's own first bytes, not a picture.
                    return .damaged
                } else if offset >= size || length > size - offset || (length == 0 && compressed) {
                    return .damaged
                }
            }
            // A number that's there but can't be read isn't the same as one left out.
            guard !fields.values.contains(where: \.isEmpty), let layout else { return .unclear }
            // Too few to reach the foot of the page: ImageIO fills the rest with whatever is
            // at the start of the file, and other readers with black.
            if offsets.count < layout.parts { return .damaged }
            if offsets.count > layout.parts { return .unclear }
            // How much a compressed part comes to isn't known until it's read.
            if compressed { return state }
            guard let sizes = planeSizes(layout) else { return .unclear }
            for (index, (offset, length)) in zip(offsets, lengths).enumerated() where offset != 0 || length != 0 {
                let plane = sizes[index / layout.partsPerPlane]
                let isLast = index % layout.partsPerPlane == layout.partsPerPlane - 1
                let needed = isLast ? plane.last : plane.each
                guard length < needed else { continue }
                // ImageIO reads on into whatever follows, or leaves it black. Some old
                // programs give no length at all, and those it reads as they were meant.
                if length > 0 || needed > size - offset { return .damaged }
                state = .unclear
            }
            return state
        }

        /// How the page is divided: strips as wide as it is, or tiles.
        private struct Layout {
            /// A part's width and height in pixels. A strip at the foot of the page may be
            /// shorter; tiles there are padded.
            let width: Int, rows: Int, lastRows: Int
            let partsPerPlane: Int
            let parts: Int
        }

        /// nil if it doesn't say enough to tell.
        private var layout: Layout? {
            guard let width = field(256), let height = field(257), width > 0, height > 0, planes > 0,
                  // Layers of a volume, each with parts of its own.
                  field(32997) ?? 1 == 1 else { return nil }
            func parts(_ length: Int, _ each: Int) -> Int { length / each + (length % each == 0 ? 0 : 1) }
            if fields[322] != nil || fields[323] != nil {
                guard let across = field(322), let down = field(323), across > 0, down > 0,
                      let count = Self.product(parts(width, across), parts(height, down)),
                      let total = Self.product(count, planes) else { return nil }
                return Layout(width: across, rows: down, lastRows: down, partsPerPlane: count, parts: total)
            }
            // Without it, one strip holds the page.
            let rows = min(field(278) ?? height, height)
            guard rows > 0 else { return nil }
            let count = parts(height, rows)
            guard let total = Self.product(count, planes) else { return nil }
            return Layout(width: width, rows: rows, lastRows: height - rows * (count - 1), partsPerPlane: count, parts: total)
        }

        /// The bytes an uncompressed part takes, and the last one, for each plane; nil if
        /// that can't be told. The file's numbers may be anything, so sums that overflow
        /// count as not telling.
        private func planeSizes(_ layout: Layout) -> [(each: Int, last: Int)]? {
            // YCbCr (6) keeps fewer colours than pixels unless it says otherwise.
            if field(262) == 6, fields[530] != [1, 1] { return nil }
            let samples = field(277) ?? 1
            let depths = fields[258] ?? [1]
            // One depth may stand for all.
            guard samples > 0, depths.count == samples || depths.count == 1,
                  depths.allSatisfy({ (1...64).contains($0) }) else { return nil }
            func sizes(bits: Int?) -> (each: Int, last: Int)? {
                guard let bits, let rowBits = Self.product(layout.width, bits) else { return nil }
                // Every row starts on a new byte.
                let row = rowBits / 8 + (rowBits % 8 == 0 ? 0 : 1)
                guard let each = Self.product(row, layout.rows), let last = Self.product(row, layout.lastRows) else { return nil }
                return (each, last)
            }
            // As many as there are parts at most, which are all in the file.
            if planes > 1 {
                var all: [(each: Int, last: Int)] = []
                for plane in 0..<planes {
                    guard let size = sizes(bits: depths.count == 1 ? depths[0] : depths[plane]) else { return nil }
                    all.append(size)
                }
                return all
            }
            // All colours together, or a plane of the only one.
            let bits = depths.count == 1 ? Self.product(depths[0], samples) : depths.reduce(0, +)
            return sizes(bits: bits).map { [$0] }
        }

        private static func product(_ a: Int, _ b: Int) -> Int? {
            let (value, overflow) = a.multipliedReportingOverflow(by: b)
            return overflow ? nil : value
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

        func page(at directory: Int, room: inout Int) -> Page? {
            let countSize = big ? 8 : 2, entrySize = big ? 20 : 12, word = big ? 8 : 4
            guard let count = number(at: directory, bytes: countSize), count <= data.count / entrySize else { return nil }
            var page = Page()
            var old: Int?
            for index in 0..<count {
                let entry = directory + countSize + index * entrySize
                guard let tag = number(at: entry, bytes: 2) else { return nil }
                if let (_, size, count) = place(of: entry, word: word) { room -= size * count }
                guard room >= 0 else { return nil }
                switch tag {
                // What kind of page it is, and the same as older programs say it.
                case 254:
                    guard let kind = values(of: entry, word: word)?.first else { break }
                    old = 0
                    page.isPreview = kind & 1 == 1
                    if page.isPreview, let (start, size, _) = place(of: entry, word: word) {
                        page.mark = littleEndian ? start : start + size - 1
                    }
                case 255: old = old ?? values(of: entry, word: word)?.first
                // Strips' and tiles' offsets, then their lengths.
                case 273, 324:
                    guard let values = values(of: entry, word: word) else { return nil }
                    page.offsets += values
                case 279, 325:
                    guard let values = values(of: entry, word: word) else { return nil }
                    page.lengths += values
                // Width, height, bits, compression, kind of colour, samples, rows per strip,
                // colours apart, tile width and height, YCbCr's sharing of colours, depth.
                case 256, 257, 258, 259, 262, 277, 278, 284, 322, 323, 530, 32997:
                    page.fields[tag] = values(of: entry, word: word) ?? []
                default: break
                }
            }
            guard let next = number(at: directory + countSize + count * entrySize, bytes: word) else { return nil }
            page.next = next
            if old == 2 { page.isPreview = true }
            return page
        }

        /// Where an entry's numbers are, how long each is and how many: beside it when they
        /// fit, otherwise where it points. None of a kind that isn't whole numbers.
        private func place(of entry: Int, word: Int) -> (start: Int, size: Int, count: Int)? {
            guard let type = number(at: entry + 2, bytes: 2), let count = number(at: entry + 4, bytes: word) else { return nil }
            let size: Int
            switch type {
            case 3: size = 2
            case 4, 13: size = 4
            case 16, 18: size = 8
            default: return (entry, 1, 0)
            }
            guard count <= data.count / size else { return nil }
            let inline = entry + 4 + word
            guard let start = count * size <= word ? inline : number(at: inline, bytes: word) else { return nil }
            guard start <= data.count - count * size else { return nil }
            return (start, size, count)
        }

        private func values(of entry: Int, word: Int) -> [Int]? {
            guard let (start, size, count) = place(of: entry, word: word) else { return nil }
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
