import AppKit
import Foundation
import PDFKit
import Testing
@testable import YihaosNotch

private let lease = """
    ASSURED SHORTHOLD TENANCY
    Property: Flat 4, 12 Example Street
    1. The rent is £1,450 a month, due on the first day of each month.
    2. The deposit is £1,670. It is held in a protected scheme.
    3. The tenant must not keep any animal at the property without written consent.
    4. The tenant pays for gas, electricity and council tax. The landlord pays for water.
    5. Either party may end the tenancy by giving two months' notice in writing.
    """

private let notice = """
    停水通知
    因管道维修，本小区将于12月3日上午9点至下午5点停水。请提前储水。
    如有疑问，请致电物业服务中心。
    """

struct FileTextTests {
    @Test func splitsIntoLinesAndSentences() {
        let text = FileText(pages: [lease])
        #expect(text.passages.contains { $0.text == "It is held in a protected scheme." })
        #expect(text.passages.allSatisfy { $0.page == nil })
        #expect(FileText.split("One.\n\n---\n\nTwo.") == ["One.", "Two."])
        #expect(FileText.split("").isEmpty)
    }

    @Test func joinsWhatThePageWrapped() {
        #expect(FileText.split("The rent is due on the\nfirst day of the month.") == ["The rent is due on the first day of the month."])
        #expect(FileText.split("a protec-\nted scheme") == ["a protected scheme"])
        #expect(FileText.split("因管道维修，本小区将于十二月三\n日停水。") == ["因管道维修，本小区将于十二月三日停水。"])
        // Lines that stand on their own stay so.
        #expect(FileText.split("Rent\nDeposit") == ["Rent", "Deposit"])
    }

    @Test func cutsWhatNeverEnds() {
        let pieces = FileText.split(String(repeating: "word ", count: 300))
        #expect(pieces.count > 3)
        #expect(pieces.allSatisfy { $0.count <= FileText.longest && !$0.hasPrefix(" ") })
        #expect(pieces.joined(separator: " ").split(separator: " ").count == 300)
    }

    @Test(arguments: [
        ("How much is the rent?", "£1,450"),
        ("Who pays for the water?", "landlord pays for water"),
        ("Can I keep animals?", "any animal"),
        ("How much notice do I have to give?", "two months' notice"),
    ])
    func findsTheLine(question: String, line: String) throws {
        let closest = try #require(FileText(pages: [lease]).closest(to: question))
        #expect(closest.text.contains(line))
    }

    @Test func findsTheLineInChinese() throws {
        #expect(try #require(FileText(pages: [notice]).closest(to: "什么时候停水？")).text.contains("停水"))
        #expect(try #require(FileText(pages: [notice]).closest(to: "物业电话是多少")).text.contains("物业"))
    }

    @Test func noLineWhenNothingMatches() {
        #expect(FileText(pages: [lease]).closest(to: "Zebra crossings?") == nil)
        #expect(FileText(pages: [lease]).closest(to: "") == nil)
        #expect(FileText(pages: []).closest(to: "rent") == nil)
    }

    @Test func theAnswersLineIsNotItsHeading() {
        let text = FileText(pages: ["Licence\nMIT. The names of other apps belong to their makers.\nSupport\nOpen an issue."])
        #expect(text.closest(to: "What licence is it under?")?.text == "Licence")
        let read = Array(text.passages.indices)
        #expect(text.closest(to: "What licence is it under?", answer: "MIT", among: read)?.text == "MIT.")
    }

    @Test func aWordInCommonIsNotEnoughForALine() {
        let text = FileText(pages: [lease])
        let read = Array(text.passages.indices)
        #expect(text.closest(to: "How many water sports clubs does the village council sponsor?", answer: nil, among: read) == nil)
        #expect(text.closest(to: "Can I keep a goat or other animal?", answer: nil, among: read)?.text.contains("animal") == true)
    }

    @Test func knowsThePage() {
        let text = FileText(pages: ["The first page.", "", "Bicycles go in the shed."])
        #expect(text.closest(to: "Where do bicycles go?") == .init(text: "Bicycles go in the shed.", page: 3))
    }

    @Test func partsHoldEverythingOnceWithinTheBudget() {
        let text = FileText(pages: [(1...200).map { "Line number \($0) says something." }.joined(separator: "\n")])
        let parts = text.parts(budget: 300)
        #expect(parts.count > 5)
        #expect(parts.allSatisfy { part in part.split(separator: "\n").reduce(0) { $0 + FileText.weight(of: $1) } <= 300 })
        #expect(parts.joined(separator: "\n") == text.whole)
    }

    @Test func excerptIsInOrderWithNeighbours() {
        var lines = (1...200).map { "Filler number \($0) goes on." }
        lines[150] = "Bicycles go in the shed."
        lines[20] = "The shed is locked at night."
        let text = FileText(pages: [lines.joined(separator: "\n")])
        let excerpt = text.text(of: text.excerpt(for: "bicycles in the shed", budget: 200))
        #expect(excerpt.contains("Filler number 150 ") && excerpt.contains("Filler number 152 "))
        let night = excerpt.range(of: "locked"), shed = excerpt.range(of: "Bicycles")
        #expect(night != nil && shed != nil && night!.lowerBound < shed!.lowerBound)
        // Nothing matches: the beginning.
        #expect(text.text(of: text.excerpt(for: "zebra", budget: 60)).hasPrefix("Filler number 1 goes on."))
    }
}

/// Replies from a script, and what it was asked.
final class FakeModel: AskModel, @unchecked Sendable {
    let limit: Int
    private let lock = NSLock()
    private var asked: [String] = []
    private let answer: @Sendable (_ prompt: String, _ rules: String) throws -> String?
    var prompts: [String] { lock.withLock { asked } }

    /// nil never replies.
    init(limit: Int = 4096, _ answer: @escaping @Sendable (String, String) throws -> String?) {
        self.limit = limit
        self.answer = answer
    }

    func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
        lock.withLock { asked.append(prompt) }
        return AsyncThrowingStream { continuation in
            do {
                guard let reply = try answer(prompt, rules) else { return }
                continuation.yield(String(reply.prefix(5)))
                continuation.yield(reply)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }
}

struct AskerTests {
    private let text = FileText(pages: [lease])

    @Test func answersWithTheLineItCameFrom() async throws {
        let model = FakeModel { _, _ in "The rent is £1,450 a month." }
        let answer = try await Asker(model: model).answer("What do I pay?", from: text)
        #expect(answer.text == "The rent is £1,450 a month.")
        #expect(answer.line?.text.contains("£1,450") == true)
        #expect(model.prompts.count == 1)
        #expect(model.prompts[0].contains("two months' notice"))
    }

    @Test func looksAgainAtTheClosestLinesBeforeGivingUp() async throws {
        let model = FakeModel { prompt, _ in
            prompt.contains("council tax") ? "NOT FOUND" : "Only with written consent."
        }
        let answer = try await Asker(model: model).answer("Can I keep an animal?", from: text)
        #expect(answer.text == "Only with written consent.")
        #expect(model.prompts.count == 2)
    }

    @Test func saysWhenTheFileDoesNot() async throws {
        let model = FakeModel { _, _ in "NOT FOUND" }
        let near = try await Asker(model: model).answer("Is there water damage?", from: text)
        #expect(near.text == nil && near.line?.text.contains("water") == true)
        let nothing = try await Asker(model: model).answer("Zebra crossings?", from: text)
        #expect(nothing == .init())
    }

    @Test(arguments: ["NOT FOUND", "Not found.", "**NOT FOUND**", "", "The document does not say.",
                      "The document doesn’t mention parking.", "文档不说。", "文件中没有说明。",
                      "NOT FOUND\nThe lease is about rent.", "Not found in the document."])
    func tellsWhenThereIsNoAnswer(reply: String) { #expect(Asker.found(in: reply) == nil) }

    @Test(arguments: ["No.", "No, pets are not allowed.", "£1,450", "The landlord pays, but not for gas.", "不可以。",
                      "HTTP 404 Not Found", "404 means the page was not found."])
    func keepsAnswersThatOnlySoundLikeIt(reply: String) { #expect(Asker.found(in: reply) == reply) }

    @Test func looksForAQuestionInTheFilesLanguageToo() async throws {
        let model = FakeModel { _, rules in rules.hasPrefix("Translate") ? "How much is the deposit?" : "1,670英镑。" }
        let answer = try await Asker(model: model).answer("押金是多少？", from: text)
        #expect(answer.line?.text.contains("deposit") == true)
        #expect(model.prompts.last?.hasSuffix("Answer in Chinese.") == true)
        #expect(Asker.languages(of: text, and: "How much is the deposit?") == nil)
        #expect(Asker.languages(of: FileText(pages: [notice]), and: "什么时候停水？") == nil)
        #expect(Asker.languages(of: FileText(pages: [notice]), and: "When is the water off?")?.question == "English")
    }

    /// Two pages with other dates for the same thing, too far apart to be read together.
    private static func long(_ early: String, _ late: String) -> FileText {
        let filler = (1...400).map { "Filler number \($0) goes on about nothing much." }.joined(separator: "\n")
        return FileText(pages: [early, filler, late, filler])
    }

    @Test func neverQuotesWhatWasNotRead() async throws {
        // The better match for the answer's words is on page 3, but only page 1 was read.
        let text = Self.long("The boiler warranty ends on 5 May 2027.", "Ends 5 May 2027: the lease, the 5 May 2027 one.")
        let page1 = 0, page3 = try #require(text.passages.firstIndex { $0.page == 3 })
        let answer = Asker.answer("It ends on 5 May 2027.", to: "When does it end?", from: text, read: [page1])
        #expect(answer.line?.page == 1)
        #expect(Asker.answer("It ends on 5 May 2027.", to: "When does it end?", from: text, read: [page3]).line?.page == 3)
        #expect(Asker.answer("It ends on 5 May 2027.", to: "When does it end?", from: text, read: [5, 6]).line == nil)
    }

    @Test func everyQuoteWasInThePrompt() async throws {
        let text = Self.long("The boiler warranty ends on 5 May 2027.", "The roof warranty ends on 9 June 2031.")
        for (question, reply) in [("When does the boiler warranty end?", "On 5 May 2027."),
                                  ("When does the roof warranty end?", "On 9 June 2031."),
                                  ("When does the roof warranty end?", "On 5 May 2027."),
                                  ("Filler number 77?", "NOT FOUND"), ("保修什么时候结束？", "2027年5月5日。")] {
            let model = FakeModel(limit: 1500) { _, rules in rules.hasPrefix("Translate") ? "When does the warranty end?" : reply }
            let answer = try await Asker(model: model).answer(question, from: text)
            if let line = answer.line { #expect(model.prompts.last?.contains(line.text) == true) }
        }
    }

    /// Words can't show whether a line bears an answer out, so none is said to. The line that
    /// contradicts one is the most useful to see.
    @Test(arguments: [
        ("Is the rent £1,500 a month?", "The rent is £1,500 a month.", "£1,450"),
        ("How much is the rent?", "The rent is £1,500 a month.", "£1,450"),
        ("Can I keep animals?", "Yes, you can keep any animal at the property.", "must not keep any animal"),
        ("Is the deposit -£1,670?", "The deposit is -£1,670.", "The deposit is £1,670"),
        ("押金是多少？\nHow much is the deposit?", "押金是1670英镑。", "£1,670"),
        ("谁付水费？\nWho pays for the water?", "房东付。", "landlord pays for water"),
    ])
    func showsTheClosestLineEvenIfItSaysOtherwise(question: String, reply: String, line: String) {
        let answer = Asker.answer(reply, to: question, from: text, read: Array(text.passages.indices))
        #expect(answer.text == reply)
        #expect(answer.line?.text.contains(line) == true)
    }

    @Test func theSecondLookQuotesOnlyWhatItRead() async throws {
        let model = FakeModel { prompt, _ in prompt.contains("ASSURED") ? "NOT FOUND" : "The landlord pays for water." }
        let answer = try await Asker(model: model).answer("Who pays for the water?", from: text)
        #expect(model.prompts.count == 2)
        #expect(model.prompts.last?.contains(try #require(answer.line).text) == true)
    }

    @Test func readsLessWhenItWasTooMuch() async throws {
        let model = FakeModel { prompt, _ in
            if prompt.count > 5000 { throw AskError.tooLong }
            return "Line 7."
        }
        let long = FileText(pages: [(1...2000).map { "Line number \($0) says something." }.joined(separator: "\n")])
        #expect(try await Asker(model: model).answer("What does line 7 say?", from: long).text == "Line 7.")
        await #expect(throws: AskError.tooLong) {
            try await Asker(model: FakeModel { _, _ in throw AskError.tooLong }).answer("What?", from: long)
        }
    }

    private actor Seen {
        var all: [Asker.Progress] = []
        func add(_ progress: Asker.Progress) { all.append(progress) }
    }

    @Test func summarisesALongFileInParts() async throws {
        let long = FileText(pages: [(1...600).map { "Line number \($0) says something." }.joined(separator: "\n")])
        let model = FakeModel { _, rules in rules.hasPrefix("This is one part") ? "- A point.\n- Another." : "- All of it." }
        let count = long.parts(budget: 4096 - 750 - 1).count
        #expect(count > 1)
        let seen = Seen()
        let (stream, continuation) = AsyncStream.makeStream(of: Asker.Progress.self)
        #expect(try await Asker(model: model).summary(of: long) { continuation.yield($0) } == "- All of it.")
        continuation.finish()
        for await progress in stream { await seen.add(progress) }
        #expect(await seen.all.prefix(count) == (1...count).map { .part($0, of: count) }[...])
        #expect(await seen.all.last == .summary("- All of it."))
        #expect(model.prompts.count == count + 1)
        #expect(model.prompts.last?.contains("A point.\nAnother.") == true)
        // With the file's own beginning.
        #expect(model.prompts.last?.contains("Line number 1 says") == true)
    }

    @Test func aBookIsTooLongToSummarise() async {
        let book = FileText(pages: [String(repeating: "This sentence goes on for a while, as they do in books. ", count: 12000)])
        let model = FakeModel { _, _ in "- A point." }
        await #expect(throws: AskError.endless) { try await Asker(model: model).summary(of: book) { _ in } }
        #expect(model.prompts.isEmpty)
    }

    @Test func takesBulletsOffPoints() {
        #expect(Asker.points(in: "- One\n* Two\n• **Three**\n1. Four\n\n2024 was dry\n-") == ["One", "Two", "Three", "Four", "2024 was dry"])
        #expect(Asker.points(in: "-Tight\n–Dash") == ["Tight", "Dash"])
        #expect(Asker.points(in: "- - Twice\n• - Mixed") == ["Twice", "Mixed"])
        #expect(Asker.points(in: "**Rent** is due\n- 5 degrees") == ["Rent is due", "5 degrees"])
    }

    private static func prompt(_ page: String, isFromScan: Bool = true) -> String {
        let text = FileText(pages: [page], isFromScan: isFromScan)
        let read = text.text(of: Array(text.passages.indices))
        #expect(text.parts(budget: 100_000) == [read])
        return read
    }

    /// Apple's model leaves out a minus on a line of its own, so it reads them on one.
    @Test func theModelReadsAnAmountOnOneLine() {
        for (page, read) in [
            ("Current\n£1,240\nSavings\n-\n£385\nBoth as of March", "Current\n£1,240\nSavings\n-£385\nBoth as of March"),
            ("First\nUSD\n9,150\nSecond\n−\nUSD\n2,730", "First\nUSD 9,150\nSecond\n-USD 2,730"),
            // What macOS gives for a minus that's a little apart, and in a column.
            ("Savings\n- £385.00", "Savings\n-£385.00"), ("Second\n- USD\n2,730", "Second\n-USD 2,730"),
            ("Current\nSavings\n£1,240.00\n- £385.00\n- £12.00", "Current\nSavings\n£1,240.00\n-£385.00\n-£12.00"),
            ("Balance\n(\n£\n750\n)", "Balance\n(£750)"), ("Balance\n£750\nCR\nRent\n£20", "Balance\n£750 CR\nRent\n£20"),
            ("Balance\n-\n4\n%", "Balance\n-4%"),
            // With a unit it's no list.
            ("Low\n- 5 °C\nChange\n- 12 kg\n- 3 mph\n- £20", "Low\n-5 °C\nChange\n-12 kg\n-3 mph\n-£20"), ("支出\n- 20万元", "支出：-20万元"),
            // In Chinese it needs to come after its name too.
            ("一月利润\n¥5,200\n二月利润\n-\n¥1,860", "一月利润\n¥5,200\n二月利润：-¥1,860"),
        ] { #expect(Self.prompt(page) == read) }
        #expect(Self.prompt("Balance\n-\n£750", isFromScan: false) == "Balance\n-£750")
        // People see it as the file has it.
        #expect(FileText(pages: ["Balance\n-\n£750"], isFromScan: true).passages.map(\.text) == ["Balance\n-\n£750"])
    }

    /// A dash that isn't a minus mustn't become one.
    @Test func otherDashesArentJoinedToAnAmount() {
        for page in [
            // Empty cells, with other rows to tell by or only the headings.
            "Rent\n£500\n£20\nWater\n-\n£35\nGas\n£41\n-", "Item\nPaid\nDue\nWater\n-\n£35", "Water\n-\n-\n£35", "Rent\n£500\n-\n£20",
            // Between a name and its amount in every row, also with a total.
            "Rent\n-\n£500\nWater\n-\n£35", "Rent\n-\n£500\nWater\n-\n£35\nTotal\n£535",
            // Lists, and nothing to pay.
            "Bring\n- a pen\n- £20\n- lunch", "Bring\n- 2 pens\n- £20\n- 3 notebooks", "Bring\n- 2 pens\n-\n£20\n- 3 notebooks",
            "Bring\n- 1 pen\n- £20\n- 1 bag", "带上\n- 2支笔\n- ¥20\n- 3本书", "Deposit\n-\n3 months", "Gas\n£41\n-\nThank you",
        ] { #expect(Self.prompt(page) == page, "\(page.debugDescription)") }
        // In a text file a dash and a space is mostly a bullet.
        #expect(Self.prompt("Amounts\n- £750\n- £20", isFromScan: false) == "Amounts\n- £750\n- £20")
        #expect(Self.prompt("Balance\n———\n£750") == "Balance\n£750")
    }

    /// A scanned page in the same PDF says nothing about how the typed ones are written.
    @Test func aScannedPageLeavesTheTypedOnesAlone() {
        let typed = "Amounts\n- £750\n- £20", scan = "Savings\n- £385.00"
        let text = FileText(pages: [typed, scan], scanned: [1])
        let expected = typed + "\n\nSavings\n-£385.00"
        #expect(text.isFromScan && text.text(of: Array(text.passages.indices)) == expected.replacing("\n\n", with: "\n"))
        #expect(text.parts(budget: 100_000) == [text.text(of: Array(text.passages.indices))])
        #expect(text.passages.map(\.page) == [1, 1, 1, 2])
    }

    /// One is as wrong as the other: a minus that's gone, or a bullet taken for one.
    @Test func amountBulletsKeepTheirPolarity() {
        for amount in ["£750", "USD 750", "£750 due", "5% VAT", "750", "(£750)", "£750 CR", "£750 paid in October", "approx. £750"] {
            for bullet in ["- ", "• ", "* ", "1. ", "– "] {
                #expect(Asker.points(in: bullet + amount) == [amount])
                #expect(Asker.points(in: "\(bullet)Balance\n\(bullet)\(amount)\n\(bullet)Rent") == ["Balance", amount, "Rent"])
                for sign in ["- ", "-", "−", "– "] {
                    #expect(Asker.points(in: bullet + sign + amount) == [sign + amount])
                    #expect(Asker.points(in: "\(bullet)Balance\n\(bullet)\(sign)\(amount)\n\(bullet)Rent") == ["Balance", sign + amount, "Rent"])
                }
            }
        }
    }

    /// The points of a long file's parts are all that's left of it for its summary.
    @Test func aMinusIsNotABullet() {
        #expect(Asker.points(in: "-5 degrees\n- -£750 balance\n• –£20 fee\n- -(£5)\n- **-£7** left\n- −£8")
            == ["-5 degrees", "-£750 balance", "–£20 fee", "-(£5)", "-£7 left", "−£8"])
        #expect(Asker.points(in: "- -USD 750 balance\n- -GBP 750\n- -US$750\n- -Rs. 750\n- –CHF 750\n-EUR 750 fee\n- -.5% growth\n- -approx. £750")
            == ["-USD 750 balance", "-GBP 750", "-US$750", "-Rs. 750", "–CHF 750", "-EUR 750 fee", "-.5% growth", "-approx. £750"])
        // It could be either.
        #expect(Asker.points(in: "- - £750\n- - USD 750\n- - Rent") == ["- £750", "- USD 750", "Rent"])
        // Written as the file has it, on lines of their own.
        #expect(Asker.points(in: "- Balance\n-\nUSD 750\n- Rent\n£500\n-\n- Water\n-") == ["Balance", "- USD 750", "Rent", "£500 -", "Water"])
        #expect(Asker.points(in: "- Balance\n-\nUSD\n750\n- Rent\n-\n**£750**\n- Due in 5 days") == ["Balance", "- USD 750", "Rent", "- £750", "Due in 5 days"])
        // The bullet that's asked for: a dash is the amount's then.
        #expect(Asker.points(in: "• Balance\n- £750\n• Rent\n£500\n-\n• Water") == ["Balance", "- £750", "Rent", "£500 -", "Water"])
        #expect(Asker.points(in: "• Balance\n− £750\n• Fee\n-£20") == ["Balance", "− £750", "Fee", "-£20"])
        #expect(Asker.points(in: "Balance\n- £750") == ["Balance", "- £750"])
        // But not in a list of dashes, also one under a point.
        #expect(Asker.points(in: "- Balance\n- £750\n- - £20") == ["Balance", "£750", "- £20"])
        #expect(Asker.points(in: "The amounts:\n- £750") == ["The amounts:", "£750"])
        #expect(Asker.points(in: "• Amounts\n  - £750\n  - - £20") == ["Amounts", "£750", "- £20"])
        #expect(Asker.points(in: "• Amounts\n- £750\n- £20") == ["Amounts", "£750", "£20"])
        #expect(Asker.points(in: "- Rent\n-\n- £750") == ["Rent", "£750"])
        // Points that only happen to be beside one.
        #expect(Asker.points(in: "• Paid in USD\n• £750\n• Balance: £20 -\n• £30") == ["Paid in USD", "£750", "Balance: £20 -", "£30"])
        #expect(Asker.points(in: "- Paid in USD\n- 5 days' notice\n- Rent is £750\n- 2 keys\n- Late fees") == ["Paid in USD", "5 days' notice", "Rent is £750", "2 keys", "Late fees"])
    }
}

/// Holds a reply back until it's let go, so that things can happen meanwhile.
final class Gate: @unchecked Sendable {
    private let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    private let (arrivals, arrived) = AsyncStream.makeStream(of: Void.self)
    func open() { continuation.finish() }
    func pass() async {
        arrived.finish()
        for await _ in stream {}
    }
    /// Until someone is waiting at it.
    func reached() async { for await _ in arrivals {} }
}

/// Replies once its gate is open, and says whether it was cancelled.
private final class SlowModel: AskModel, @unchecked Sendable {
    let limit = 4096
    let gate = Gate(), ended = Gate()
    func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [gate] in
                await gate.pass()
                continuation.yield("£1,450 a month.")
                continuation.finish()
            }
            continuation.onTermination = { [ended] reason in
                task.cancel()
                if case .cancelled = reason { ended.open() }
            }
        }
    }
}

@MainActor
final class AskServiceTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let pdf: URL

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        pdf = folder.appendingPathComponent("lease.pdf")
        try "£1,450".write(to: pdf, atomically: true, encoding: .utf8)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Reads the file's text as it is, with `lease` for company.
    private func service(_ model: (any AskModel)?, during: Gate? = nil,
                         isCurrent: @escaping AskService.Verifier = { await $0.isCurrent($1) },
                         identify: (AskService.Identifier)? = nil,
                         checkSigns: @escaping AskService.SignChecker = { SignCheck.amounts(in: $0, against: $1) }) -> AskService {
        let read: AskService.Reader = { file, progress in
            let text = try String(contentsOf: file, encoding: .utf8)
            progress(0.5)
            await during?.pass()
            try Task.checkCancellation()
            return FileText(pages: ["The rent is \(text) a month."])
        }
        guard let identify else {
            return AskService(findModel: { model }, read: read, isCurrent: isCurrent, checkSigns: checkSigns)
        }
        return AskService(findModel: { model }, read: read, isCurrent: isCurrent, identify: identify, checkSigns: checkSigns)
    }

    /// Deletes it and makes another of the same name.
    private func replace(_ text: String = "£9,999") async throws {
        try FileManager.default.removeItem(at: pdf)
        try await Task.sleep(for: .milliseconds(20))
        try text.write(to: pdf, atomically: false, encoding: .utf8)
    }

    /// Puts another file in its place, of the same size and dates: the same number of bytes,
    /// edited at the same time as the first.
    private func swap(_ text: String) throws {
        let dates = try FileManager.default.attributesOfItem(atPath: pdf.path)
        let other = folder.appendingPathComponent("other")
        try text.write(to: other, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: dates[.modificationDate]!,
                                               .creationDate: dates[.creationDate]!], ofItemAtPath: other.path)
        _ = try FileManager.default.replaceItemAt(pdf, withItemAt: other, options: .usingNewMetadataOnly)
    }

    @Test func aRevisionKnowsAFileOfTheSameSizeAndDate() async throws {
        let before = try #require(await FileRevision.of(pdf))
        #expect(await before.isCurrent(pdf))
        // A mark on the file isn't a change to it.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pdf.path)
        #expect(await before.isCurrent(pdf))
        try swap("£9,999")
        #expect(await !before.isCurrent(pdf))
        try FileManager.default.removeItem(at: pdf)
        #expect(await !before.isCurrent(pdf))
        #expect(await FileRevision.of(pdf) == nil)
    }

    @Test func aRevisionSeesInsideAFolder() async throws {
        let inner = folder.appendingPathComponent("a.pages/Data/x")
        try FileManager.default.createDirectory(at: inner.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "one".write(to: inner, atomically: true, encoding: .utf8)
        let package = folder.appendingPathComponent("a.pages")
        let before = try #require(await FileRevision.of(package))
        #expect(await before.isCurrent(package))
        try "two".write(to: inner, atomically: true, encoding: .utf8)
        #expect(await !before.isCurrent(package))
    }

    @Test func swappedBeforeAQuestionReadsTheNewFile() async throws {
        let model = FakeModel { prompt, _ in prompt.contains("£1,450") ? "£1,450" : "£9,999" }
        let ask = service(model)
        ask.filesChanged([pdf])
        for (swapped, expected) in [(false, "£1,450"), (true, "£9,999")] {
            if swapped { try swap("£9,999") }
            ask.draft = "How much is the rent?"
            ask.submit()
            await ask.job?.value
            #expect(ask.copyable == expected)
        }
    }

    @Test func swappedWhileReadingOrAnsweringPublishesNothing() async throws {
        let reading = Gate()
        let first = service(FakeModel { _, _ in "£1,450" }, during: reading)
        first.filesChanged([pdf])
        first.summarise()
        await reading.reached()
        try swap("£9,999")
        reading.open()
        await first.job?.value
        #expect(first.phase == .failed(AskService.message(for: AskError.changed)) && first.copyable == nil)

        let model = SlowModel()
        let second = service(model)
        second.filesChanged([pdf])
        second.summarise()
        await model.gate.reached()
        try swap("£1,450")
        model.gate.open()
        await second.job?.value
        #expect(second.phase == .failed(AskService.message(for: AskError.changed)) && second.copyable == nil)
    }

    @Test(arguments: [false, true]) func swappedWhileTheSignsAreCheckedPublishesNothing(isQuestion: Bool) async throws {
        let checking = Gate()
        let ask = service(FakeModel { _, _ in "£1,450" }, checkSigns: { _, _ in await checking.pass(); return ["£1,450"] })
        ask.filesChanged([pdf])
        ask.draft = "How much is the rent?"
        if isQuestion { ask.submit() } else { ask.summarise() }
        await checking.reached()
        try swap("£9,999")
        checking.open()
        await ask.job?.value
        #expect(ask.phase == .failed(AskService.message(for: AskError.changed)) && ask.copyable == nil && ask.signNote == nil)
    }

    @Test func swappedWithAnAnswerShowingTakesItAway() async throws {
        let ask = service(FakeModel { _, _ in "£1,450" })
        ask.filesChanged([pdf])
        ask.summarise()
        await ask.job?.value
        ask.panelClosed()
        ask.panelOpened()
        await ask.check?.value
        #expect(ask.copyable != nil)
        ask.panelClosed()
        try swap("£9,999")
        ask.panelOpened()
        await ask.check?.value
        #expect(ask.phase == .closed && ask.copyable == nil)
    }

    /// Holds up the look at the file once the panel has been opened again.
    private final class SlowDisk: @unchecked Sendable {
        private let lock = NSLock()
        private var gate: Gate?
        func hold(_ gate: Gate) { lock.withLock { self.gate = gate } }
        func look() async { await lock.withLock { gate }?.pass() }
    }

    @Test(arguments: [false, true])
    func nothingShowsWhileTheFileIsLookedAtAgain(swapped: Bool) async throws {
        let disk = SlowDisk(), gate = Gate()
        let ask = service(FakeModel { _, _ in "£1,450" }, isCurrent: {
            await disk.look()
            return await $0.isCurrent($1)
        })
        ask.filesChanged([pdf])
        ask.summarise()
        await ask.job?.value
        #expect(ask.copyable == "• £1,450" && !ask.isVerifying)
        ask.panelClosed()
        if swapped { try swap("£9,999") }
        disk.hold(gate)
        ask.panelOpened()
        // At once, and for as long as the look takes.
        #expect(ask.isVerifying && ask.copyable == nil)
        await gate.reached()
        #expect(ask.isVerifying && ask.copyable == nil)
        // Closing and opening again doesn't let it through.
        ask.panelClosed()
        #expect(ask.copyable == nil)
        gate.open()
        await ask.check?.value
        #expect(!ask.isVerifying)
        #expect(ask.copyable == (swapped ? nil : "• £1,450"))
        #expect((ask.phase == .closed) == swapped)
    }

    @Test(arguments: [false, true])
    func theQuestionIsHiddenWithItsAnswer(swapped: Bool) async throws {
        let disk = SlowDisk(), gate = Gate()
        let ask = service(FakeModel { _, _ in "£1,450" }, isCurrent: {
            await disk.look()
            return await $0.isCurrent($1)
        })
        ask.filesChanged([pdf])
        ask.draft = "How much is the rent?"
        ask.submit()
        #expect(ask.shownQuestion == "How much is the rent?")
        await ask.job?.value
        #expect(ask.shownQuestion == "How much is the rent?" && ask.copyable == "£1,450")
        ask.panelClosed()
        if swapped { try swap("£9,999") }
        disk.hold(gate)
        ask.panelOpened()
        #expect(ask.shownQuestion == nil && ask.copyable == nil)
        await gate.reached()
        #expect(ask.shownQuestion == nil && ask.copyable == nil)
        gate.open()
        await ask.check?.value
        #expect(ask.shownQuestion == (swapped ? nil : "How much is the rent?"))
        #expect(ask.copyable == (swapped ? nil : "£1,450"))
    }

    @Test func aNewQuestionTakesOverFromTheLook() async throws {
        let disk = SlowDisk(), gate = Gate()
        let ask = service(FakeModel { _, _ in "£1,450" }, isCurrent: {
            await disk.look()
            return await $0.isCurrent($1)
        })
        ask.filesChanged([pdf])
        ask.summarise()
        await ask.job?.value
        disk.hold(gate)
        ask.panelOpened()
        let look = ask.check
        ask.draft = "How much is the rent?"
        ask.submit()
        #expect(ask.isWorking && !ask.isVerifying)
        gate.open()
        await look?.value
        await ask.job?.value
        #expect(ask.copyable == "£1,450")
    }

    @Test func toldOfAReplacementItDropsEverything() async throws {
        let model = SlowModel()
        let ask = service(model)
        ask.filesChanged([pdf])
        ask.summarise()
        let job = ask.job
        await model.gate.reached()
        ask.fileReplaced()
        #expect(ask.phase == .closed)
        model.gate.open()
        await job?.value
        #expect(ask.phase == .closed && ask.copyable == nil && ask.isOffered)
    }

    @Test(.timeLimit(.minutes(5))) func stopCancelsTheReadingAndTheModel() async throws {
        let reading = Gate()
        let first = service(FakeModel { _, _ in "no" }, during: reading)
        first.filesChanged([pdf])
        first.summarise()
        let job = first.job
        await reading.reached()
        first.stop()
        reading.open()
        await job?.value
        #expect(first.phase == .closed && !first.holdsPanel)

        let model = SlowModel()
        let second = service(model)
        second.filesChanged([pdf])
        second.summarise()
        let stopped = second.job
        await model.gate.reached()
        second.stop()
        await stopped?.value
        // The model was told to stop, too.
        await model.ended.pass()
        #expect(second.phase == .closed && second.growing.isEmpty)
    }

    @Test func onlyForOneDocumentAndWithAModel() {
        let ask = service(FakeModel { _, _ in "" })
        #expect(!ask.isOffered)
        ask.filesChanged([pdf])
        #expect(ask.isOffered)
        ask.filesChanged([pdf, URL(fileURLWithPath: "/nowhere/b.pdf")])
        #expect(!ask.isOffered)
        ask.filesChanged([URL(fileURLWithPath: "/nowhere/photo.jpg")])
        #expect(!ask.isOffered)

        let without = service(nil)
        without.filesChanged([pdf])
        #expect(!without.isOffered)
        without.open()
        #expect(without.phase == .closed)
    }

    // MARK: A question that was never sent

    /// The pointer left, or the Mac slept.
    private func reopen(_ ask: AskService) {
        ask.panelHidden()
        ask.panelClosed()
        ask.panelOpened()
        if ask.phase == .closed { ask.open() }
    }

    private func typing(_ ask: AskService) {
        ask.filesChanged([pdf])
        ask.open()
        ask.draft = "Which page?"
    }

    @Test func anUnsentQuestionIsStillThere() async {
        let ask = service(FakeModel { _, _ in "£1,450" })
        var released = 0
        ask.releaseKeyboard = { released += 1 }
        typing(ask)
        for _ in 1...2 {
            ask.isTyping = true
            ask.panelHidden()
            ask.panelClosed()
            #expect(released > 0 && !ask.isTyping && !ask.wantsKeyboard && !ask.holdsPanel)
            ask.panelOpened()
            ask.open()
            await ask.draftCheck?.value
            #expect(ask.draft == "Which page?" && !ask.isCheckingDraft && ask.wantsKeyboard)
        }
        ask.submit()
        #expect(ask.draft.isEmpty && ask.question == "Which page?")
        await ask.job?.value
        reopen(ask)
        #expect(ask.draft.isEmpty)
    }

    @Test func givingUpOnAQuestionForgetsIt() {
        for end in [{ $0.escape() }, { $0.close() }, { $0.fileReplaced() },
                    { $0.filesChanged([]) }, { [pdf] in $0.filesChanged([pdf, pdf.appendingPathExtension("txt")]) },
                    { [pdf] in $0.filesChanged([pdf.deletingLastPathComponent().appendingPathComponent("other.pdf")]) }] as [@MainActor (AskService) -> Void] {
            let ask = service(FakeModel { _, _ in "" })
            typing(ask)
            end(ask)
            #expect(ask.draft.isEmpty)
            ask.filesChanged([])
            ask.filesChanged([pdf])
            reopen(ask)
            #expect(ask.draft.isEmpty)
        }
    }

    /// Out of sight and not sent until it's known to be about the same file.
    @Test func aQuestionNeverMeetsAnotherFile() async throws {
        let looks = Noted<URL>()
        let ask = service(FakeModel { _, _ in "£9,999" }, identify: { file in
            defer { looks.add(file) }
            if case .found(let identity) = FileIdentity.lookup(file) { return identity }
            return nil
        })
        typing(ask)
        ask.panelClosed()
        // It has to be known which file it was, which on a busy Mac can take a while.
        #expect(try await eventually { !looks.all.isEmpty })
        try FileManager.default.removeItem(at: pdf)
        try await Task.sleep(for: .milliseconds(20))
        try "£9,999".write(to: pdf, atomically: false, encoding: .utf8)
        ask.panelOpened()
        ask.open()
        #expect(ask.isCheckingDraft)
        ask.submit()
        #expect(!ask.isWorking)
        await ask.draftCheck?.value
        #expect(ask.draft.isEmpty && !ask.isCheckingDraft && ask.phase == .asking)
        #expect(ask.draftNote == AskService.draftWentNote)
        // The next one is about the file that's there now.
        ask.draft = "And this one?"
        reopen(ask)
        await ask.draftCheck?.value
        #expect(ask.draft == "And this one?")
        // Gone: nothing says it's the same.
        ask.panelClosed()
        try FileManager.default.removeItem(at: pdf)
        reopen(ask)
        await ask.draftCheck?.value
        #expect(ask.draft.isEmpty)
    }

    /// Every look at the file was fine, and then it was replaced.
    @Test func replacedAfterTheLastLookIsNeverAskedAbout() async throws {
        let model = FakeModel { _, _ in "£9,999" }
        let ask = service(model)
        typing(ask)
        reopen(ask)
        await ask.draftCheck?.value
        #expect(ask.typed == "Which page?")
        try await replace()
        ask.submit()
        await ask.job?.value
        #expect(model.prompts.isEmpty && ask.question == nil && ask.draft.isEmpty)
        #expect(ask.phase == .failed(AskService.message(for: AskError.replaced)))
        // Asked again, it's about the one that's there.
        ask.draft = "Which page?"
        ask.submit()
        await ask.job?.value
        #expect(!model.prompts.isEmpty && model.prompts.allSatisfy { $0.contains("£9,999") })
    }

    /// Also a summary, and also while it's being read.
    @Test(arguments: [false, true]) func replacedAsItsReadIsNeverAskedAbout(isQuestion: Bool) async throws {
        let model = FakeModel { _, _ in "- £9,999" }
        let reading = Gate()
        let ask = service(model, during: reading)
        ask.filesChanged([pdf])
        ask.panelOpened()
        if isQuestion {
            ask.open()
            ask.draft = "How much?"
            ask.submit()
        } else {
            ask.summarise()
        }
        await reading.reached()
        try await replace()
        reading.open()
        await ask.job?.value
        #expect(model.prompts.isEmpty)
    }

    @Test func aSummaryIsOnlyOfTheFileThatWasThere() async throws {
        let model = FakeModel { _, _ in "- £9,999" }
        let ask = service(model)
        ask.filesChanged([pdf])
        ask.panelOpened()
        // Which file that is, is known by the time anyone clicks.
        try await Task.sleep(for: .milliseconds(100))
        try await replace()
        ask.summarise()
        await ask.job?.value
        #expect(model.prompts.isEmpty)
        ask.summarise()
        await ask.job?.value
        #expect(!model.prompts.isEmpty)
    }

    /// Editing isn't replacing: the question is still about it.
    @Test func anEditedFileIsStillTheOne() async throws {
        let model = FakeModel { _, _ in "£9,999" }
        let ask = service(model)
        typing(ask)
        reopen(ask)
        await ask.draftCheck?.value
        try swap("£9,999")
        ask.submit()
        await ask.job?.value
        #expect(!model.prompts.isEmpty && model.prompts.allSatisfy { $0.contains("Which page?") && $0.contains("£9,999") })
        guard case .answer = ask.phase else { Issue.record("\(ask.phase)"); return }
    }

    /// Which file it is can't be told: nothing is asked.
    @Test func aFileThatCantBeToldIsNotAskedAbout() async {
        let model = FakeModel { _, _ in "£1,450" }
        let ask = service(model, identify: { _ in nil })
        typing(ask)
        ask.submit()
        await ask.job?.value
        #expect(model.prompts.isEmpty && ask.phase == .failed(AskService.message(for: AskError.replaced)))
    }

    /// A look that takes long can't take away what was typed after it began, nor bring back
    /// what it was about.
    @Test func aLateLookLeavesANewerQuestionAlone() async throws {
        final class Looks: @unchecked Sendable {
            private let lock = NSLock()
            private var gate: Gate?
            func hold(_ gate: Gate?) { lock.withLock { self.gate = gate } }
            func pass() async { await lock.withLock { gate }?.pass() }
        }
        let looks = Looks(), gate = Gate()
        let model = FakeModel { _, _ in "£9,999" }
        let ask = service(model, identify: { file in
            await looks.pass()
            if case .found(let identity) = FileIdentity.lookup(file) { return identity }
            return nil
        })
        typing(ask)
        // The first look, as it was dropped, is done.
        reopen(ask)
        await ask.draftCheck?.value
        try await replace()
        looks.hold(gate)
        reopen(ask)
        await gate.reached()
        #expect(ask.isCheckingDraft && ask.typed.isEmpty)
        // The box says it's empty as it's drawn, which isn't typing.
        ask.typed = ""
        #expect(ask.isCheckingDraft && ask.draft == "Which page?")
        ask.typed = "And this one?"
        #expect(!ask.isCheckingDraft && ask.typed == "And this one?")
        looks.hold(nil)
        gate.open()
        await ask.draftCheck?.value
        #expect(ask.draft == "And this one?" && ask.draftNote == nil)
        ask.submit()
        await ask.job?.value
        #expect(!model.prompts.isEmpty && !model.prompts.contains { $0.contains("Which page?") })
    }

    @Test func asksAndKeepsThePanelUntilSeen() async {
        let ask = service(FakeModel { _, _ in "£1,450 a month." })
        ask.filesChanged([pdf])
        ask.open()
        #expect(ask.phase == .asking && ask.wantsKeyboard)
        ask.draft = "  "
        ask.submit()
        #expect(ask.phase == .asking)
        ask.draft = "How much is the rent?"
        ask.submit()
        #expect(ask.isWorking && ask.holdsPanel && ask.draft.isEmpty && ask.question == "How much is the rent?")
        await ask.job?.value
        guard case .answer(let answer) = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(answer.text == "£1,450 a month." && ask.copyable == "£1,450 a month.")
        #expect(ask.holdsPanel)
        ask.seen()
        #expect(!ask.holdsPanel)
        // Still there the next time the panel opens.
        ask.panelClosed()
        #expect(ask.phase == .answer(answer))
    }

    @Test func stopAndOtherFilesEndIt() async {
        let ask = service(FakeModel { _, _ in nil })
        ask.filesChanged([pdf])
        ask.summarise()
        let stopped = ask.job
        ask.stop()
        await stopped?.value
        #expect(ask.phase == .closed && !ask.holdsPanel)

        ask.summarise()
        let dropped = ask.job
        ask.filesChanged([])
        await dropped?.value
        #expect(ask.phase == .closed && !ask.isOffered)
    }

    @Test func givesTheKeyboardBack() {
        let ask = service(FakeModel { _, _ in "" })
        var released = 0
        ask.releaseKeyboard = { released += 1 }
        ask.filesChanged([pdf])
        released = 0
        ask.open()
        ask.escape()
        #expect(released == 1 && ask.phase == .closed && !ask.wantsKeyboard)
        ask.open()
        ask.panelClosed()
        #expect(released == 2 && ask.phase == .closed)
    }

    @Test func saysWhenTheWordsCameFromAScan() async {
        for scan in [true, false] {
            let ask = AskService(findModel: { FakeModel { _, _ in "£1,450" } },
                                 read: { _, _ in FileText(pages: ["The rent is £1,450."], isFromScan: scan) })
            ask.filesChanged([pdf])
            #expect(!ask.isFromScan)
            ask.summarise()
            await ask.job?.value
            #expect(ask.isFromScan == scan)
            ask.fileReplaced()
            #expect(!ask.isFromScan)
        }
    }

    @Test func saysWhatWentWrong() async {
        let ask = service(FakeModel { _, _ in throw AskError.declined })
        ask.filesChanged([pdf])
        ask.summarise()
        await ask.job?.value
        #expect(ask.phase == .failed("Apple's AI won't answer this one."))
        #expect(ask.copyable == nil)
    }
}

@Suite(.serialized)
struct AskReadingTests {
    @Test func readsAPDFByPageAndLeavesNothingBehind() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let pdf = folder.appendingPathComponent("a.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &box, nil))
        for line in ["The rent is due monthly.", "Bicycles go in the shed."] {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 18)])
            context.textPosition = CGPoint(x: 30, y: 150)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
        let text = try await AskReading.text(of: pdf) { _ in }
        #expect(text.closest(to: "Where are bicycles kept?") == .init(text: "Bicycles go in the shed.", page: 2))

        let markdown = folder.appendingPathComponent("b.md")
        try "# Rules\n\nNo **smoking** indoors.".write(to: markdown, atomically: true, encoding: .utf8)
        #expect(try await AskReading.text(of: markdown) { _ in }.passages.map(\.text).contains("No smoking indoors."))

        let empty = folder.appendingPathComponent("c.txt")
        try " \n".write(to: empty, atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) { try await AskReading.text(of: empty) { _ in } }

        // Not even when it's stopped.
        let stopped = Task { try await AskReading.text(of: markdown) { _ in } }
        stopped.cancel()
        _ = await stopped.result
        // Other tests at the same time have folders like these for a moment.
        var left = try Set(Self.leftovers())
        for _ in 0..<500 where !left.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            left.formIntersection(try Self.leftovers())
        }
        #expect(left.isEmpty)
    }

    private static func leftovers(in folder: URL = FileManager.default.temporaryDirectory) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("YihaosNotch-ask-\(getpid())") }
    }

    /// From its size alone: this one can't be read, and trying to would give another error.
    @Test @MainActor func anOversizedFileIsRefusedBeforeAnythingReadsIt() async throws {
        for kind in ["md", "txt"] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("huge-\(UUID().uuidString).\(kind)")
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o200]))
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(TextSystem.sizeLimit) + 1)
            try handle.close()
            #expect((try? Data(contentsOf: file)) == nil)

            let model = FakeModel { _, _ in "An answer" }
            let ask = AskService(findModel: { model })
            ask.filesChanged([file])
            ask.draft = "What does it say?"
            ask.submit()
            await ask.job?.value
            #expect(ask.phase == .failed(AskService.message(for: ConvertError.tooLarge(file.lastPathComponent))))
            #expect(model.prompts.isEmpty)
        }
        #expect(await FileRevision.of(URL(fileURLWithPath: "/dev/zero")) == nil)
    }

    @Test func aScannedAmountStaysWithItsLine() {
        let receipt = """
            Receipt 2041
            Front light
            £24.00
            Full service
            £151.00
            Total
            £186.50
            Paid by card.
            £3.00
            7
            """
        let scan = FileText(pages: [receipt], isFromScan: true)
        let read = Array(scan.passages.indices)
        #expect(scan.closest(to: "How much was the full service?", answer: "£151.00", among: read)?.text == "Full service\n£151.00")
        #expect(scan.closest(to: "How much was the full service?", answer: nil, among: read)?.text == "Full service\n£151.00")
        // The model is given just what it was.
        #expect(scan.whole == FileText(pages: [receipt]).whole)
        #expect(scan.passages.suffix(3).map(\.text) == ["Paid by card.", "£3.00", "7"])
        // Read a column at a time, there's no telling which amount is whose.
        let columns = ["Front light", "Full service", "£24.00", "£151.00"]
        #expect(FileText.split(columns.joined(separator: "\n"), isFromScan: true) == columns)
    }

    // MARK: Marks on a line of their own

    private static func scan(_ page: String) -> [String] { FileText(pages: [page], isFromScan: true).passages.map(\.text) }

    /// What a page says, and the passages a scan of it is in.
    private static let marked: [(page: String, passages: [String])] = [
        ("Balance\n£750", ["Balance\n£750"]),
        ("Balance\n-\n£750", ["Balance\n-\n£750"]),
        ("Balance\n−\n£750", ["Balance\n−\n£750"]),
        ("Balance\n£750\n-", ["Balance\n£750\n-"]),
        ("Balance\n-£750", ["Balance\n-£750"]),
        // The currency, brackets, or both, on their own.
        ("Balance\n£\n750", ["Balance\n£\n750"]),
        ("Balance\n-\n£\n750", ["Balance\n-\n£\n750"]),
        ("Balance\n750\n€", ["Balance\n750\n€"]),
        ("Balance\n(\n£750\n)", ["Balance\n(\n£750\n)"]),
        ("Balance\n(£750)", ["Balance\n(£750)"]),
        ("Balance\n£750\nCR", ["Balance\n£750\nCR"]),
        ("Balance\nUSD\n750", ["Balance\nUSD\n750"]),
        ("Balance\n(\n750\n)\nCR", ["Balance\n(\n750\n)\nCR"]),
        ("Growth\n-\n4\n%", ["Growth\n-\n4\n%"]),
        ("Balance\n-\n750", ["Balance\n-\n750"]),
        // Each amount with its own, where that's clear.
        ("Balance\n£750\n-\nRent\n£500", ["Balance\n£750\n-", "Rent\n£500"]),
        ("Balance\n-\n£750\nRent\n-\n£500", ["Balance\n-\n£750", "Rent\n-\n£500"]),
        // It could be either's, or a range: all of it, and no label for one of the two.
        ("Balance\n£750\n-\n£500", ["Balance", "£750\n-\n£500"]),
        // Nothing to pay, not no word about it.
        ("Deposit\n-\nRent\n£500", ["Deposit\n-", "Rent\n£500"]),
        // A form.
        ("Pets allowed\n✗", ["Pets allowed\n✗"]),
        ("Pets\n☒\nSmoking\n☐", ["Pets\n☒\nSmoking\n☐"]),
        ("☒\nPets\n☐\nSmoking", ["☒\nPets\n☐\nSmoking"]),
        ("● Yes\n○ No", ["● Yes", "○ No"]),
        ("Pets? ✗", ["Pets? ✗"]),
        // Letters that are part of the figure.
        ("Balance\n-\nUSD 750", ["Balance\n-\nUSD 750"]),
        ("Balance\n-\nUS$750", ["Balance\n-\nUS$750"]),
        ("Balance\n-\nUS$\n750", ["Balance\n-\nUS$\n750"]),
        ("Balance\n- USD\n750", ["Balance\n- USD\n750"]),
        ("Balance\n-\n750 GBP", ["Balance\n-\n750 GBP"]),
        ("Balance\n-\n£750 CR", ["Balance\n-\n£750 CR"]),
        ("Balance\n750 GBP\n-", ["Balance\n750 GBP\n-"]),
        ("Balance\n(\nUSD 750\n)", ["Balance\n(\nUSD 750\n)"]),
        ("Balance\n£750\n-\nCR", ["Balance\n£750\n-\nCR"]),
        ("Balance\nMINUS\n£750", ["Balance\nMINUS\n£750"]),
        ("余额\n-\n人民币750元", ["余额\n-\n人民币750元"]),
        ("Low\n-\n5 °C", ["Low\n-\n5 °C"]),
        // A longer word: the label is needed to judge.
        ("Balance\n-\nabout £750", ["Balance\n-\nabout £750"]),
        ("Balance\n-\n750 pounds", ["Balance\n-\n750 pounds"]),
        ("Deposit\n-\n3 months", ["Deposit\n-\n3 months"]),
        ("Balance £750\n-\nRent", ["Balance £750\n-", "Rent"]),
        // The sign ends the line before.
        ("Balance -\n£750", ["Balance -\n£750"]),
        ("Balance -\nUSD 750 now", ["Balance -\nUSD 750 now"]),
        ("Balance (\n£750)", ["Balance (\n£750)"]),
        ("Balance -\n£\n750", ["Balance -\n£\n750"]),
        ("Balance in USD\n750", ["Balance in USD\n750"]),
        ("Light\nService\nUSD 24\nUSD 151", ["Light", "Service", "USD 24", "USD 151"]),
        ("2024 was dry\n-\nRent", ["2024 was dry\n-", "Rent"]),
        // Rules, bars and bullets say nothing, and a column stays one.
        ("Subtotal\n£750\n---\nTotal\n£800", ["Subtotal\n£750", "Total\n£800"]),
        ("Rent\n──────\n|\n•\nDeposit\n_____\n. . . .", ["Rent", "Deposit"]),
        ("Light\nService\n£24.00\n£151.00", ["Light", "Service", "£24.00", "£151.00"]),
        ("Light\nService\n-\n£24.00\n£151.00", ["Light", "Service", "-\n£24.00", "£151.00"]),
    ]

    @Test(arguments: marked.indices) func aMarkStaysWithWhatItIsAbout(at index: Int) {
        let (page, passages) = Self.marked[index]
        #expect(Self.scan(page) == passages)
        // Not only in a scan, where the label isn't put with the amount.
        let typed = FileText(pages: [page])
        #expect(typed.whole == passages.joined(separator: "\n"))
        // No passage has a figure without the marks beside it.
        let lines = page.components(separatedBy: "\n")
        for (line, next) in zip(lines, lines.dropFirst()) where ["-", "−", "£", "€", "(", ")", "%", "- USD", "US$"].contains(line) != ["-", "−", "£", "€", "(", ")", "%", "- USD", "US$"].contains(next) {
            guard [line, next].contains(where: { Figure.isAll(of: $0) }) else { continue }
            #expect(typed.passages.contains { $0.text.contains(line + "\n" + next) })
        }
    }

    /// As it's quoted, and as the model is given it.
    @Test(arguments: [("Balance\n£750", "Balance\n£750"), ("Balance\n-\n£750", "Balance\n-£750"), ("Balance\n−\n£750", "Balance\n-£750"),
                      ("Balance\n£750\n-", "Balance\n£750\n-"), ("Balance\n-£750", "Balance\n-£750"), ("Balance\n£\n750", "Balance\n£750"),
                      ("Balance\n(\n£750\n)", "Balance\n(£750)"), ("Balance\n£750\nCR", "Balance\n£750 CR"), ("Balance\n-\nUSD 750", "Balance\n-USD 750"),
                      ("Balance\n-\n750 GBP", "Balance\n-750 GBP"), ("Balance\n-\n£750 CR", "Balance\n-£750 CR"), ("Balance\n- USD\n750", "Balance\n-USD 750"),
                      ("Balance -\n£750", "Balance -\n£750")])
    func theModelAndTheUserSeeTheSign(line: String, given: String) async throws {
        let short = FileText(pages: ["Statement for October\n\(line)\nThank you for your payment."], isFromScan: true)
        let model = FakeModel { _, _ in "£750" }
        let answer = try await Asker(model: model).answer("What is the balance?", from: short)
        #expect(answer.line?.text == line)
        _ = try await Asker(model: model).summary(of: short) { _ in }
        #expect(model.prompts.count == 2)
        #expect(model.prompts.allSatisfy { $0.contains("\n\(given)\nThank you") })

        // Out of a long file, both what's read first and the second look at a few lines.
        let half = everyCase ? 200 : 60
        let filler = (1...2 * half).map { "Paragraph \($0) is about the garden." }
        let page = (filler.prefix(half) + [line] + filler.suffix(half)).joined(separator: "\n")
        let long = FileText(pages: [page], isFromScan: true)
        let picky = FakeModel(limit: 1500) { _, _ in "NOT FOUND" }
        let none = try await Asker(model: picky).answer("What is the balance?", from: long)
        #expect(none.line?.text == line)
        #expect(picky.prompts.count == 2)
        #expect(picky.prompts.allSatisfy { $0.contains("\n\(given)\n") })
        // However little there's room for, it's the whole of it or none.
        for budget in 1...60 {
            let read = long.text(of: long.excerpt(for: "What is the balance?", budget: budget))
            #expect(!read.contains("750") || read.contains(given))
        }
        let parts = FakeModel(limit: 1500) { _, rules in rules.hasPrefix("This is one part") ? "- -£750 balance" : "- Done" }
        _ = try await Asker(model: parts).summary(of: long) { _ in }
        #expect(parts.prompts.count { $0.contains(given) } == 1)
        #expect(parts.prompts.last?.contains("\n-£750 balance") == true)
    }

    /// Made-up pages: nothing on them goes missing or changes places but bullets and rules,
    /// and no number is parted from a mark beside it.
    @Test func nothingOnAPageGoesMissing() {
        let words = ["Balance", "Full service", "Rent. Paid?", "定金", "Yes", "CR", "USD", "Notes: all of it (see 4)."]
        let numbers = ["£750", "750", "-£20.50", "(1,450.00)", "7", "4%", "2026", "USD 750", "750 GBP", "£750 CR", "-US$5", "5 °C", "750元"]
        let marks = ["-", "−", "£", "(", ")", "%", "+", "✓", "☐", "●", "*", "?", "--", "-\n£"]
        let looks = ["---", "|", "•", "──", "_______", ""]
        var random = Seeded(state: 7)
        for _ in 0..<1000 {
            let lines = (0..<Int.random(in: 1...12, using: &random)).flatMap { _ in
                [words, numbers, marks, marks, looks].randomElement(using: &random)!.randomElement(using: &random)!
                    .components(separatedBy: "\n")
            }
            let said = lines.filter { !looks.contains($0) }
            guard said.contains(where: { $0.contains { $0.isLetter || $0.isNumber } }) else { continue }
            for isFromScan in [false, true] {
                let passages = FileText.split(lines.joined(separator: "\n"), isFromScan: isFromScan)
                let read = passages.flatMap { $0.components(separatedBy: "\n") }
                // Without the spaces: Chinese that goes on in the next line has none.
                #expect(read.joined().filter { $0 != " " } == said.joined().filter { $0 != " " }, "\(lines)")
                var place = 0
                let ends = Set(passages.map { place += $0.components(separatedBy: "\n").count; return place })
                for index in read.indices.dropLast() where ends.contains(index + 1) {
                    let pair = [read[index], read[index + 1]]
                    #expect(!(pair.contains(where: marks.contains) && pair.contains(where: numbers.contains)), "\(lines)")
                }
            }
        }
    }

    @Test func aColumnOfMarksHasAnEnd() {
        let column = Array(repeating: ["£750", "-"], count: 2000).flatMap { $0 }
        let ticks = Array(repeating: "☐", count: 2000)
        for lines in [column, ticks, ["Pets"] + ticks + ["£5"]] {
            let passages = FileText.split(lines.joined(separator: "\n"), isFromScan: true)
            #expect(passages.allSatisfy { $0.count <= FileText.longest })
            #expect(passages.joined(separator: "\n") == lines.joined(separator: "\n"))
        }
    }

    @Test func aCutLeavesNumbersWhole() {
        let words = String(repeating: "word ", count: 76)
        for amount in ["- £750 more", "£ 1,450 more", "( 750 ) more", "750 CR"] {
            for shift in 0..<30 {
                let text = String(words.dropFirst(shift)) + amount + String(repeating: " and", count: 30)
                #expect(FileText.split(text).contains { $0.contains(amount.replacing(" more", with: "")) })
            }
        }
        for shift in 0..<20 {
            let text = String(repeating: "租", count: 385 + shift) + "金1,450英镑" + String(repeating: "整", count: 50)
            #expect(FileText.split(text).contains { $0.contains("1,450") })
        }
    }

    /// Rows with nowhere good to cut them: wherever that is, each figure keeps its sign.
    @Test func aCutLeavesTheSign() {
        let row = String(repeating: "1234 ", count: 79) + "- £750 Total"
        #expect(FileText.split(row).contains { $0.contains("- £750") })
        let text = FileText(pages: [row])
        for budget in 1...300 {
            let read = text.text(of: text.excerpt(for: "What is the total?", budget: budget))
            #expect(!read.contains("750") || read.contains("- £750"))
        }
        for signed in ["- £750", "-£750", "- USD 750", "£ 750", "( £750 )", "750 GBP", "£750 CR", "Rs. 750", "minus £750", "US $750", "£750 -"] {
            for filler in ["1234 ", "£5.20 ", "12 Nov ", "£5 | "] {
                for shift in 0..<filler.count + 8 {
                    let row = String(repeating: "9", count: shift) + " " + String(repeating: filler, count: 380 / filler.count) + signed + " "
                        + String(repeating: filler, count: 30)
                    let passages = FileText.split(row)
                    #expect(passages.count > 1 && passages.contains { $0.contains(signed) }, "\(signed) after \(filler)\(shift)")
                    #expect(passages.joined().filter { $0 != " " } == row.filter { $0 != " " })
                }
            }
        }
        // Only signs and figures: a sign stays with the next figure.
        let signs = FileText.split((1...300).map { "- £\($0)" }.joined(separator: " "))
        #expect(signs.count > 3 && signs.allSatisfy { $0.hasPrefix("- £") && $0.count <= FileText.longest })
        let codes = FileText.split((1...300).map { "USD \($0)" }.joined(separator: " "))
        #expect(codes.count > 3 && codes.allSatisfy { $0.hasPrefix("USD") })
    }

    /// macOS may take "Rs." or "approx." for the end of a sentence.
    @Test(arguments: ["The balance is - Rs. 750 today.", "The balance is minus £750 today.", "Balance: - USD 750. Paid.",
                      "Is it due? - £750 is.", "It is £750 CR. Rent is due.", "The low was - 5 °C. The high was 7 °C."])
    func aSentenceKeepsTheSign(text: String) throws {
        let figure = try #require(text.firstMatch(of: /- Rs\. 750|minus £750|- USD 750|- £750|£750 CR|- 5 °C/)?.output)
        #expect(FileText.split(text).contains { $0.contains(figure) })
    }

    @Test func sentencesStillPart() {
        #expect(FileText.split("The rent is £750. No pets are allowed. It rose by 4%. He pays in May 2024. We don't.")
            == ["The rent is £750.", "No pets are allowed.", "It rose by 4%.", "He pays in May 2024.", "We don't."])
        #expect(FileText.split("年假满五年享有17天。未使用的最多可结转5天。2026年起办公至18:30。每周三可远程办公。").count == 4)
    }

    /// From what the model says to what's shown and what's copied.
    @MainActor @Test func aSummaryKeepsTheSign() async throws {
        let points = ["-£750 balance", "-USD 750 balance", "-GBP 750 balance", "-US$750 balance"]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("signs-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try "Balance".write(to: file, atomically: true, encoding: .utf8)
        let filler = (1...400).map { "Paragraph \($0) is about the garden." }.joined(separator: "\n")
        let model = FakeModel(limit: 1500) { _, _ in points.map { "- " + $0 }.joined(separator: "\n") }
        let ask = AskService(findModel: { model }, read: { _, _ in FileText(pages: [filler]) })
        ask.filesChanged([file])
        ask.summarise()
        await ask.job?.value
        #expect(ask.phase == .summary(points))
        #expect(ask.copyable == points.map { "• " + $0 }.joined(separator: "\n"))
        #expect(model.prompts.last?.contains(points.joined(separator: "\n")) == true)
    }

    @Test func aGapIsShown() {
        let text = FileText(pages: ["Rent\nDeposit\n£500\nWater\n£20"])
        #expect(text.text(of: [0, 2, 3]) == "Rent\n…\n£500\nWater")
        #expect(text.text(of: Array(text.passages.indices)) == text.whole)
    }

    /// Not after reading it all: a huge one would fill the memory first.
    @Test func readsNoFurtherThanTheLimit() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("limit-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: file) }
        let whole = Data((0..<3_000_000).map { UInt8($0 % 251) })
        try whole.write(to: file)
        #expect(try AskReading.contents(of: file, limit: whole.count) == whole)
        #expect(throws: ConvertError.self) { try AskReading.contents(of: file, limit: whole.count - 1) }
        // It says it's empty and never ends.
        #expect(throws: ConvertError.self) { try AskReading.contents(of: URL(fileURLWithPath: "/dev/zero"), limit: 2_000_000) }
        #expect(throws: ConvertError.self) { try AskReading.contents(of: file.appendingPathExtension("gone")) }
    }

    @Test func markdownGivesItsWordsALineEach() {
        let words = MarkdownHTML.words("""
            # Rules
            <p align="center">
              <img src="a.png" width="7"
                   alt="A picture">
              In HTML
            </p>

            No **smoking** <b>indoors</b>, see
            [the notice](https://example.com).

            - Dogs *need* consent
            - One cat is fine

            | Bill | Who |
            |---|---|
            | Gas | Tenant |
            | Water | Landlord |

            ---
            ```
            let a = 1
            ```
            """)
        #expect(words.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } == [
            "Rules", "In HTML", "No smoking indoors, see the notice.", "Dogs need consent", "One cat is fine",
            "Bill | Who", "Gas | Tenant", "Water | Landlord", "let a = 1",
        ])
        #expect(MarkdownHTML.words("").isEmpty)
        // A price that's crossed out isn't the price, nor a box without a tick a yes.
        #expect(MarkdownHTML.words("~~£900~~ £750, <del>not **now**</del>\n\n- [x] Paid\n- [ ] ~~Sent **on** time~~\n- -£5\n\n~~Gone~~")
            == "~~£900~~ £750, ~~not now~~\n[x] Paid\n[ ] ~~Sent on time~~\n-£5\n~~Gone~~")
    }

    /// A file that's one long line, cut without losing any of it, and exactly as long as fits.
    @Test func aLineWithoutAnEndIsCut() {
        let line = String(repeating: "a", count: 2 * FileText.longest + 1), text = FileText.split(line)
        #expect(text.joined() == line && text.count == 3)
        #expect(text.allSatisfy { $0.count <= FileText.longest })
        #expect(FileText.split(String(repeating: "a", count: FileText.longest)).count == 1)
    }

    /// A long file takes many seconds, which nobody waits for once it's stopped.
    @Test func splittingALongFileCanBeStopped() async {
        let line = "The keys are kept at the desk by the north door. "
        let made = Task {
            while !Task.isCancelled { await Task.yield() }
            return FileText(pages: [String(repeating: line, count: 200)])
        }
        made.cancel()
        #expect(await made.value.passages.isEmpty)
    }

    /// What it says has to do with reading, and nothing was going to be made.
    @MainActor @Test func saysWhyAFileCannotBeRead() {
        #expect(AskService.message(for: ConvertError.missingPage("a.pdf")) == "A page of a.pdf is missing or damaged.")
        #expect(AskService.message(for: ConvertError.badPage("a.pdf", number: 3)) == "Page 3 of a.pdf can't be read.")
        #expect(AskService.message(for: ConvertError.failed("a.pdf")) == "Couldn't read a.pdf.")
        #expect(AskService.message(for: AskError.tooLong) == "That's too long for Apple's AI. Try a shorter question.")
    }

    @Test func whichFiles() {
        func can(_ names: String...) -> Bool { AskReading.canRead(names.map { URL(fileURLWithPath: "/nowhere/\($0)") }) }
        #expect(can("a.pdf") && can("a.docx") && can("a.md") && can("a.txt"))
        #expect(!can("a.jpg") && !can("a.xlsx") && !can("a.mov") && !can() && !can("a.pdf", "b.pdf"))
    }
}
