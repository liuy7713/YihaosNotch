import Foundation
import Testing
@testable import YihaosNotch

/// Signed amounts, laid out in every way, taken through every step from a page of a PDF to
/// what's shown and copied. Whatever the layout, no step may show the figure without the
/// sign, bracket, currency or "CR" it had.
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

    /// The first few of them: one wrong rule would otherwise be thousands of issues.
    private static func expectNone(_ lost: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(lost.isEmpty, "\(lost.count) lost, such as\n\(lost.prefix(6).joined(separator: "\n"))", sourceLocation: sourceLocation)
    }

    private static func has(_ amount: String, in text: String) -> Bool { bare(text).contains(bare(amount)) }

    /// Also with a dash too many, where a bullet can't be told from a minus: "£750 - CR".
    private static func hasOrMore(_ amount: String, in text: String) -> Bool {
        let wanted = bare(amount).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "-*")
        return bare(text).range(of: wanted, options: .regularExpression) != nil
    }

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

    @Test(arguments: shapes.indices) func passagesKeepTheSign(shape: Int) {
        var lost: [String] = [], sample = Sample(count: shape)
        for plain in Self.layouts(of: Self.shapes[shape]) {
            // As it is, and with a part of it in bold, as in a text file.
            for amount in Set([plain] + Self.shapes[shape].map { plain.replacing($0, with: "**\($0)**", maxReplacements: 1) }).sorted() {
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
        for (index, shape) in Self.shapes.enumerated() {
            let layouts = Self.layouts(of: shape)
            for amount in Self.isInFull ? layouts : [layouts[(index * 7) % layouts.count]] {
                let scan = TextReading.joining(own: "Invoice", apart: "Invoice", seen: "", read: "Balance\n" + amount + "\nThank you.")
                let short = FileText(pages: [scan], isFromScan: true)
                let long = FileText(pages: [(filler + ["Balance", amount] + filler).joined(separator: "\n")], isFromScan: true)
                for text in Self.isInFull || index % 4 == 0 ? [short, long] : [short] {
                    let model = FakeModel(limit: 1500) { _, rules in rules.contains("bullet") ? "- Balance\n" + amount : "NOT FOUND" }
                    let answer = try await Asker(model: model).answer("What is the balance?", from: text)
                    #expect(model.prompts.count == 2 && model.prompts.allSatisfy { Self.isWhole(amount, in: $0) }, "\(amount.debugDescription)")
                    #expect(answer.line.map { Self.isWhole(amount, in: $0.text) } == true, "\(amount.debugDescription) → \(answer)")
                    _ = try await Asker(model: model).summary(of: text) { _ in }
                    #expect(model.prompts.dropFirst(2).allSatisfy { Self.isWhole(amount, in: $0) }, "\(amount.debugDescription)")
                    #expect(model.prompts.last.map { Self.has(amount, in: $0) } == true, "\(amount.debugDescription)")
                }
                for budget in stride(from: 1, through: 60, by: 3) where Self.isInFull || index % 4 == 0 {
                    #expect(Self.isWhole(amount, in: long.text(of: long.excerpt(for: "What is the balance?", budget: budget))))
                }
            }
        }
    }

    /// What the model may write for an amount like that, one line or several, bold or not,
    /// with a bullet once or on every line.
    private static func replies(with amount: String, parts: [String]) -> [String] {
        var replies: [String] = []
        for written in Set([amount, "**\(amount)**"] + parts.map { amount.replacing($0, with: "**\($0)**", maxReplacements: 1) }).sorted() {
            let lines = written.components(separatedBy: "\n")
            for end in ["", "\n- Rent is due", "\n- Rent £20"] {
                replies += ["- Balance: " + written + end, "- Balance\n" + written + end, "- " + written + end, "Balance\n" + written + end,
                            "- Balance\n" + lines.map { "- " + $0 }.joined(separator: "\n") + end, "• Balance\n" + written + end,
                            "1. Balance\n2. " + written + end, "Balance:\n" + lines.map { "- " + $0 }.joined(separator: "\n") + end]
            }
        }
        return replies
    }

    @Test(arguments: shapes.indices) func pointsKeepTheSign(shape: Int) {
        var lost: [String] = [], sample = Sample(count: shape)
        for amount in Self.layouts(of: Self.shapes[shape]) {
            for reply in Self.replies(with: amount, parts: Self.shapes[shape]) where sample.isNext() {
                let points = Asker.points(in: reply)
                if !points.contains(where: { Self.hasOrMore(amount, in: $0) }) { lost.append("\(reply.debugDescription) → \(points)") }
            }
        }
        Self.expectNone(lost)
    }

    /// The same through the notch itself: what the summary shows, and what Copy gives.
    @MainActor @Test func whatsShownAndCopiedKeepsTheSign() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("signs-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try "Balance".write(to: file, atomically: true, encoding: .utf8)
        for shape in Self.shapes {
            for amount in Set([Self.layouts(of: shape).first!, Self.layouts(of: shape).last!]) {
                let reply = "- Balance\n" + amount
                let ask = AskService(findModel: { FakeModel { _, _ in reply } }, read: { _, _ in FileText(pages: ["Balance"]) })
                ask.filesChanged([file])
                ask.summarise()
                await ask.job?.value
                guard case .summary(let points) = ask.phase else { Issue.record("no summary"); continue }
                #expect(points.contains { Self.has(amount, in: $0) }, "\(points)")
                #expect(ask.copyable.map { Self.has(amount, in: $0) } == true)
            }
        }
    }
}
