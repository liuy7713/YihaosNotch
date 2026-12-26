import Foundation
import Synchronization
import Testing
@testable import YihaosNotch

private enum AppleAI {
    static let isAsked = ProcessInfo.processInfo.environment["APPLE_AI"] != nil

    /// Without `APPLE_AI`, the model isn't even looked for.
    static func isThere() async -> Bool { isAsked ? await AskService.appleModel() != nil : false }
}

/// Asks Apple's own on-device model about made-up documents, through the app's own reading
/// and asking. For after a change to what the model is given or told, on a Mac with Apple
/// Intelligence: `APPLE_AI=1 swift test --filter AppleAITests`. Skipped everywhere else.
///
/// The model gives the same answers each time, but a new macOS can bring another model.
@Suite(.serialized,
       .enabled(if: AppleAI.isAsked, "Only with APPLE_AI=1"),
       .enabled("Needs a Mac with Apple Intelligence turned on") { await AppleAI.isThere() })
struct AppleAITests {
    private func asker() async throws -> Asker { Asker(model: try #require(await AskService.appleModel())) }

    /// The words, as the app reads them from a file.
    private func read(_ words: String) async throws -> FileText {
        let file = FileManager.default.temporaryDirectory.appending(path: "Asked-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try words.write(to: file, atomically: true, encoding: .utf8)
        return try await AskReading.text(of: file) { _ in }
    }

    private static let lease = """
        Agreement for the flat at 12 Harbour Row

        The rent is £1,450 a month, due on the first day of each month.
        The deposit is £1,670. It is returned within 14 days of the end of the tenancy.
        The tenancy begins on 1 September and lasts twelve months.
        Either side may end it early by giving two months' notice in writing.
        One cat is allowed. Dogs are not allowed.
        The tenant pays for electricity and water. The landlord pays for the building's insurance.
        Repairs are reported to Maria Lindqvist at the Quayside office.
        """

    // MARK: Questions

    @Test(arguments: [("How much is the rent?", "1,450"), ("How much is the deposit?", "1,670"),
                      ("When does the tenancy begin?", "1 September"), ("Who do I report repairs to?", "Lindqvist"),
                      ("How much notice do I have to give?", "two months"), ("Who pays for the insurance?", "landlord")])
    func itFindsWhatTheFileSays(_ question: String, _ fact: String) async throws {
        let answer = try await asker().answer(question, from: try await read(Self.lease))
        #expect(answer.text?.localizedCaseInsensitiveContains(fact) == true, "\(answer.text ?? "nothing")")
        #expect(answer.line != nil)
    }

    @Test(arguments: ["What is the wifi password?", "Which bank is the rent paid to?"])
    func itSaysWhenTheFileDoesnt(_ question: String) async throws {
        let answer = try await asker().answer(question, from: try await read(Self.lease))
        #expect(answer.text == nil, "\(answer.text ?? "")")
    }

    @Test func itAnswersInTheLanguageOfTheQuestion() async throws {
        let notice = try await read("""
            关于停水的通知
            因管道维修，本楼将于三月十二日上午九点至下午四点停水，请各位住户提前储水。
            如有疑问，请致电物业办公室，电话 5550 1234。维修期间电梯照常运行。
            """)
        let english = try #require(try await asker().answer("On what date will the water be turned off?", from: notice).text)
        #expect(FileText.language(of: english) == .english, "\(english)")
        #expect(english.contains("12"), "\(english)")
        let chinese = try #require(try await asker().answer("押金是多少钱？请告诉我具体金额。", from: try await read(Self.lease)).text)
        #expect(chinese.contains("1,670") || chinese.contains("1670"), "\(chinese)")
        #expect(chinese.contains { FileText.isIdeograph($0) }, "\(chinese)")
    }

    // MARK: More than it can read at once

    /// Minutes of made-up meetings, each with a decision of its own, about twice what the
    /// model can read.
    private func minutes(limit: Int) async throws -> FileText {
        let places = ["library", "swimming pool", "bus station", "market hall", "theatre", "park", "museum", "harbour"]
        var meetings: [String] = [], weight = 0
        while weight < limit * 2 {
            let number = meetings.count + 1
            meetings.append("""
                Meeting \(number) of the town council was about the \(places[number % places.count]). The members heard a report \
                from the working group, asked about the costs and thanked the volunteers for their help.
                Decision \(number): the \(places[number % places.count]) gets \(number * 3 + 100) new chairs.
                """)
            weight += FileText.weight(of: meetings.last!)
        }
        meetings.insert("The lighthouse will be painted green by Oskar Brandt before the summer.", at: meetings.count * 2 / 3)
        return try await read(meetings.joined(separator: "\n\n"))
    }

    @Test func itFindsAFactInALongFile() async throws {
        let asker = try await asker()
        let text = try await minutes(limit: asker.model.limit)
        #expect(text.weight > asker.model.limit)
        let answer = try await asker.answer("Who will paint the lighthouse?", from: text)
        #expect(answer.text?.contains("Brandt") == true, "\(answer.text ?? "nothing")")
        #expect(answer.line?.text.contains("lighthouse") == true)
    }

    @Test func itSummarisesALongFileInParts() async throws {
        let asker = try await asker()
        let parts = Mutex(0)
        let summary = try await asker.summary(of: try await minutes(limit: asker.model.limit)) {
            if case .part(_, let count) = $0 { parts.withLock { $0 = max($0, count) } }
        }
        #expect(parts.withLock { $0 } > 1)
        #expect(!Asker.points(in: summary).isEmpty)
        #expect(summary.localizedCaseInsensitiveContains("council") || summary.localizedCaseInsensitiveContains("meeting"), "\(summary)")
    }

    // MARK: Amounts

    @Test func aSummaryIsAFewPoints() async throws {
        let summary = try await asker().summary(of: try await read(Self.lease)) { _ in }
        #expect((2...5).contains(Asker.points(in: summary).count), "\(summary)")
    }

    /// The model may leave a minus out. Then the note under its reply has to say so.
    @Test(arguments: ["Balance at the end of May: -£385.20", "Balance at the end of May:\n-\n£385.20", "Balance at the end of May: - £385.20"])
    func aLostMinusIsPointedOut(_ line: String) async throws {
        let text = try await read("""
            Statement for the rowing club
            Money received in May: £1,240.00
            Money spent in May: £1,625.20
            \(line)
            """)
        let asker = try await asker()
        let summary = Asker.points(in: try await asker.summary(of: text) { _ in })
        let answer = try await asker.answer("What was the balance at the end of May?", from: text).text
        #expect(answer?.contains("385.20") == true, "\(answer ?? "nothing")")
        for reply in [summary, answer.map { [$0] } ?? []] where reply.contains(where: { $0.contains("385.20") }) {
            let hasMinus = reply.contains { $0.contains(/([-−–]\s?£?|£-|minus £?)385\.20/) }
            #expect(hasMinus || !SignCheck.amounts(in: reply, against: text).isEmpty, "\(reply)")
        }
        // Nor is there one where the file has none.
        #expect(!summary.contains { $0.contains(/[-−–]£?1,(240|625)/) }, "\(summary)")
    }
}
