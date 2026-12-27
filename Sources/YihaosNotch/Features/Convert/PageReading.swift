import CoreGraphics

/// What macOS read of a page, or of a part of it: its text, and each line with its place.
///
/// Reading a page a second time at another size finds lines the first one passed over (a whole
/// column of small amounts, at worst) and trips over other characters. `adding` makes one text
/// of two readings, and only ever of what one of them read: a line that only the other has is
/// added, and an amount is changed only where it's plainly a misreading of the other's.
struct PageReading: Sendable {
    struct Line: Sendable {
        var text: String
        /// Its corners from the top left on, clockwise, as shares of the page from its bottom
        /// left. On a crooked scan they're slanted.
        var corners: [CGPoint]

        /// Its height as a share of the page's.
        var height: CGFloat { abs(corners[0].y - corners[3].y) }
    }

    var text: String
    /// In the order they're in the text, which may join some of them to a sentence.
    var lines: [Line]

    /// The middle one of the lines' heights, or nil with no lines.
    var height: CGFloat? {
        lines.isEmpty ? nil : lines.map(\.height).sorted()[lines.count / 2]
    }

    /// The lines of a reading of only some rows of an image, with their places on all of it.
    /// Without those cut through at the edge, which another part has whole.
    func lines(from rows: Range<Int>, of height: Int) -> [Line] {
        let bottom = 1 - CGFloat(rows.upperBound) / CGFloat(height), share = CGFloat(rows.count) / CGFloat(height)
        return lines.compactMap { line in
            let heights = line.corners.map(\.y), edge = line.height / 2
            if rows.lowerBound > 0, heights.max()! > 1 - edge { return nil }
            if rows.upperBound < height, heights.min()! < edge { return nil }
            return Line(text: line.text, corners: line.corners.map { CGPoint(x: $0.x, y: bottom + $0.y * share) })
        }
    }

    /// This reading, with what `other` says better or only `other` has.
    func adding(_ other: PageReading) -> String {
        guard !lines.isEmpty else {
            return other.lines.contains { $0.text.contains { $0.isLetter || $0.isNumber } } ? other.text : ""
        }
        let places = places()
        let outlines = lines.map { Outline($0.corners) }
        var fixed: [Int: String] = [:]
        /// Lines only `other` has, by the line here they come after.
        var more: [Int: [String]] = [:]
        var before = -1
        for line in other.lines where Self.isText(line.text) {
            let outline = Outline(line.corners)
            // How much of the line each one here has. A lot taller, it's no line but a column
            // taken for one.
            let shared = lines.indices.map { index in
                lines[index].height > line.height * 2 ? 0 : outline.middle.count(where: outlines[index].contains)
            }
            let near = lines.indices.filter { shared[$0] > 0 }
            /// Whether what was read of it here is all in it.
            func isWhole(_ index: Int) -> Bool {
                fixed[index] == nil && outlines[index].middle.allSatisfy(outline.contains) && Self.isPart(lines[index].text, of: line.text)
            }
            // Only the name of a row was read here. A figure isn't given up for one with more
            // around it, which may be dirt.
            let hasMore = !near.isEmpty && !Self.figures(in: line.text).isEmpty
                && near.allSatisfy { isWhole($0) && Self.figures(in: lines[$0].text).isEmpty }
            if near.map({ shared[$0] }).reduce(0, +) <= Outline.points / 3 || hasMore {
                // It takes the place of its parts: a minus on its own, or a name without its amount.
                let parts = lines.indices.filter(isWhole)
                for part in parts { fixed[part] = "" }
                if let first = parts.first { fixed[first] = line.text; continue }
                // With nothing before it there, below what's above it here.
                let place = before >= 0 ? before : lines.lastIndex { $0.corners[0].y > line.corners[0].y } ?? -1
                more[place, default: []].append(line.text)
            } else if let index = near.max(by: { shared[$0] < shared[$1] }), shared[index] > Outline.points / 2 {
                before = index
                if let better = Self.corrected(fixed[index] ?? lines[index].text, from: line.text) { fixed[index] = better }
            }
        }
        return fixed.isEmpty && more.isEmpty ? text : text(places, fixed: fixed, more: more)
    }

    /// Where each line is in the text.
    private func places() -> [Range<String.Index>?] {
        var from = text.startIndex
        return lines.map { line in
            let place = text.range(of: line.text, range: from..<text.endIndex)
            if let place { from = place.upperBound }
            return place
        }
    }

    private func text(_ places: [Range<String.Index>?], fixed: [Int: String], more: [Int: [String]]) -> String {
        var result = (more[-1] ?? []).map { $0 + "\n" }.joined()
        var from = text.startIndex
        /// Added lines that wait for the end of the row they come after.
        var waiting: [String] = []
        func copy(upTo end: String.Index) {
            if !waiting.isEmpty, let row = text[from..<end].firstIndex(where: \.isNewline) {
                result += text[from..<row] + waiting.map { "\n" + $0 }.joined()
                waiting = []
                from = row
            }
            result += text[from..<end]
            from = end
        }
        for (index, place) in places.enumerated() {
            if let place {
                copy(upTo: place.lowerBound)
                result += fixed[index] ?? String(text[place])
                from = place.upperBound
                // A line that's gone takes its row with it.
                if fixed[index] == "", from < text.endIndex, text[from].isNewline, result.last?.isNewline != false {
                    from = text.index(after: from)
                }
            } else if let line = fixed[index], !line.isEmpty { waiting.append(line) }
            waiting += more[index] ?? []
        }
        copy(upTo: text.endIndex)
        return result + waiting.map { "\n" + $0 }.joined()
    }

    /// Not only a "■", as a patch of colour in a picture may be read. A mark alone may be an amount's.
    private static func isText(_ line: String) -> Bool {
        line.contains { $0.isLetter || $0.isNumber || $0.isCurrencySymbol || Figure.dashes.contains($0) || "()（）%‰".contains($0) }
    }

    private static func isPart(_ text: String, of whole: String) -> Bool {
        let text = plain(text), whole = plain(whole)
        return !text.isEmpty && text.count < whole.count && whole.contains(text)
    }

    /// Without spaces, and with one kind of dash.
    private static func plain(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace }.map { Figure.dashes.contains($0) ? "-" : $0 })
    }

    // MARK: The same line, read twice

    /// `line` with the figures that `other` clearly has right and it hasn't, or nil when there
    /// are none.
    static func corrected(_ line: String, from other: String) -> String? {
        let own = figures(in: line), others = figures(in: other)
        guard own.count == others.count else { return nil }
        var result = line, isChanged = false
        for (figure, other) in zip(own, others).reversed() {
            guard let better = better(than: figure, in: other) else { continue }
            result.replaceSubrange(figure.startIndex..<figure.endIndex, with: better)
            isChanged = true
        }
        return isChanged ? result : nil
    }

    private static func figures(in line: String) -> [Substring] {
        line.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isNumber) }
    }

    /// What was meant by `figure`, if `other` shows that. Two kinds of mistake can be told from
    /// the figures alone, whichever of the two readings made them:
    /// - "-25.00" for "-£5.00": macOS takes a £ for a digit, but no digit for a £ in any of the
    ///   3,000 tried.
    /// - "£5.0ął" for "£5.00": it goes on in letters that no amount has.
    ///
    /// Anything else that differs, a sign or a digit, could be right either way and is left as
    /// it was read first.
    static func better(than figure: Substring, in other: Substring) -> String? {
        var other = other
        while let last = other.last, ".,".contains(last) { other.removeLast() }
        guard figure != other, isAmount(other) else { return nil }
        let own = unsigned(figure), others = unsigned(other)
        if own.count == others.count, figure.count == other.count, let mark = own.first, let currency = others.first,
           currency.isCurrencySymbol, mark.isNumber || mark.isLetter && hasPence(other), own.dropFirst() == others.dropFirst() {
            return String(other)
        }
        // "£5" may be all that was read of "£5.00", and "10:30" is a time.
        guard !isAmount(figure), hasPence(other), !figure.contains(":") || figure.contains(where: \.isCurrencySymbol),
              matches(figure, other) else { return nil }
        return String(other)
    }

    private static func hasPence(_ amount: Substring) -> Bool { amount.contains(/[.,][0-9]{2}\p{Sc}?$/) }

    private static func unsigned(_ figure: Substring) -> Substring {
        figure.first.map(Figure.dashes.contains) == true ? figure.dropFirst() : figure
    }

    /// "750", "-£1,150.00" or "45,69€", and nothing else with it.
    private static func isAmount(_ figure: Substring) -> Bool {
        var figure = unsigned(figure)
        if figure.first?.isCurrencySymbol == true { figure.removeFirst() } else if figure.last?.isCurrencySymbol == true { figure.removeLast() }
        return figure.wholeMatch(of: /([0-9]{1,3}(,[0-9]{3})+|[0-9]+)([.,][0-9]{2})?/) != nil
    }

    /// Whether `figure` is `clean` but for its junk, each run of which stands for two characters
    /// at most, and letters read for digits: "£i2.00".
    private static func matches(_ figure: Substring, _ clean: Substring) -> Bool {
        guard let first = figure.first else { return clean.isEmpty }
        if isJunk(first) {
            let rest = figure.drop(while: isJunk)
            return (0...2).contains { $0 <= clean.count && matches(rest, clean.dropFirst($0)) }
        }
        let rest = figure.dropFirst()
        guard let next = clean.first else { return false }
        let isMisreadDigit = first.isLetter && next.isNumber && rest.first.map { $0.isNumber || ".,".contains($0) } == true
        return (first == next || isMisreadDigit) && matches(rest, clean.dropFirst())
    }

    /// Accented letters, which macOS ends an amount with when it takes the column for Polish,
    /// and marks no amount has.
    private static func isJunk(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return ":;•·".contains(character)
            || character.isLetter && ((0xC0...0x24F).contains(value) || (0x1E00...0x1EFF).contains(value))
    }

    // MARK: Places

    /// The four sides of a line, for telling whether another reading has it too. The points are
    /// looked at along its middle: on a crooked page upright boxes would reach into the next lines.
    private struct Outline {
        static let points = 9
        let corners: [CGPoint]
        let middle: [CGPoint]

        init(_ corners: [CGPoint]) {
            self.corners = corners
            let start = CGPoint(x: (corners[0].x + corners[3].x) / 2, y: (corners[0].y + corners[3].y) / 2)
            let end = CGPoint(x: (corners[1].x + corners[2].x) / 2, y: (corners[1].y + corners[2].y) / 2)
            middle = (0..<Self.points).map {
                let share = (CGFloat($0) + 0.5) / CGFloat(Self.points)
                return CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
            }
        }

        func contains(_ point: CGPoint) -> Bool {
            var side = 0.0
            for index in 0..<4 {
                let a = corners[index], b = corners[(index + 1) % 4]
                let turn = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                if turn * side < 0 { return false }
                if turn != 0 { side = turn }
            }
            return true
        }
    }
}
