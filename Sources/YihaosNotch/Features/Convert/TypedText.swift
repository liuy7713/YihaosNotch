import CoreGraphics
import PDFKit

/// A page's own text, in the lines that stand clear of its pictures and the ones that
/// don't. The clear ones needn't be read from a picture of the page, which would only add
/// misread copies of them.
struct TypedText {
    /// The lines clear of every picture. None when it isn't certain where those are.
    private(set) var apart = ""
    /// A box for each character of them, in the page's coordinates.
    private(set) var boxes: [CGRect] = []
    /// The other lines.
    private(set) var seen = ""
    /// How many pixels a point the sharpest picture on the page has, when pictures are all there
    /// is to see: drawn any larger, the page shows nothing more. Nil when it isn't certain.
    private(set) var sharpest: CGFloat?

    init(on page: PDFPage) {
        let (pictures, sharpest) = Self.pictures(on: page)
        self.sharpest = sharpest
        let text = (page.string ?? "") as NSString
        var apart: [String] = [], seen: [String] = [], covered: [CGRect] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, range, _, _ in
            guard let line, line.contains(where: { !$0.isWhitespace }) else { return }
            // All of a line or none: half of one would be taken for another.
            if let pictures, let boxes = Self.boxes(range, on: page, text: text, clearOf: pictures) {
                apart.append(line)
                covered += boxes
            } else {
                seen.append(line)
            }
        }
        boxes = covered
        self.apart = apart.joined(separator: "\n")
        self.seen = seen.joined(separator: "\n")
    }

    private static func boxes(_ line: NSRange, on page: PDFPage, text: NSString, clearOf pictures: [CGRect]) -> [CGRect]? {
        var boxes: [CGRect] = []
        var next = line.location
        while next < NSMaxRange(line) {
            let range = text.rangeOfComposedCharacterSequence(at: next), character = text.substring(with: range)
            next = NSMaxRange(range)
            if character.allSatisfy(\.isWhitespace) { continue }
            // Not `characterBounds(at:)`, which doesn't count line breaks as `string` does.
            // Letters joined into one come together.
            guard let selection = page.selection(for: range), selection.string?.contains(character) == true else { return nil }
            let box = selection.bounds(for: page)
            guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite,
                  box.minX.isFinite, box.minY.isFinite else { return nil }
            // Smooth edges reach a little past the box.
            let whole = box.insetBy(dx: -1, dy: -1)
            guard !pictures.contains(where: { $0.intersects(whole) }) else { return nil }
            boxes.append(whole)
        }
        return boxes
    }

    /// Where the page draws its pictures, also from inside its forms, and where it has
    /// notes, stamps and signatures, which may be pictures too. Nil when it isn't certain. And
    /// how sharp they are, as `sharpest` says.
    private static func pictures(on page: PDFPage) -> (places: [CGRect]?, sharpest: CGFloat?) {
        let notes = page.annotations.filter { $0.type != "Link" }.map(\.bounds)
        // A link can have words of its own too.
        let hasNoNotes = page.annotations.isEmpty
        guard let page = page.pageRef, let table = CGPDFOperatorTableCreate() else { return (nil, nil) }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in Finder.from(info).save() }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in Finder.from(info).restore() }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in Finder.from(info).move(scanner) }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in Finder.from(info).draw(scanner) }
        // A picture written straight into the page, or an area filled with a pattern,
        // which may hold one: not followed.
        for unfollowed in ["EI", "scn", "SCN"] {
            CGPDFOperatorTableSetCallback(table, unfollowed) { scanner, info in
                Finder.from(info).unfollowed(scanner)
            }
        }
        // Lines, areas and shadings: sharp at any size, and they may be letters. So may a shape a
        // picture is cut to, unless it's a rectangle.
        for painted in ["f", "F", "f*", "B", "B*", "b", "b*", "S", "s", "sh", "l", "c", "v", "y"] {
            CGPDFOperatorTableSetCallback(table, painted) { _, info in Finder.from(info).paint() }
        }
        // So is text, but for what a scanner hides behind its picture.
        for written in ["Tj", "TJ", "'", "\""] {
            CGPDFOperatorTableSetCallback(table, written) { _, info in Finder.from(info).write() }
        }
        CGPDFOperatorTableSetCallback(table, "Tr") { scanner, info in Finder.from(info).setTextMode(scanner) }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in Finder.from(info).setFont(scanner) }
        CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in Finder.from(info).setState(scanner) }
        let finder = Finder(table)
        finder.scan(CGPDFContentStreamCreateWithPage(page))
        guard finder.certain else { return (nil, nil) }
        return (finder.found + notes, finder.isOnlyPictures && hasNoNotes ? finder.sharpest : nil)
    }

    private final class Finder {
        private(set) var found: [CGRect] = []
        private(set) var certain = true
        private(set) var isOnlyPictures = true
        private(set) var sharpest: CGFloat?
        private struct TextState {
            var isHidden = false
            /// Whether the font is known to be one that can be hidden.
            var fontHides = false
        }

        private let table: CGPDFOperatorTableRef
        private var place = CGAffineTransform.identity
        private var text = TextState()
        private var saved: [(place: CGAffineTransform, text: TextState)] = []
        private var depth = 0
        private var drawn = 0

        init(_ table: CGPDFOperatorTableRef) { self.table = table }

        static func from(_ info: UnsafeMutableRawPointer?) -> Finder {
            Unmanaged<Finder>.fromOpaque(info!).takeUnretainedValue()
        }

        func scan(_ content: CGPDFContentStreamRef) {
            let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(self).toOpaque())
            if !CGPDFScannerScan(scanner) { certain = false }
            CGPDFScannerRelease(scanner)
            CGPDFContentStreamRelease(content)
        }

        func save() {
            // A damaged page could go on for ever.
            if saved.count < 1000 { saved.append((place, text)) } else { certain = false }
        }

        func restore() { if let last = saved.popLast() { (place, text) = last } }

        func paint() { isOnlyPictures = false }

        func write() { if !text.isHidden || !text.fontHides { isOnlyPictures = false } }

        func setTextMode(_ scanner: CGPDFScannerRef) {
            var mode: CGPDFInteger = 0
            text.isHidden = CGPDFScannerPopInteger(scanner, &mode) && mode == 3
        }

        /// The letters of a Type 3 font are drawings, which macOS shows even as hidden text.
        func setFont(_ scanner: CGPDFScannerRef) {
            var size: CGPDFReal = 0
            var font: CGPDFDictionaryRef?
            var kind: UnsafePointer<CChar>?
            text.fontHides = CGPDFScannerPopNumber(scanner, &size)
                && Self.resource("Font", scanner).map { CGPDFObjectGetValue($0, .dictionary, &font) } == true
                && font.map { CGPDFDictionaryGetName($0, "Subtype", &kind) } == true
                && kind.map { String(cString: $0) != "Type3" } == true
        }

        /// A page can also show its pictures through a mask that's drawn, or set a font this way.
        func setState(_ scanner: CGPDFScannerRef) {
            var state: CGPDFDictionaryRef?
            var mask: CGPDFObjectRef?, font: CGPDFObjectRef?
            var none: UnsafePointer<CChar>?
            guard let object = Self.resource("ExtGState", scanner), CGPDFObjectGetValue(object, .dictionary, &state), let state,
                  !CGPDFDictionaryGetObject(state, "Font", &font) else { isOnlyPictures = false; return }
            guard CGPDFDictionaryGetObject(state, "SMask", &mask), let mask else { return }
            if !(CGPDFObjectGetValue(mask, .name, &none) && none.map { String(cString: $0) } == "None") { isOnlyPictures = false }
        }

        /// What the name that comes next stands for.
        private static func resource(_ kind: String, _ scanner: CGPDFScannerRef) -> CGPDFObjectRef? {
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return nil }
            return CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), kind, name)
        }

        func move(_ scanner: CGPDFScannerRef) {
            var numbers = [CGPDFReal](repeating: 0, count: 6)
            for index in (0..<6).reversed() where !CGPDFScannerPopNumber(scanner, &numbers[index]) {
                certain = false
                return
            }
            place = CGAffineTransform(a: numbers[0], b: numbers[1], c: numbers[2], d: numbers[3],
                                      tx: numbers[4], ty: numbers[5]).concatenating(place)
        }

        func unfollowed(_ scanner: CGPDFScannerRef) {
            // A picture is a stream and a pattern has a name; plain colours are numbers.
            var name: UnsafePointer<CChar>?
            var picture: CGPDFStreamRef?
            if CGPDFScannerPopName(scanner, &name) || CGPDFScannerPopStream(scanner, &picture) { certain = false }
        }

        func draw(_ scanner: CGPDFScannerRef) {
            drawn += 1
            let content = CGPDFScannerGetContentStream(scanner)
            var stream: CGPDFStreamRef?
            var kind: UnsafePointer<CChar>?
            guard drawn < 5000, let object = Self.resource("XObject", scanner),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &kind), let kind else {
                certain = false
                return
            }
            guard String(cString: kind) == "Form" else {
                found.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(place))
                measure(dictionary)
                return
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            // Without its own, a form uses the page's, which this doesn't follow.
            guard depth < 4, let resources else { certain = false; return }
            let before = (place, saved, text)
            var matrix: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &matrix), let matrix {
                var numbers = [CGPDFReal](repeating: 0, count: 6)
                for index in 0..<6 where !CGPDFArrayGetNumber(matrix, index, &numbers[index]) { certain = false }
                place = CGAffineTransform(a: numbers[0], b: numbers[1], c: numbers[2], d: numbers[3],
                                          tx: numbers[4], ty: numbers[5]).concatenating(place)
            }
            saved = []
            depth += 1
            scan(CGPDFContentStreamCreateWithStream(stream, resources, content))
            depth -= 1
            (place, saved, text) = before
        }

        /// A picture's pixels a point, or those of its mask, which may be the sharper: some
        /// scanners keep the letters there.
        private func measure(_ picture: CGPDFDictionaryRef) {
            let across = hypot(place.a, place.b), up = hypot(place.c, place.d)
            // A skewed one has its rows closer together than its sides tell. (The numbers of a turned
            // one are rounded.)
            guard across > 0, up > 0, abs(place.a * place.c + place.b * place.d) < across * up / 100 else {
                isOnlyPictures = false
                return
            }
            var layers = [picture]
            for key in ["SMask", "Mask"] {
                var mask: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(picture, key, &mask), let mask, let layer = CGPDFStreamGetDictionary(mask) { layers.append(layer) }
            }
            for layer in layers {
                var width: CGPDFInteger = 0, height: CGPDFInteger = 0
                guard CGPDFDictionaryGetInteger(layer, "Width", &width), CGPDFDictionaryGetInteger(layer, "Height", &height),
                      width > 0, height > 0 else { isOnlyPictures = false; return }
                sharpest = max(sharpest ?? 0, CGFloat(width) / across, CGFloat(height) / up)
            }
        }
    }
}
