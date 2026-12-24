import Foundation
import Testing
@testable import YihaosNotch

/// Signed amounts, laid out in every way, taken through every step from a page of a PDF to
/// what's shown and copied. Whatever the layout, no step may show the figure without the
/// sign, bracket, currency or "CR" it had, nor give one to an amount that had none.
///
/// All of the several hundred thousand take a minute and a half, so each run takes every
/// 17th, the same ones each time. For all, after changing how text is taken apart or put
/// together: `EVERY_SIGN=1 swift test --filter SignTests`.
struct SignTests {
    private static let isInFull = ProcessInfo.processInfo.environment["EVERY_SIGN"] != nil

    /// Says which of many cases to take.
    private struct Sample {
        var count: Int
        mutating func isNext() -> Bool {
            count += 1
            return isInFull || count % 17 == 0
        }
    }

    /// What an amount is made of, in the order it's written.
    static let shapes: [[String]] = {
        var shapes: [[String]] = []
        for sign in ["-", "−", "–"] {
            for currency in ["£", "USD", "US$", "Rs."] {
                shapes += [[sign, currency, "750"], [currency, sign, "1,450.00"], [currency, "750", sign]]
            }
            for currency in ["€", "GBP", "kr"] { shapes += [[sign, "750", currency], ["1,450.00", currency, sign]] }
            shapes += [[sign, "750"], ["1,450.00", sign], [sign, "£", "750", "CR"], [sign, "7.5", "%"]]
        }
        for currency in ["£", "USD"] {
            shapes += [["(", currency, "750", ")"], [currency, "(", "750", ")"], [currency, "750", "CR"], [currency, "1,450.00", "DR"]]
        }
        return shapes + [["(", "750", ")"], ["(", "750", "GBP", ")"], ["750", "GBP", "CR"], ["750", "OD"], ["minus", "£", "750"]]
    }()

    /// Amounts with no sign, which mustn't get one.
    static let positives = [["£", "750"], ["USD", "1,450.00"], ["750", "€"], ["750", "GBP"], ["US$", "750"], ["750"], ["7.5", "%"], ["£750 due"], ["7.5% VAT"]]
    static let all = shapes + positives

    /// The parts with nothing, a space or a new line between them, in every combination.
    static func layouts(of parts: [String]) -> [String] {
        parts.dropFirst().reduce([parts[0]]) { made, part in made.flatMap { start in ["", " ", "\n"].map { start + $0 + part } } }
    }

    /// Only the characters: where the lines break is another matter.
    private static func bare(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "*" && $0 != "…" } }

    private static func digits(in amount: String) -> String { String(bare(amount).drop { !$0.isNumber }.prefix { $0.isNumber || ",.".contains($0) }) }

    /// `text` has the figure, and each time the whole amount with it.
    private static func isWhole(_ amount: String, in text: String) -> Bool {
        let figure = digits(in: amount), text = bare(text)
        return text.components(separatedBy: figure).count == text.components(separatedBy: bare(amount)).count
    }

    /// The model reads an amount on one line, with any kind of minus as "-".
    private static func forModel(_ amount: String) -> String { String(amount.map { "−–".contains($0) ? "-" : $0 }) }

    /// Whether a line has the whole amount. One that ends in a minus has to be there too, but
    /// maybe over lines: on a line of its own, that may as well be an empty cell.
    private static func isOnOneLine(_ amount: String, in text: String) -> Bool {
        if forModel(amount).last == "-" { return has(forModel(amount), in: forModel(text)) }
        return forModel(text).components(separatedBy: "\n").contains { has(forModel(amount), in: $0) }
    }

    /// The first few of them: one wrong rule would otherwise be thousands of issues.
    private static func expectNone(_ lost: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(lost.isEmpty, "\(lost.count) lost, such as\n\(lost.prefix(6).joined(separator: "\n"))", sourceLocation: sourceLocation)
    }

    private static func has(_ amount: String, in text: String) -> Bool { bare(text).contains(bare(amount)) }

    /// A page that's part typed, part picture: whatever the other says, both are kept.
    @Test(arguments: shapes.indices) func aMixedPageKeepsTheSign(shape: Int) {
        var lost: [String] = [], sample = Sample(count: shape)
        let parts = Self.shapes[shape]
        let unsigned = parts.filter { !["-", "−", "–", "(", ")", "CR", "DR", "OD", "minus"].contains($0) }
        for amount in Self.layouts(of: parts) {
            for label in ["", "Balance\n", "Balance ", "Full service\nBalance\n"] {
                let signed = label + amount
                for other in ["Invoice", label + unsigned.joined(separator: " "), label + unsigned.joined(separator: "\n"),
                              "Balance", unsigned.joined(separator: " ") + "\nBalance", "Rent\n" + unsigned.joined()] {
                    for more in ["", "\nRent\n£20", "\nThank you"] {
                        for (own, read) in [(other, signed + more), (signed + more, other), (other + more, signed + more)] where !own.isEmpty && sample.isNext() {
                            let page = TextReading.joining(own: own, read: read)
                            if !Self.has(amount, in: page) { lost.append("\([own, read]) → \(page.debugDescription)") }
                            // Beside a typed footer that isn't in the picture.
                            let beside = TextReading.joining(own: own, apart: own, seen: "", read: read)
                            if !Self.has(amount, in: beside) { lost.append("\([own, read]) apart → \(beside.debugDescription)") }
                        }
                    }
                }
            }
        }
        Self.expectNone(lost)
    }

    @Test(arguments: all.indices) func passagesKeepTheSign(shape: Int) {
        var lost: [String] = [], sample = Sample(count: shape)
        for plain in Self.layouts(of: Self.all[shape]) {
            // As it is, and with a part of it in bold, as in a text file.
            for amount in Set([plain] + Self.all[shape].map { plain.replacing($0, with: "**\($0)**", maxReplacements: 1) }).sorted() {
                for before in ["", "Balance\n", "Balance ", "Balance: ", "Rent\n£20\nBalance\n", "The balance today is\n", "It is due.\n"] {
                    for after in ["", "\nRent", "\nRent\n£20", "\nThank you for your payment.", " today."] {
                        for isFromScan in [false, true] where sample.isNext() {
                            let passages = FileText.split(before + amount + after, isFromScan: isFromScan)
                            if !passages.contains(where: { Self.has(amount, in: $0) }) || !passages.allSatisfy({ Self.isWhole(amount, in: $0) }) {
                                lost.append("\((before + amount + after).debugDescription) → \(passages)")
                            }
                        }
                    }
                }
            }
        }
        Self.expectNone(lost)
    }

    /// The prompts of a question and of a summary, the line that's shown, and a long file's
    /// excerpts and notes.
    @Test func promptsAndTheLineKeepTheSign() async throws {
        let filler = (1...160).map { "Paragraph \($0) is about the garden." }
        for (index, shape) in Self.all.enumerated() {
            let layouts = Self.layouts(of: shape)
            for amount in Self.isInFull ? layouts : [layouts[(index * 7) % layouts.count]] {
                let scan = TextReading.joining(own: "Invoice", apart: "Invoice", seen: "", read: "Balance\n" + amount + "\nThank you.")
                let short = FileText(pages: [scan], isFromScan: true)
                let long = FileText(pages: [(filler + ["Balance", amount] + filler).joined(separator: "\n")], isFromScan: true)
                for text in Self.isInFull || index % 4 == 0 ? [short, long] : [short] {
                    // Notes that leave the amount out, so that a prompt only has it from the file.
                    let model = FakeModel(limit: 1500) { _, rules in rules.contains("bullet") ? "• A garden" : "NOT FOUND" }
                    let answer = try await Asker(model: model).answer("What is the balance?", from: text)
                    #expect(model.prompts.count == 2 && model.prompts.allSatisfy { Self.isOnOneLine(amount, in: $0) && Self.isWhole(Self.forModel(amount), in: Self.forModel($0)) }, "\(amount.debugDescription)")
                    // Nothing says that a plain number isn't the page's.
                    #expect(shape == ["750"] || answer.line.map { Self.has(amount, in: $0.text) && Self.isWhole(amount, in: $0.text) } == true, "\(amount.debugDescription) → \(answer)")
                    // Every word of the file is in one of the parts, or in the only prompt.
                    _ = try await Asker(model: model).summary(of: text) { _ in }
                    let read = model.prompts.dropFirst(2)
                    #expect(read.contains { Self.isOnOneLine(amount, in: $0) } && read.allSatisfy { Self.isWhole(Self.forModel(amount), in: Self.forModel($0)) }, "\(amount.debugDescription)")
                    #expect((read.count > 1) == (text.passages.count > 100))

                    // And from the notes on a part into the last prompt.
                    let noting = FakeModel(limit: 1500) { _, rules in rules.hasPrefix("This is one part") ? "• Notes: " + amount + "\n• Rent" : "• Done" }
                    _ = try await Asker(model: noting).summary(of: long) { _ in }
                    let last = try #require(noting.prompts.last)
                    #expect(Self.bare(last).contains(Self.bare("Notes: " + amount + "Rent")), "\(amount.debugDescription)")
                }
                for budget in stride(from: 1, through: 60, by: 3) where Self.isInFull || index % 4 == 0 {
                    #expect(Self.isWhole(Self.forModel(amount), in: Self.forModel(long.text(of: long.excerpt(for: "What is the balance?", budget: budget)))))
                }
            }
        }
    }

    /// What the model may write for an amount like that, one line or several, bold or not,
    /// with a bullet once or on every line, and exactly the points it has.
    private static func replies(with amount: String, parts: [String]) -> [(reply: String, points: [String])] {
        var replies: [(String, [String])] = []
        for written in Set([amount, "**\(amount)**"] + parts.map { amount.replacing($0, with: "**\($0)**", maxReplacements: 1) }).sorted() {
            let lines = written.components(separatedBy: "\n"), apart = ["Balance", amount]
            for bullet in ["• ", "- ", "* "] {
                let each = lines.map { bullet + $0 }.joined(separator: "\n")
                for (end, more) in [("", []), ("\n\(bullet)Rent is due", ["Rent is due"]), ("\n\(bullet)Rent £20", ["Rent £20"]), ("\n\(bullet)£20", ["£20"])] {
                    replies.append((bullet + "Balance\n" + each + end, apart + more))
                    // In a list of dashes, a line "- £750" is one more point.
                    if bullet == "- ", amount.components(separatedBy: "\n").dropFirst().contains(where: { $0.hasPrefix("- ") }) { continue }
                    replies += [(bullet + "Balance: " + written + end, ["Balance: " + amount] + more), (bullet + written + end, [amount] + more),
                                (bullet + "Balance\n" + bullet + written + end, apart + more)]
                    if bullet == "- ", amount.hasPrefix("- ") { continue }
                    replies.append((bullet + "Balance\n" + written + end, apart + more))
                }
            }
            replies += [("Balance\n" + written, apart), ("1. Balance\n2. " + written, apart), ("1. Balance: " + written + "\n2. Rent", ["Balance: " + amount, "Rent"])]
        }
        return replies
    }

    @Test(arguments: all.indices) func pointsKeepTheSignAndNoMore(shape: Int) {
        var lost: [String] = [], sample = Sample(count: shape)
        for amount in Self.layouts(of: Self.all[shape]) {
            for (reply, expected) in Self.replies(with: amount, parts: Self.all[shape]) where sample.isNext() {
                let points = Asker.points(in: reply)
                if points.map(Self.bare) != expected.map(Self.bare) { lost.append("\(reply.debugDescription) → \(points)") }
            }
        }
        Self.expectNone(lost)
    }

    /// The same through the notch itself: what the summary shows, and what Copy gives.
    @MainActor @Test func whatsShownAndCopiedKeepsTheSignAndNoMore() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("signs-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try "Balance".write(to: file, atomically: true, encoding: .utf8)
        for shape in Self.all {
            let layouts = Self.layouts(of: shape)
            for amount in Self.isInFull ? layouts : Array(Set([layouts.first!, layouts.last!])) {
                // In a list of dashes, a line "- £750" is one more point.
                for bullet in amount.contains("\n- ") ? ["• "] : ["• ", "- "] {
                    let reply = "\(bullet)Balance\n\(bullet)\(amount)\n\(bullet)Rent"
                    let ask = AskService(findModel: { FakeModel { _, _ in reply } }, read: { _, _ in FileText(pages: ["Balance"]) })
                    ask.filesChanged([file])
                    ask.summarise()
                    await ask.job?.value
                    guard case .summary(let points) = ask.phase else { Issue.record("no summary"); continue }
                    #expect(points.map(Self.bare) == ["Balance", Self.bare(amount), "Rent"], "\(reply.debugDescription)")
                    #expect(ask.copyable.map(Self.bare) == Self.bare("• Balance • \(amount) • Rent"), "\(reply.debugDescription)")
                }
            }
        }
    }
}
