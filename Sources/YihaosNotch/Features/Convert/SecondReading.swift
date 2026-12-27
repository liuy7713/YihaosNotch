import CoreGraphics

/// macOS can read every name on a bill in small print and pass over the whole column of amounts
/// beside them, or take a £ for a 2. Read again in two halves, a page's print is larger to it.
/// One of the two readings is kept whole: they're never mixed, so nothing is said that wasn't
/// read, and two columns of a letter never change places for nothing.
enum SecondReading {
    /// Whether a page's text has amounts in it, or looks like a list that may have lost them.
    static func isWorthwhile(after text: String) -> Bool {
        if amounts(in: text) > 0 { return true }
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let short = lines.count { $0.count <= 40 && $0.split(whereSeparator: \.isWhitespace).count <= 5 }
        return lines.count >= 6 && short * 2 >= lines.count
    }

    /// The second only if it has more amounts, and neither fewer figures of any kind nor much
    /// less text.
    static func better(of first: String, and second: String) -> String {
        guard amounts(in: second) > amounts(in: first), figures(in: second) >= figures(in: first),
              characters(second) * 10 >= characters(first) * 9 else { return first }
        return second
    }

    /// Figures with two decimals, and those with a currency: "£5.00" counts for both, so more
    /// than the "25.00" it may be misread as.
    private static func amounts(in text: String) -> Int {
        text.matches(of: /[0-9][.,][0-9]{2}(?![0-9])/).count + text.matches(of: /[£$€¥]\s*[0-9]|[0-9]\s*€/).count
    }

    private static func figures(in text: String) -> Int { text.matches(of: /[0-9][0-9.,:]*/).count }

    private static func characters(_ text: String) -> Int { text.count { !$0.isWhitespace } }

    /// A picture's upper and lower half, cut where the least is printed near the middle: between
    /// two lines, on light paper or dark.
    static func halves(of image: CGImage) -> (upper: CGImage, lower: CGImage)? {
        let width = 200, height = image.height
        guard height >= 100, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rows = height * 2 / 5..<height * 3 / 5
        // How much each row changes from left to right.
        let changes = rows.map { row in
            (1..<width).reduce(0) { $0 + abs(Int(pixels[row * width + $1]) - Int(pixels[row * width + $1 - 1])) }
        }
        // The middle of the calmest few rows.
        let reach = max(2, height / 600)
        var sum = changes[0..<2 * reach + 1].reduce(0, +), least = (sum: sum, row: reach)
        for row in reach + 1..<changes.count - reach {
            sum += changes[row + reach] - changes[row - reach - 1]
            if sum < least.sum { least = (sum, row) }
        }
        let cut = rows.lowerBound + least.row
        guard let upper = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cut)),
              let lower = image.cropping(to: CGRect(x: 0, y: cut, width: image.width, height: height - cut)) else { return nil }
        return (upper, lower)
    }
}
