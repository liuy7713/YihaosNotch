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
        let clear = ["Savings: -£385", "Savings −£385.00", "Savings: -USD 385", "Savings\n-385", "Savings: minus £385", "利润-¥385", "Savings\n**-£385**",
                     "Savings -US$385", "Savings -HK$385", "Savings £-385", "Savings GBP-385", "24/12/2026 -£385", "Rent £500 -£385", "Rent,-£385", "| Savings |-£385|",
                     "Savings £385.00-", "Savings 385.00 GBP-\nRent £20"]
        let unclear = ["Savings\n- £385", "Savings\n-\n£\n385", "Savings -\n£385", "Savings\n- USD\n385", "Savings - 385.00", "Savings - US$385",
                       "Rent\n-\n£500\nSavings\n-\n£385", "24/12/2026 - £385.00", "24 December 2026 - £385.00",
                       "Savings (joint) - £385", "Flat 12 - £385", "Savings £385 VAT 20% - £385", "Savings-£385", "Savings - £385.00 31 Mar 2026", "Savings\n- £385\n- Call John"]
        for page in clear + unclear {
            for scan in [false, true] {
                #expect(Self.check("Savings are £385.", page: page, isFromScan: scan) == ["£385"], "\(page.debugDescription)")
                #expect(Self.check("Savings are USD 385.00", page: page, isFromScan: scan) == ["385.00"], "\(page.debugDescription)")
                // With a minus there's only something to check if the file's dash may not be one.
                for signed in ["-£385", "−£385", "It's minus £385.", "利润为负¥385"] {
                    #expect(Self.check(signed, page: page, isFromScan: scan) == (unclear.contains(page) ? [signed.contains("¥") ? "¥385" : "£385"] : []), "\(signed) for \(page.debugDescription)")
                }
                // Its own dash between a name and an amount says nothing about a minus.
                for same in ["- £385", "Savings - £385"] { #expect(Self.check(same, page: page, isFromScan: scan) == ["£385"]) }
            }
        }
        #expect(Self.check("It's US$385.", page: "Savings -US$385") == ["US$385"])
        #expect(Self.check("It was 5% lower.", page: "Growth: -5%") == ["5"])
        // Only the one without it, each once.
        #expect(Self.check("£20 and £385", "£385 again, -£12", page: "A: £20\nB: -£385\nC: -£12") == ["£385"])
    }

    /// A note that comes up for every dash is soon not read.
    @Test func otherDashesDontGetANote() {
        for page in [
            "Savings: £385", "Between £300-£385", "Between £300 - £385", "Between 300–385 people", "Room A-385", "On 2026-12-385", "Call 020-385",
            "Raised:\n- £1,240 from the fair\n- £385 from the raffle", "It costs less – £385 a month – than before.", "The price — £385 — is fixed.",
            "Lease\n———\n£385", "£385 - rent", "Seats 385 - all sold", "£385\n-\nThank you", "Section - 385", "Give or take +/-£385", "Up 5% - 385%", "USD 300 - USD 385", "£385- rent", "£385- £500",
        ] { #expect(Self.check("It's £385.", page: page) == [], "\(page.debugDescription)") }
        // Dates, times and other small numbers that happen to be there.
        #expect(Self.check("From 5 March at 9:30, page 12.", page: "Low: -5\nHigh: -12\nOpen - 9:30") == [])
        #expect(Self.check("Nothing to see.", page: "A: -£385") == [])
    }

    /// Whatever the app takes a dash for, a minus that may not be one is pointed out.
    @Test func aBulletTakenForAMinusGetsANote() {
        // On a scan a column of negative amounts looks the same.
        let column = "Amounts\n- £750\n- £385"
        #expect(FileText(pages: [column], isFromScan: true).forModel.last == "-£385")
        for reply in ["-£385", "£385"] { #expect(Self.check(reply, page: column, isFromScan: true) == ["£385"]) }
        // And when it's the model that did, from a list.
        for page in ["Bring\n- 2 pens\n- £385\n- 3 notebooks", "Raised:\n- £1,240 from the fair\n- £385 from the raffle"] {
            #expect(Self.check("It's -£385.", page: page) == ["£385"])
        }
    }

    /// Whatever else is in the file, it says nothing about this amount.
    @Test func nothingElseInTheFileTakesTheNoteAway() {
        let savings = "Savings\n- £385"
        for others in [[], ["- Call John"], ["- Call John\n- Buy milk"], ["Other: -£385"], ["Other: -US$385"], ["Other: £385"], ["- £385 from the raffle\n- £20 from the fair"]] {
            for scanned in [[], Set([1])] where others.count == 1 || scanned.isEmpty {
                for page in [savings, "Savings - £385", "Savings\n-\n£385"] {
                    for text in [FileText(pages: [page] + others, scanned: scanned), FileText(pages: others + [page]), FileText(pages: [([page] + others).joined(separator: "\n")])] {
                        for reply in ["£385", "-£385"] { #expect(SignCheck.amounts(in: [reply], against: text) == ["£385"], "\(reply) for \(text.passages)") }
                    }
                }
            }
        }
        // Each currency is named.
        #expect(Self.check("US$385 and £385, then £385.00", page: "Savings -£385\nOther -US$385") == ["US$385", "£385"])
    }

    @Test func theNoteNamesTheAmounts() {
        #expect(SignCheck.note(for: []) == nil)
        #expect(SignCheck.note(for: ["£385"]) == "The file has a dash next to £385. Check if it's a minus.")
        #expect(SignCheck.note(for: ["£385", "£12", "£9"]) == "The file has a dash next to £385, £12 and £9. Check if they're minuses.")
        #expect(SignCheck.note(for: ["1", "2", "3", "4"]) == "The file has a dash next to 4 of these amounts. Check if they're minuses.")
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
        #expect(ask.signNote == "The file has a dash next to £385. Check if it's a minus.")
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
