import CoreGraphics
import PDFKit

/// Where a page's own text stands clear of its pictures. It needn't be read from a
/// picture of the page, which would only add misread copies of it.
enum TypedText {
    /// A box for each character with no picture behind or in front of it, in the page's
    /// coordinates. None when it isn't certain where the pictures are.
    static func clearOfPictures(on page: PDFPage) -> [CGRect] {
        guard let pictures = pictures(on: page) else { return [] }
        let text = (page.string ?? "") as NSString
        return (0..<text.length).compactMap { index in
            let box = page.characterBounds(at: index)
            guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite,
                  box.minX.isFinite, box.minY.isFinite else { return nil }
            // Smooth edges reach a little past the box.
            let whole = box.insetBy(dx: -1, dy: -1)
            return pictures.contains { $0.intersects(whole) } ? nil : whole
        }
    }

    /// Where the page draws its pictures, also from inside its forms.
    private static func pictures(on page: PDFPage) -> [CGRect]? {
        // Stamps and notes may hold pictures of their own.
        guard page.annotations.allSatisfy({ $0.type == "Link" || $0.type == "Widget" }),
              let page = page.pageRef, let table = CGPDFOperatorTableCreate() else { return nil }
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
        let finder = Finder(table)
        finder.scan(CGPDFContentStreamCreateWithPage(page))
        return finder.certain ? finder.found : nil
    }

    private final class Finder {
        private(set) var found: [CGRect] = []
        private(set) var certain = true
        private let table: CGPDFOperatorTableRef
        private var place = CGAffineTransform.identity
        private var saved: [CGAffineTransform] = []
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
            if saved.count < 1000 { saved.append(place) } else { certain = false }
        }

        func restore() { if let last = saved.popLast() { place = last } }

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
            var name: UnsafePointer<CChar>?
            let content = CGPDFScannerGetContentStream(scanner)
            var stream: CGPDFStreamRef?
            var kind: UnsafePointer<CChar>?
            guard drawn < 5000, CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(content, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &kind), let kind else {
                certain = false
                return
            }
            guard String(cString: kind) == "Form" else {
                found.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(place))
                return
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            // Without its own, a form uses the page's, which this doesn't follow.
            guard depth < 4, let resources else { certain = false; return }
            let before = (place, saved)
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
            (place, saved) = before
        }
    }
}
