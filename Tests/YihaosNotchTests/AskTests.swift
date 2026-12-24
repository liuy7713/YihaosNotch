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
        #expect(text.closest(to: "What licence is it under?", answer: "MIT")?.text == "MIT.")
    }

    @Test func aWordInCommonIsNotEnoughForALine() {
        let text = FileText(pages: [lease])
        #expect(text.closest(to: "How many water sports clubs does the village council sponsor?", sharing: 1.0 / 3) == nil)
        #expect(text.closest(to: "Can I keep a goat or other animal?", sharing: 1.0 / 3)?.text.contains("animal") == true)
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
        let excerpt = text.excerpt(for: "bicycles in the shed", budget: 200)
        #expect(excerpt.contains("Filler number 150 ") && excerpt.contains("Filler number 152 "))
        let night = excerpt.range(of: "locked"), shed = excerpt.range(of: "Bicycles")
        #expect(night != nil && shed != nil && night!.lowerBound < shed!.lowerBound)
        // Nothing matches: the beginning.
        #expect(text.excerpt(for: "zebra", budget: 60).hasPrefix("Filler number 1 goes on."))
    }
}

/// Replies from a script, and what it was asked.
private final class FakeModel: AskModel, @unchecked Sendable {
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
                      "The document doesn’t mention parking.", "文档不说。", "文件中没有说明。"])
    func tellsWhenThereIsNoAnswer(reply: String) { #expect(Asker.found(in: reply) == nil) }

    @Test(arguments: ["No.", "No, pets are not allowed.", "£1,450", "The landlord pays, but not for gas.", "不可以。"])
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
        #expect(Asker.points(in: "- - Twice\n• - Mixed") == ["Twice", "Mixed"])
        #expect(Asker.points(in: "**Rent** is due\n-5 degrees") == ["Rent is due", "5 degrees"])
    }
}

@MainActor
struct AskServiceTests {
    private let pdf = URL(fileURLWithPath: "/nowhere/lease.pdf")

    private func service(_ model: (any AskModel)?) -> AskService {
        AskService(findModel: { model }, read: { _, progress in
            progress(0.5)
            return FileText(pages: [lease])
        })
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

    @Test func saysWhatWentWrong() async {
        let ask = service(FakeModel { _, _ in throw AskError.declined })
        ask.filesChanged([pdf])
        ask.summarise()
        await ask.job?.value
        #expect(ask.phase == .failed("Apple's AI won't answer this one."))
        #expect(ask.copyable == nil)
    }
}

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
    }

    @Test func whichFiles() {
        func can(_ names: String...) -> Bool { AskReading.canRead(names.map { URL(fileURLWithPath: "/nowhere/\($0)") }) }
        #expect(can("a.pdf") && can("a.docx") && can("a.md") && can("a.txt"))
        #expect(!can("a.jpg") && !can("a.xlsx") && !can("a.mov") && !can() && !can("a.pdf", "b.pdf"))
    }
}
