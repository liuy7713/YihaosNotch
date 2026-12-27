import CoreGraphics

/// macOS can read every name on a bill in small print and pass over the whole column of amounts
/// beside them, or take a £ for a 2. Read again in two halves, a page's print is larger to it.
/// One of the two readings is kept whole: they're never mixed, so nothing is said that wasn't
/// read, and two columns of a letter never change places for nothing. The first is kept unless
/// the second says all it says, and more.
enum SecondReading {
    /// Whether a page's text has amounts in it, or enough short lines for a list that
    /// may have lost them, or most of itself.
    static func isWorthwhile(after text: String) -> Bool {
        if amounts(in: text) > 0 { return true }
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let short = lines.count { $0.count <= 40 && $0.split(whereSeparator: \.isWhitespace).count <= 5 }
        return short >= 3 && short * 5 >= lines.count * 2
    }

    /// The second only if it has more amounts, neither fewer figures of any kind nor much less
    /// text, and nothing against what the first says.
    static func better(of first: String, and second: String) -> String {
        guard amounts(in: second) > amounts(in: first), figures(in: second) >= figures(in: first),
              characters(second) * 10 >= characters(first) * 9, keepsWhatIsRead(of: first, in: second) else { return first }
        return second
    }

    /// Whether every amount in the first is in the second too, with its sign and all its figures,
    /// and beside the same name. Where the first doesn't tell whose an amount is, the names and
    /// the amounts must at least come in the same order in both.
    private static func keepsWhatIsRead(of first: String, in second: String) -> Bool {
        // Whole numbers of three figures or more: a year, an invoice's number, a total in yen.
        var numbers = wholeNumbers(in: second)
        for number in wholeNumbers(in: first) {
            guard let index = numbers.firstIndex(of: number) else { return false }
            numbers.remove(at: index)
        }
        let before = rows(of: first), after = rows(of: second)
        let names = after.flatMap(\.names)
        var beside: [String: [Amount]] = [:]
        for row in after {
            if let name = row.owner {
                beside[name, default: []] += row.amounts
            } else if row.names.count >= row.amounts.count {
                // A column of names, then one of amounts: they end on the same row.
                for (name, amount) in zip(row.names.suffix(row.amounts.count), row.amounts) { beside[name, default: []].append(amount) }
            }
        }
        var owned: [String: [Amount]] = [:], unowned: [String] = [], isInOrder = true
        for row in before {
            if let name = row.owner, beside[name] != nil {
                owned[name, default: []] += row.amounts
            } else if let name = row.owner, names.contains(name) {
                return false
            } else {
                isInOrder = false
                unowned += row.names
            }
        }
        guard owned.allSatisfy({ areKept($1, in: beside[$0] ?? []) }) else { return false }
        if isInOrder { return true }
        // Names that are in each only once can be put in order.
        func once(_ all: [String], in other: [String]) -> [String] {
            all.filter { name in all.count { $0 == name } == 1 && other.count { $0 == name } == 1 }
        }
        return areKept(before.flatMap(\.amounts), in: after.flatMap(\.amounts)) && once(unowned, in: names) == once(names, in: unowned)
    }

    private static func areKept(_ amounts: [Amount], in others: [Amount]) -> Bool {
        var left = amounts[...]
        for other in others { if let next = left.first, next.canBe(other) { left.removeFirst() } }
        return left.isEmpty
    }

    private struct Amount {
        var isNegative = false, currency = "", figures = ""

        /// The same amount, or this one read better: with the currency that was left out or taken
        /// for a 2, or with the last figure that was cut off.
        func canBe(_ other: Amount) -> Bool {
            guard isNegative == other.isNegative, currency.isEmpty || currency == other.currency else { return false }
            if figures == other.figures { return true }
            if figures.contains(/[.,][0-9]$/), other.figures.count == figures.count + 1, other.figures.hasPrefix(figures) { return true }
            return currency.isEmpty && !other.currency.isEmpty && figures.hasPrefix("2")
                && figures.dropFirst().drop { $0 == "," } == other.figures[...] && other.figures.contains(/[.,][0-9]{2}$/)
        }
    }

    /// Names one under another, and the amounts beside or after them.
    private struct Row {
        var names: [String] = [], amounts: [Amount] = []
        /// Whose the amounts are, if that's plain; a heading may come before the name.
        var owner: String? { names.count == 1 || names.count == 2 && amounts.count == 1 ? names.last : nil }
    }

    private static func rows(of text: String) -> [Row] {
        var rows: [Row] = [], row = Row(), beforeGap: Int?
        func close() {
            guard !row.amounts.isEmpty else { return }
            // After an empty line, one name's amounts may be those of names that weren't read.
            let own = row.names.count == 1 ? beforeGap ?? row.amounts.count : row.amounts.count
            rows.append(Row(names: row.names, amounts: Array(row.amounts.prefix(own))))
            if own < row.amounts.count { rows.append(Row(amounts: Array(row.amounts.dropFirst(own)))) }
            row = Row()
            beforeGap = nil
        }
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let name = line.filter(\.isLetter).lowercased(), found = signedAmounts(in: line)
            if name.count >= 2 {
                close()
                if !found.isEmpty { row.names = [] }
                row.names.append(name)
                row.amounts = found
                if !found.isEmpty { close() }
            } else if line.allSatisfy(\.isWhitespace) {
                if !row.amounts.isEmpty { beforeGap = beforeGap ?? row.amounts.count }
            } else {
                row.amounts += found
            }
        }
        close()
        return rows
    }

    /// Figures with a currency or two decimals, and whether a minus or a bracket makes them less.
    private static func signedAmounts(in line: Substring) -> [Amount] {
        line.matches(of: /([-‐‑–—−(])?\s?([£$€¥])?\s?([0-9](?:[0-9.,]*[0-9])?)(\s?€)?([-−](?![0-9]))?/).compactMap { match in
            let figures = String(match.output.3), currency = match.output.2 ?? (match.output.4 == nil ? "" : "€")
            guard !currency.isEmpty || figures.contains(/[.,][0-9]{2}$/) else { return nil }
            return Amount(isNegative: match.output.1 != nil || match.output.5 != nil, currency: String(currency), figures: figures)
        }
    }

    private static func wholeNumbers(in text: String) -> [Substring] {
        text.matches(of: /[0-9][0-9.,]*/).map(\.output).filter { $0.count >= 3 && $0.allSatisfy(\.isNumber) }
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
