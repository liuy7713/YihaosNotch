import CoreGraphics
import Testing
@testable import YihaosNotch

/// A £ that macOS takes for a 2: which lines are looked at again, and what that may change.
struct MisreadPoundTests {
    @Test func onlyA2AmongPoundsIsDoubted() {
        #expect(MisreadPound.doubtful(["Milk £1.20", "Bread 25.00", "-22,300.00", "Tea £2.30", "Jam £3.10", "Refund (24.50)"]) == [1, 2, 5])
        // No pounds, or fewer than there are of these.
        #expect(MisreadPound.doubtful(["Milk 1.20", "Bread 25.00"]).isEmpty)
        #expect(MisreadPound.doubtful(["Milk £1.20", "Bread 25.00", "Tea 22.30"]).isEmpty)
        #expect(MisreadPound.doubtful(Array(repeating: "£1.20", count: 30) + Array(repeating: "25.00", count: 21)).isEmpty)
    }

    @Test(arguments: ["£25.00", "£ 25.00", "$25.00", "25.00 €", "25.00%", "15.00", "125.00", "2.00", "2,500.00.1", "25.0", "25.000", "25.00.26",
                      "25", "2026", "A25.00", "25.00kg", "12:25.00", "1.25.00", "2/25.00", "25,00", "٢5.00"])
    func thisIsntDoubted(line: String) {
        #expect(MisreadPound.doubtful(["£1.20", "£3.40", line]).isEmpty)
    }

    @Test(arguments: [("25.00", "£5.00", "£5.00"), ("Refund  -25.00", "Refund -£5.00", "Refund  -£5.00"), ("-22,300.50", "–£2,300.50", "-£2,300.50"),
                      ("Tea 25.00 Jam 21.20", "Tea £5.00 Jam 21.20", "Tea £5.00 Jam 21.20"), ("Tea 25.00 Jam 21.20", "Tea £5.00\nJam £1.20", "Tea £5.00 Jam £1.20")])
    func aPoundSeenCloserIsTaken(line: String, closer: String, mended: String) {
        #expect(MisreadPound.mended(line, by: closer) == mended)
    }

    /// The closer look says the same, or anything else beside the £.
    @Test(arguments: [("25.00", "25.00"), ("25.00", ""), ("25.00", "£5.0"), ("25.00", "£6.00"), ("-25.00", "£5.00"), ("25.00", "-£5.00"),
                      ("Tea 25.00", "Ten £5.00"), ("Tea 25.00", "£5.00"), ("25.00", "£5.00\n£6.00"), ("25.00", "€5.00"), ("22.00", "2£.00"),
                      ("Room 12 25.00", "Room 1£ £5.00"), ("35.00", "£5.00"), ("125.00", "1£5.00")])
    func nothingElseIsChanged(line: String, closer: String) {
        #expect(MisreadPound.mended(line, by: closer) == nil)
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
