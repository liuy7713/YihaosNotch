import Foundation
import Testing
@testable import YihaosNotch

struct SignCheckTests {
    private static func check(_ reply: String..., page: String, isFromScan: Bool = false) -> [String] {
        SignCheck.amounts(in: reply, against: FileText(pages: [page], isFromScan: isFromScan))
    }

    @Test func aMinusThatWasLeftOutIsFound() {
        // As Apple's model wrote them on a MacBook Pro.
        #expect(Self.check("二月利润为¥1,860。", page: "一月利润\n¥5,200\n二月利润\n-\n¥1,860", isFromScan: true) == ["¥1,860"])
        #expect(Self.check("Current: £1,240.00 as of 31 March 2026.", "Savings: £385.00 as of 31 March 2026.",
                           page: "Current account £1,240.00\nSavings account - £385.00\nBoth are as of 31 March 2026.") == ["£385.00"])
        for page in ["Savings: -£385", "Savings −£385.00", "Savings\n- £385", "Savings\n-\n£\n385", "Savings -\n£385", "Savings\n- USD\n385", "Savings - 385.00",
                     "Savings: -USD 385", "Savings\n-385", "Savings: minus £385", "利润-¥385", "Savings\n**-£385**", "Rent\n-\n£500\nSavings\n-\n£385"] {
            for scan in [false, true] {
                #expect(Self.check("Savings are £385.", page: page, isFromScan: scan) == ["£385"], "\(page.debugDescription)")
                #expect(Self.check("Savings are USD 385.00", page: page, isFromScan: scan) == ["385.00"], "\(page.debugDescription)")
                for signed in ["-£385", "- £385", "−£385", "Savings: -USD 385", "It's minus £385.", "Savings - £385", "利润为负¥385"] {
                    #expect(Self.check(signed, page: page, isFromScan: scan) == [], "\(signed) for \(page.debugDescription)")
                }
            }
        }
        #expect(Self.check("It was 5% lower.", page: "Growth: -5%") == ["5"])
        // Only the one without it, each once.
        #expect(Self.check("£20 and £385", "£385 again, -£12", page: "A: £20\nB: -£385\nC: -£12") == ["£385"])
    }

    /// A note that comes up for every dash is soon not read.
    @Test func otherDashesDontGetANote() {
        for page in [
            "Savings: £385", "Between £300-£385", "Between £300 - £385", "Between 300–385 people", "Room A-385", "On 2026-12-385", "Call 020-385",
            "Raised:\n- £1,240 from the fair\n- £385 from the raffle", "It costs less – £385 a month – than before.", "The price — £385 — is fixed.",
            "Lease\n———\n£385", "£385 - rent", "Seats 385 - all sold", "£385\n-\nThank you", "Section - 385",
        ] { #expect(Self.check("It's £385.", page: page) == [], "\(page.debugDescription)") }
        // Dates, times and other small numbers that happen to be there.
        #expect(Self.check("From 5 March at 9:30, page 12.", page: "Low: -5\nHigh: -12\nOpen - 9:30") == [])
        #expect(Self.check("Nothing to see.", page: "A: -£385") == [])
    }

    @Test func theNoteNamesTheAmounts() {
        #expect(SignCheck.note(for: []) == nil)
        #expect(SignCheck.note(for: ["£385"]) == "The file has a dash before £385. Check if it's a minus.")
        #expect(SignCheck.note(for: ["£385", "£12", "£9"]) == "The file has a dash before £385, £12 and £9. Check if they're minuses.")
        #expect(SignCheck.note(for: ["1", "2", "3", "4"]) == "The file has a dash before 4 of these amounts. Check if they're minuses.")
    }

    /// Through the notch: with the summary or answer it's about, and gone with it.
    @MainActor @Test func theNoteComesAndGoesWithTheReply() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try "Savings".write(to: file, atomically: true, encoding: .utf8)
        let ask = AskService(findModel: { FakeModel { prompt, rules in
            rules.contains("bullet") ? "• Savings are £385\n• Rent is £20" : prompt.contains("How much is the rent?") ? "£20" : "£385"
        } }, read: { _, _ in FileText(pages: ["Savings - £385\nThe rent is £20"]) })
        ask.filesChanged([file])
        #expect(ask.signNote == nil)
        ask.summarise()
        await ask.job?.value
        #expect(ask.signNote == "The file has a dash before £385. Check if it's a minus.")
        // The amount itself stays as it was written.
        #expect(ask.phase == .summary(["Savings are £385", "Rent is £20"]) && ask.copyable?.contains("dash") == false)
        ask.draft = "How much is the rent?"
        ask.submit()
        #expect(ask.signNote == nil)
        await ask.job?.value
        #expect(ask.signNote == nil)
        ask.draft = "How much are the savings?"
        ask.submit()
        await ask.job?.value
        #expect(ask.signNote != nil)
        ask.close()
        #expect(ask.signNote == nil)
    }
}
