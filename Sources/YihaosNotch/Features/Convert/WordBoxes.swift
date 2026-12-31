import Foundation

/// Word writes a text box twice, for newer and older programs, and macOS's text system reads both.
enum WordBoxes {
    /// A copy of `file` in `folder` without the older ones, given its main part; nil if it has none,
    /// or can't be changed (then its boxes come out twice, which is better than not at all).
    static func withoutRepeats(_ main: Data, of file: URL, in folder: URL) throws -> URL? {
        guard let once = withoutRepeats(main) else { return nil }
        let work = folder.appendingPathComponent(".\(UUID().uuidString)")
        let part = work.appendingPathComponent("word/document.xml")
        defer { try? FileManager.default.removeItem(at: work) }
        let copy = folder.appendingPathComponent(".\(UUID().uuidString).docx")
        do {
            try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            try once.write(to: part)
            // A new file with the same contents: a copied link would lead to the original.
            try Staging.chunkedCopy(file, to: copy) { _ in }
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.arguments = ["-q", copy.path, "word/document.xml"]
            zip.currentDirectoryURL = work
            zip.standardOutput = FileHandle.nullDevice
            zip.standardError = FileHandle.nullDevice
            try zip.run()
            zip.waitUntilExit()
            try Task.checkCancellation()
            if zip.terminationStatus == 0 { return copy }
        } catch {
            try? FileManager.default.removeItem(at: copy)
            if error is CancellationError { throw error }
            return nil
        }
        try? FileManager.default.removeItem(at: copy)
        return nil
    }

    /// Without the second of each pair that has text in both; nil if there are none.
    static func withoutRepeats(_ xml: Data) -> Data? {
        let open = Data("<mc:Fallback".utf8), close = Data("</mc:Fallback>".utf8)
        let choice = Data("<mc:Choice".utf8), box = Data("txbxContent".utf8)
        guard xml.range(of: open) != nil, xml.range(of: box) != nil else { return nil }
        var kept = Data(), at = xml.startIndex, changed = false
        // The newer one that came last, whether it has text so far, and how far that's been looked at:
        // each part of a long file is gone through once.
        var newer: Data.Index?, newerHasText = false, seen = xml.startIndex
        var closing = xml.startIndex..<xml.startIndex
        while let start = xml.range(of: open, in: at..<xml.endIndex) {
            // Asked again by whoever wants the copy.
            if Task.isCancelled { return nil }
            // One can have others inside.
            var depth = 1, end = start.upperBound
            while depth > 0 {
                if closing.lowerBound < end {
                    guard let next = xml.range(of: close, in: end..<xml.endIndex) else { return nil }
                    closing = next
                }
                if let inner = xml.range(of: open, in: end..<closing.lowerBound) {
                    depth += 1
                    end = inner.upperBound
                } else {
                    depth -= 1
                    end = closing.upperBound
                }
            }
            // Only where the newer one, just before it, has the text too. (If that has boxes of its
            // own inside, the last of them is what's found, which says the same.)
            if let last = xml.range(of: choice, options: .backwards, in: seen..<start.lowerBound) {
                newer = last.lowerBound
                newerHasText = xml.range(of: box, in: last.lowerBound..<start.lowerBound) != nil
            } else if newer != nil, !newerHasText {
                newerHasText = xml.range(of: box, in: seen..<start.lowerBound) != nil
            }
            seen = start.lowerBound
            let repeats = newerHasText && xml.range(of: box, in: start.upperBound..<end) != nil
            kept.append(xml[at..<(repeats ? start.lowerBound : end)])
            if repeats { changed = true }
            at = end
        }
        kept.append(xml[at...])
        return changed ? kept : nil
    }
}
