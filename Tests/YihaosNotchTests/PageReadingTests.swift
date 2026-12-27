import CoreGraphics
import Foundation
import Testing
@testable import YihaosNotch

/// Making one text of two readings of a page, with made-up readings.
struct PageReadingTests {
    /// A line at a place in points on a page of 100 by 100, from its top left, one point high.
    static func line(_ text: String, x: Double = 10, y: Double, width: Double = 20, height: Double = 1, slant: Double = 0) -> PageReading.Line {
        let left = 1 - y / 100, right = left + slant / 100
        return .init(text: text, corners: [
            CGPoint(x: x / 100, y: left), CGPoint(x: (x + width) / 100, y: right),
            CGPoint(x: (x + width) / 100, y: right - height / 100), CGPoint(x: x / 100, y: left - height / 100),
        ])
    }

    static func reading(_ lines: [PageReading.Line], _ text: String? = nil) -> PageReading {
        PageReading(text: text ?? lines.map(\.text).joined(separator: "\n"), lines: lines)
    }

    /// Names on the left, amounts on the right, two points apart.
    static func column(_ texts: [String?], x: Double = 10) -> [PageReading.Line] {
        texts.enumerated().compactMap { index, text in text.map { line($0, x: x, y: 10 + Double(index) * 2, width: x > 50 ? 8 : 20) } }
    }

    @Test(arguments: [
        // A £ read as a digit or a letter.
        ("-25.00", "-£5.00", "-£5.00"), ("2240.00", "£240.00", "£240.00"), ("118.00", "£18.00.", "£18.00"), ("E9.99", "£9.99", "£9.99"),
        ("2750", "£750", "£750"), ("23,500.00", "£3,500.00", "£3,500.00"),
        // What no amount has.
        ("£5.0ął", "£5.00", "£5.00"), ("-£339.64ł", "-£339.64", "-£339.64"), ("£86:40", "£86.40", "£86.40"), ("-£i2.00", "-£12.00", "-£12.00"),
        ("2950.8ął", "2950.84", "2950.84"), ("45,6ął", "45,69€", "45,69€"), ("£39.6łął", "£39.68", "£39.68"),
        // Either could be right.
        ("£12.00", "£12.08", nil), ("£50.00", "-£50.00", nil), ("-£50.00", "£50.00", nil), ("£4,58", "£4.58", nil), ("£35.00", "€35.00", nil),
        // The first has it right, or as right.
        ("-£5.00", "-25.00", nil), ("£5.00", "£5.0ął", nil), ("£5.00", "£5.00.", nil), ("£5.0ął", "£5.0ęŚ", nil), ("25.00", "25.00", nil),
        // Not the same but for one mistake.
        ("-25.00", "-£6.00", nil), ("25.00", "-£5.00", nil), ("-£5.0ął", "£5.00", nil), ("£5.0ął", "£5.0", nil), ("£5ął", "£5", nil),
        ("£35.0ął", "£36.00", nil), ("1£5.00", "£15.00", nil), ("£1.0ął", "£1.0000", nil),
        // Not amounts at all.
        ("750zł", "750", nil), ("5kg", "5", nil), ("12th", "12", nil), ("10:30", "10.30", nil), ("B52", "£52", nil), ("A4", "44", nil),
    ] as [(String, String, String?)])
    func aFigureIsCorrectedOnlyWhenTheOtherIsClear(figure: String, other: String, corrected: String?) {
        #expect(PageReading.better(than: figure[...], in: other[...]) == corrected)
    }

    @Test func figuresAreCorrectedWithinALine() {
        #expect(PageReading.corrected("Paid 25.00 of £30.00 on 12 May", from: "Paid £5.00 of £30.00 on 12 May") == "Paid £5.00 of £30.00 on 12 May")
        #expect(PageReading.corrected("Water £7.5ął Rope 23.80", from: "Water £7.50 Rope £3.80") == "Water £7.50 Rope £3.80")
        // Not as many figures: which is which can't be told.
        #expect(PageReading.corrected("Rope 23.80", from: "2 Rope £3.80") == nil)
        #expect(PageReading.corrected("Rope", from: "Rope £3.80") == nil)
    }

    @Test func aColumnOnlyTheOtherHasIsAdded() {
        let names = ["Water", "Rope", "Parking"], amounts = ["£7.50", "-£3.80", "£18.00"]
        let after = Self.line("Thank you.", y: 40)
        let first = Self.reading(Self.column(names) + [after])
        let second = Self.reading(Self.column(names) + Self.column(amounts, x: 80) + [after])
        #expect(first.adding(second) == "Water\nRope\nParking\n£7.50\n-£3.80\n£18.00\nThank you.")
        #expect(second.adding(first) == second.text)
        #expect(first.adding(first) == first.text)
    }

    @Test func aLineOnlyTheOtherHasGoesWhereItBelongs() {
        let first = Self.reading(Self.column(["£1.00", nil, "£3.00", nil], x: 80)), all = Self.column(["£1.00", "£2.00", "£3.00", "£4.00"], x: 80)
        #expect(first.adding(Self.reading(all)) == "£1.00\n£2.00\n£3.00\n£4.00")
        let last = Self.reading(Self.column([nil, nil, "£3.00", nil], x: 80))
        #expect(last.adding(Self.reading(all)) == "£1.00\n£2.00\n£3.00\n£4.00")
        // Not into the middle of a sentence that goes over two lines.
        let letter = [Self.line("Please pay", y: 10), Self.line("by Friday.", y: 12)]
        let sentence = Self.reading(letter, "Please pay by Friday.")
        #expect(sentence.adding(Self.reading([letter[0], Self.line("£9.99", x: 80, y: 10, width: 8), letter[1]])) == "Please pay by Friday.\n£9.99")
    }

    @Test func whatOneReadingHasPartOfIsTakenWhole() {
        let row = Self.line("-£5.00", x: 80, y: 10, width: 8)
        let minus = Self.reading([Self.line("Refund", y: 10), Self.line("–", x: 80.1, y: 10.2, width: 1, height: 0.5)])
        #expect(minus.adding(Self.reading([Self.line("Refund", y: 10), row])) == "Refund\n-£5.00")
        let name = Self.reading([Self.line("Early payment discount", y: 10.1, width: 20, height: 0.8), Self.line("Water", y: 12)])
        let whole = Self.line("Early payment discount -£50.00", x: 9.9, y: 10, width: 30)
        #expect(name.adding(Self.reading([whole])) == "Early payment discount -£50.00\nWater")
        // A full stop or a speck more is no reason.
        #expect(Self.reading([row]).adding(Self.reading([Self.line("-£5.00 1", x: 79.9, y: 9.9, width: 9, height: 1.2)])) == "-£5.00")
        #expect(Self.reading([row]).adding(Self.reading([Self.line("-£5.00.", x: 79.9, y: 9.9, width: 9, height: 1.2)])) == "-£5.00")
    }

    /// Upright boxes around the lines of a crooked page reach into the next rows.
    @Test func aCrookedPageIsMatchedLineByLine() {
        func rows(_ texts: [String]) -> [PageReading.Line] { texts.enumerated().map { Self.line($1, y: 20 + Double($0) * 2, width: 70, slant: 4) } }
        let first = Self.reading(rows(["Rent 25.00", "Water £7.5ął"])), second = Self.reading(rows(["Rent 25.00", "Water £7.50", "Rope £5.00"]))
        #expect(first.adding(second) == "Rent 25.00\nWater £7.50\nRope £5.00")
    }

    @Test func aColumnTakenForOneLineHidesNothing() {
        let blot = Self.line("є≤", x: 79, y: 9, width: 10, height: 12)
        let amounts = Self.column(["£7.50", "£3.80"], x: 80)
        #expect(Self.reading([Self.line("Water", y: 10), blot]).adding(Self.reading(amounts)).hasSuffix("£7.50\n£3.80")
            || Self.reading([Self.line("Water", y: 10), blot]).adding(Self.reading(amounts)).hasPrefix("£7.50\n£3.80"))
    }

    @Test func aReadingOfNothingIsTheOther() {
        let some = Self.reading(Self.column(["每周三可以远程办公。"])), none = Self.reading([])
        #expect(none.adding(some) == some.text && some.adding(none) == some.text && none.adding(none).isEmpty)
        #expect(none.height == nil)
        // A patch of colour, not a word.
        let patch = Self.reading([Self.line("■", x: 50, y: 50)])
        #expect(none.adding(patch).isEmpty && some.adding(patch) == some.text)
        #expect(some.adding(Self.reading([Self.line("(", x: 80, y: 50)])).hasSuffix("\n("))
        #expect(Self.reading([Self.line("a", y: 1), Self.line("b", y: 3, height: 3), Self.line("c", y: 9, height: 2)]).height.map { abs($0 - 0.02) < 1e-9 } == true)
    }

    /// Whatever two readings have, every line of the first is in the result, as it was or with
    /// a figure from the second, in its order; and there's nothing neither of them read.
    @Test func nothingIsLostOrMadeUp() {
        var state: UInt64 = 7
        func random(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % count
        }
        let words = ["Water", "Rope", "£5.00", "25.00", "£5.0ął", "-£5.00", "-25.00", "-", "£", "£12.00", "£12.08", "Total £9.99", "Total 29.99", "May 12", "£9.99."]
        for _ in 0..<400 {
            func made() -> PageReading {
                let lines = (0..<12).filter { _ in random(3) > 0 }.map { row in
                    Self.line(words[random(words.count)], x: row % 2 == 0 ? 10 : 80, y: 10 + Double(row / 2) * 2 + Double(random(3)) / 10, width: 8)
                }
                return Self.reading(lines, lines.enumerated().map { $1.text + ($0 == lines.count - 1 ? "" : random(4) == 0 ? " " : "\n") }.joined())
            }
            let first = made(), second = made(), text = first.adding(second)
            let known = (first.text + "\n" + second.text).split(whereSeparator: \.isWhitespace).map { $0.last == "." ? $0.dropLast() : $0 }
            #expect(text.split(whereSeparator: \.isWhitespace).allSatisfy { known.contains($0.last == "." ? $0.dropLast() : $0) }, "\(text)")
            var from = text.startIndex
            for line in first.lines {
                let ways = [line.text] + second.lines.flatMap { other in [PageReading.corrected(line.text, from: other.text), other.text.contains(line.text) ? other.text : nil].compactMap { $0 } }
                let place = ways.compactMap { text.range(of: $0, range: from..<text.endIndex) }.min { $0.lowerBound < $1.lowerBound }
                #expect(place != nil || "-£".contains(line.text), "\(line.text) of \(first.text) with \(second.text) in \(text)")
                if let place, line.text.count > 1 { from = place.upperBound }
            }
            #expect(!text.contains("\n\n") && text.first != "\n" && text.last != "\n", "\(text.debugDescription)")
        }
    }

    @Test func halvesOfAPageAreReadAsOne() {
        #expect(TextReading.halves(of: 1000) == [0..<540, 460..<1000])
        for height in [1, 2, 7, 25, 3508] {
            let halves = TextReading.halves(of: height)
            #expect(halves[0].lowerBound == 0 && halves[1].upperBound == height && halves[1].lowerBound <= halves[0].upperBound && !halves[1].isEmpty)
        }
        // The top of the lower half is just above the middle of the page.
        let lower = Self.reading([Self.line("cut", y: 0), Self.line("Rope", y: 50), Self.line("last", y: 99)]).lines(from: 460..<1000, of: 1000)
        #expect(lower.map(\.text) == ["Rope", "last"])
        #expect(abs(lower[0].corners[0].y - 0.27) < 1e-9 && abs(lower[0].height - 0.0054) < 1e-9)
        let upper = Self.reading([Self.line("first", y: 0), Self.line("cut", y: 99)]).lines(from: 0..<540, of: 1000)
        #expect(upper.map(\.text) == ["first"] && upper[0].corners[0].y == 1)
    }
}
