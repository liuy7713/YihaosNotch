import CoreGraphics
import Testing
@testable import YihaosNotch

/// A £ that macOS takes for a 2: which lines are looked at again, and what that may change.
struct MisreadPoundTests {
    /// The lines to look at again, each with how many 2s are in doubt.
    private func doubts(_ lines: [String]) -> [[Int]] { MisreadPound.doubts(lines).map { [$0.line, $0.places.count] } }

    /// `line`, on a page with pounds enough, after a `closer` look at it.
    private func mended(_ line: String, by closer: String) -> String? {
        MisreadPound.doubts(Array(repeating: "£1.20", count: 20) + [line]).first.flatMap { MisreadPound.mended(line, at: $0.places, by: closer) }
    }

    @Test func onlyA2AmongPoundsIsDoubted() {
        #expect(doubts(["Milk £1.20", "Bread 25.00", "-22,300.00", "Tea £2.30", "Jam £3.10", "Refund (24.50)"]) == [[1, 1], [2, 1], [5, 1]])
        // No pounds, or fewer than there are of these.
        #expect(doubts(["Milk 1.20", "Bread 25.00"]).isEmpty)
        #expect(doubts(["Milk £1.20", "Bread 25.00", "Tea 22.30"]).isEmpty)
        // Each amount counts, also several on a line.
        #expect(doubts(["Milk £1.20", "Tea 25.00 Jam 21.20"]).isEmpty)
        #expect(doubts(["Milk £1.20 £3.40", "Tea 25.00 Jam 21.20"]) == [[1, 2]])
        let pounds = Array(repeating: "£1.20", count: 30)
        #expect(doubts(pounds + Array(repeating: "25.00", count: 20)).count == 20)
        #expect(doubts(pounds + Array(repeating: "25.00", count: 21)).isEmpty)
        #expect(doubts(pounds + [Array(repeating: "25.00", count: 21).joined(separator: " ")]).isEmpty)
    }

    @Test(arguments: ["£25.00", "£ 25.00", "$25.00", "25.00 €", "25.00%", "15.00", "125.00", "2.00", "2,500.00.1", "25.0", "25.000", "25.00.26",
                      "25", "2026", "A25.00", "25.00kg", "12:25.00", "1.25.00", "2/25.00", "25,00", "٢5.00",
                      "USD 25.00", "25.00 USD", "Tea USD25.00", "25.00USD", "Tea (EUR) 25.00", "CHF: 25.00", "GBP -25.00", "25.00 (usd)", "25.00 euros", "kr 25.00", "Rs. 25.00", "RMB 25.00", "25.00 CNH",
                      "Credit £-25.00", "Refund $ -25.00", "Refund $ (25.00)", "Amount 25.00- €", "Refund $ \u{2212}25.00", "Refund £ ( -25.00 )", "(25.00) €", "€: 25.00",
                      "US$ 25.00", "25.00 US$", "$US -25.00", "25.00 $3.40", "25.00 £ 3.40", "25.00£3.40"])
    func thisIsntDoubted(line: String) {
        #expect(doubts(["£1.20", "£3.40", line]).isEmpty)
    }

    /// However it's signed, bracketed and spaced.
    @Test func aCurrencyIsSeenPastSignsAndBrackets() {
        for symbol in ["£", "$", "€", "¥", "USD", "eur", "kr"] {
            for (open, close) in [("", ""), ("-", ""), ("\u{2212}", ""), ("", "-"), ("(", ")"), ("[", "]"), ("-(", ")"), ("( - ", " )"), ("+", "")] {
                for space in ["", " ", "  ", "\u{A0}"] {
                    for line in [symbol + space + open + "25.00" + close, open + "25.00" + close + space + symbol, "Tea " + open + symbol + space + "25.00" + close] {
                        #expect(doubts(["£1.20", "£3.40", line, "Jam £1.20"]).isEmpty, "\(line)")
                    }
                }
            }
        }
    }

    /// A currency only belongs to the amount beside it.
    @Test func aCurrencyInAColumnOfItsOwn() {
        for symbol in ["$", "€", "( £ )", "US$", "USD", "(EUR)"] {
            for amount in ["25.00", "Refund -25.00", "(25.00)"] {
                #expect(doubts(["£1.20", "£3.40", symbol, amount]).isEmpty && doubts(["£1.20", "£3.40", amount, symbol]).isEmpty, "\(symbol) \(amount)")
            }
        }
        // At the end of the line above, right before it.
        #expect(doubts(["£1.20", "£3.40", "Total £", "25.00"]).isEmpty && doubts(["£1.20", "£3.40", "Total in USD:", "-25.00"]).isEmpty)
        #expect(doubts(["£1.20", "£3.40", "Total £", "Bread 25.00"]) == [[3, 1]])
        #expect(doubts(["£1.20", "£3.40", "Paid in USD", "Bread 25.00", "USD 3.00"]) == [[3, 1]])
        #expect(doubts(["£1.20", "£3.40", "USD 21.00 Bread 25.00"]) == [[2, 1]])
        #expect(doubts(["£1.20", "£3.40", "USD 21.00 25.00"]) == [[2, 1]])
        // Another amount's, on the same line or another.
        for line in ["25.00 £3.40", "25.00 (£3.40)", "25.00 £-3.40", "$3.40 25.00", "VAT 20% 25.00", "Tea £ and 25.00"] {
            #expect(doubts(["£1.20", "Milk £3.40", line, "Jam £1.20"]) == [[2, 1]], "\(line)")
        }
        #expect(doubts(["£1.20", "Milk 3.40 €", "25.00", "$ 1.20"]) == [[2, 1]] && doubts(["£1.20", "VAT 20%", "25.00", "All £3.40"]) == [[2, 1]])
    }

    @Test(arguments: [("25.00", "£5.00", "£5.00"), ("Bread 25.00", "Bread £5.00", "Bread £5.00"), ("Refund  -25.00", "Refund -£5.00", "Refund  -£5.00"),
                      ("Refund -25.00", "Refund -£5.00", "Refund -£5.00"), ("USD 21.00 Bread 25.00", "USD 21.00 Bread £5.00", "USD 21.00 Bread £5.00"),
                      ("-22,300.50", "–£2,300.50", "-£2,300.50"),
                      ("Tea 25.00 Jam 21.20", "Tea £5.00 Jam 21.20", "Tea £5.00 Jam 21.20"), ("Tea 25.00 Jam 21.20", "Tea £5.00\nJam £1.20", "Tea £5.00 Jam £1.20")])
    func aPoundSeenCloserIsTaken(line: String, closer: String, mended: String) {
        #expect(self.mended(line, by: closer) == mended)
    }

    /// The closer look says the same, or anything else beside the £.
    @Test(arguments: [("25.00", "25.00"), ("25.00", ""), ("25.00", "£5.0"), ("25.00", "£6.00"), ("-25.00", "£5.00"), ("25.00", "-£5.00"),
                      ("Tea 25.00", "Ten £5.00"), ("Tea 25.00", "£5.00"), ("25.00", "£5.00\n£6.00"), ("25.00", "€5.00"), ("22.00", "2£.00"),
                      ("Room 12 25.00", "Room 1£ £5.00"), ("35.00", "£5.00"), ("125.00", "1£5.00"), ("USD 25.00", "USD £5.00"), ("25.00 USD", "£5.00 USD"),
                      ("Credit £-25.00", "Credit £-£5.00"), ("Refund $ -25.00", "Refund $ -£5.00"), ("Refund $ (25.00)", "Refund $ (£5.00)"),
                      ("Amount 25.00- €", "Amount £5.00- €"), ("USD 21.00 Bread 25.00", "USD £1.00 Bread £5.00"),
                      ("Tea 25.00 USD 21.20", "Tea £5.00 USD £1.20")])
    func nothingElseIsChanged(line: String, closer: String) {
        #expect(mended(line, by: closer) == nil)
    }

    @Test func linesAreOnlyFoundInTheirOrder() {
        func places(_ lines: String..., text: String) -> [String]? { MisreadPound.places(of: lines, in: text)?.map { String(text[$0]) } }
        #expect(places("Tea", "125.00", "25.00", text: "Tea 125.00\n25.00\n") == ["Tea", "125.00", "25.00"])
        #expect(places("Tea", "25.00", "125.00", text: "Tea 125.00\n25.00") == nil)
        #expect(places("Tea", "25.00", text: "Tea\nJam 25.00") == nil)
        #expect(places("Tea", text: "Tea\n25.00") == nil && places("Tea", "25.00", text: "Tea") == nil && places("", text: "") == nil)
    }

    @Test func aCloseUpIsOnlyTheLine() throws {
        let page = MadePage.bill(10).image(dpi: 100)
        let closeUp = try #require(MisreadPound.closeUp(of: CGRect(x: 100, y: 200, width: 200, height: 20), in: page))
        #expect(closeUp.width == 200 + 2 * 20 + 2 * 30 && closeUp.height == 20 + 2 * 4 + 2 * 30)
        // Over the edge, and off the page.
        #expect(MisreadPound.closeUp(of: CGRect(x: -10, y: page.height - 10, width: 200, height: 20), in: page) != nil)
        #expect(MisreadPound.closeUp(of: CGRect(x: 100, y: page.height + 100, width: 200, height: 20), in: page) == nil)
        #expect(MisreadPound.closeUp(of: .zero, in: page) == nil)
    }

    /// Helvetica in ordinary sizes, where most of them are, and with every third amount a real 2.
    @Test(arguments: [false, true]) func poundsAreRead(withTwos: Bool) async throws {
        guard #available(macOS 27, *) else { return }
        var right = 0, all = 0
        for (points, figures) in [(10, 0), (12, 1), (14, 2)] as [(Double, UInt64)] {
            var page = MadePage.bill(points, font: "Helvetica", figures: figures)
            let amounts = page.lines.indices.filter { page.lines[$0].text.contains("£") }
            let twos = withTwos ? amounts.enumerated().filter { $0.offset % 3 == 0 }.map(\.element) : []
            for index in twos { page.lines[index].text = page.lines[index].text.replacing("£", with: "2") }
            let text = try await TextReading.reading(page.image(dpi: 300))
            right += page.amountsRight(in: text)
            all += page.amountCount
            #expect(page.amountsWrong(in: text).poundAsDigit.isEmpty, "\(text)")
            for index in twos {
                let figure = page.lines[index].text.drop { !$0.isNumber }
                #expect(text.contains(figure), "\(figure): \(text)")
            }
        }
        #expect(right * 100 >= all * 95, "\(right) of \(all)")
    }
}
