import AppKit
import PDFKit
import Testing
@testable import YihaosNotch

/// The line under an answer, looked up in the file.
struct ClosestLineTests {
    private func line(_ name: String, page: Int?, numbered: Bool = true, scan: Bool = false, sign: String? = nil) -> ClosestLine {
        ClosestLine(file: URL(fileURLWithPath: "/tmp/\(name)"), text: "Balance - £750", page: page, isNumbered: numbered,
                    isFromScan: scan, signNote: sign)
    }

    @Test func copiesTheLineWithItsPlaceAndWarnings() {
        #expect(line("Lease.pdf", page: 3).copyText == "The closest line in Lease.pdf, page 3:\n“Balance - £750”")
        #expect(line("One.pdf", page: 1, numbered: false).copyText == "The closest line in One.pdf:\n“Balance - £750”")
        #expect(line("Notes.md", page: nil, numbered: false).copyText == "The closest line in Notes.md:\n“Balance - £750”")
        let warned = line("Scan.pdf", page: 2, scan: true, sign: "The file has a dash before £750. Check if it's a minus.")
        #expect(warned.copyText == """
            The closest line in Scan.pdf, page 2:
            “Balance - £750”
            The file has a dash before £750. Check if it's a minus.
            Read from a scan, so check names and numbers.
            """)
        // Words can't prove where an answer came from.
        #expect(!warned.copyText.lowercased().contains("source"))
    }

    @Test func marksOnlyWhatItIsSureOf() throws {
        let page = "The rent is £1,450\na month. Pets are\nallowed. No smoking."
        let range = try #require(ClosestLine.range(of: "The rent is £1,450 a month.", in: page))
        #expect((page as NSString).substring(with: range) == "The rent is £1,450\na month.")
        #expect(ClosestLine.range(of: "Pets are allowed.", in: page) != nil)
        #expect(ClosestLine.range(of: "The rent is £1,460 a month.", in: page) == nil)
        // There twice, or too short to tell.
        #expect(ClosestLine.range(of: "Total due: £20", in: "Total due: £20\nPaid\nTotal due: £20") == nil)
        #expect(ClosestLine.range(of: "No.", in: page) == nil && ClosestLine.range(of: "Longer than the page is", in: "Page") == nil)
        let emoji = "👩‍👩‍👧 Família\nJosé pagou 20 €."
        let found = try #require(ClosestLine.range(of: "José pagou 20 €.", in: emoji))
        #expect((emoji as NSString).substring(with: found) == "José pagou 20 €.")
    }

    /// A word broken by a hyphen is one word in the passage, and the same words stand whole
    /// elsewhere: the one place that reads the same isn't the passage's.
    @Test func neverMarksOtherWordsThatReadTheSame() throws {
        let wrapped = "The fee is non-\nrefundable.\n"
        #expect(FileText.split(wrapped) == ["The fee is nonrefundable."])
        for other in ["Rejected wording: The fee is nonrefundable.", "The fee is non-refundable.", "The fee is non\nrefundable",
                      "* The fee, is “non” refundable!", "The fee is – nonrefundable"] {
            #expect(ClosestLine.range(of: "The fee is nonrefundable.", in: wrapped + other) == nil, "\(other)")
            #expect(ClosestLine.range(of: "The fee is nonrefundable.", in: other + "\n" + wrapped) == nil, "\(other)")
        }
        // Alone, it's marked, over both lines.
        let page = "Fees\n" + wrapped + "Pets are allowed."
        let range = try #require(ClosestLine.range(of: "The fee is nonrefundable.", in: page))
        #expect((page as NSString).substring(with: range) == "The fee is non-\nrefundable.")
        // The same but for a sign, a currency or a tick.
        for (line, other) in [("Balance: £750.00", "Balance: -£750.00"), ("Refund due 1,250", "Refund due (1,250)"), ("☒ Pets allowed", "☐ Pets allowed"),
                              ("Total due $20.00", "Total due £20.00")] {
            #expect(ClosestLine.range(of: line, in: line + "\n" + other) == nil && ClosestLine.range(of: other, in: line + "\n" + other) == nil)
        }
    }

    /// The marks at its ends are part of it when they're there, over a line break too.
    @Test func marksASignWithItsFigure() throws {
        for (line, page, marked) in [("- £750 is due", "Rent\n-\n£750 is due\nEnd", "-\n£750 is due"), ("(1,250.00)", "Loss (1,250.00) so far", "(1,250.00)"),
                                     ("+ 750 a month", "Rent 750 a month", "750 a month"), ("José pagó 20 €", "👩‍👩‍👧 José pagó 20 €\nx", "José pagó 20 €")] {
            let range = try #require(ClosestLine.range(of: line, in: page))
            #expect((page as NSString).substring(with: range) == marked)
        }
    }

    /// What the range relies on: whatever `FileText` does to a page, its passages hold every
    /// letter and digit of it, in order. So a passage's own place is always among the matches.
    @Test func passagesKeepEveryLetterInOrder() {
        func letters(_ text: String) -> [Unicode.Scalar] { ClosestLine.Letters(text).all }
        let pieces = ["non-", "refundable", "The fee", "the fee", "is", "£750", "-", "–", "•", "✓", "☒", "USD", "CR", "1,250.00", "20 %", ".", "!", ":", "(", ")",
                      "\n", "\n", "\n", " ", " ", "\r\n", "\u{2028}", "|", "———", "……", "租金每月", "是一千元。", "👩‍👩‍👧", "é", "e\u{301}", "\u{AD}", "\u{F0B7}", "①", "٣٤", "ﬁne", "No.", "5-"]
        for _ in 0..<3_000 {
            let page = (0..<Int.random(in: 1...40)).map { _ in pieces.randomElement()! }.joined(separator: Bool.random() ? " " : "")
            let passages = FileText.split(page)
            #expect(passages.flatMap(letters) == letters(page), "\(page.debugDescription)")
            // So a mark is always on the passage itself.
            var before = 0
            for passage in passages {
                if let range = ClosestLine.range(of: passage, in: page) {
                    let start = String(page.utf16.prefix(range.location)) ?? page
                    #expect(letters(start).count == before, "\(page.debugDescription): \(passage.debugDescription)")
                }
                before += letters(passage).count
            }
        }
    }

    /// The reviewer's own page, as a real PDF, from the question to the mark.
    @MainActor @Test func theWindowNeverMarksTheRejectedWording() async throws {
        struct Model: AskModel {
            var limit: Int { 4096 }
            func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { $0.yield("The fee is nonrefundable."); $0.finish() }
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Rejected-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, last, marks) in [("Rejected.pdf", "Rejected wording: The fee is nonrefundable.", 0), ("Alone.pdf", "👩‍👩‍👧 Pets are allowed 😀.", 2)] {
            let file = folder.appendingPathComponent(name)
            var box = CGRect(x: 0, y: 0, width: 500, height: 400)
            let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
            for number in 1...5 {
                let lines = number == 3 ? ["The fee is non-", "refundable.", last] : ["Page \(number) says little."]
                context.beginPDFPage(nil)
                for (row, text) in lines.enumerated() {
                    let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                    context.textPosition = CGPoint(x: 40, y: 340 - CGFloat(row) * 24)
                    CTLineDraw(CTLineCreateWithAttributedString(line), context)
                }
                context.endPDFPage()
            }
            context.closePDF()
            let ask = AskService(findModel: { Model() })
            ask.filesChanged([file])
            ask.open()
            ask.draft = "Is the fee refundable?"
            ask.submit()
            await ask.job?.value
            let line = try #require(ask.closestLine)
            #expect(line.text == "The fee is nonrefundable." && line.page == 3)
            let pdf = try #require(PDFDocument(url: file)), page = try #require(pdf.page(at: 2))
            PageWindowController.makeWindow(line, page: page, of: pdf).contentView?.layoutSubtreeIfNeeded()
            #expect(page.annotations.count == marks, "\(name)")
            // On the first two lines, above the third.
            #expect(page.annotations.allSatisfy { $0.bounds.midY > 304 })
        }
    }

    /// Marked in the window's copy of the page; a scan's words aren't in the file to mark.
    @MainActor @Test func theWindowMarksTheLine() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Marks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Lease.pdf")
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.string = "Payments\nThe rent is £1,450 a month.\nPets are allowed."
        try view.dataWithPDF(inside: view.bounds).write(to: file)
        for (isFromScan, marks) in [(false, 1), (true, 0)] {
            let pdf = try #require(PDFDocument(url: file)), page = try #require(pdf.page(at: 0))
            let line = ClosestLine(file: file, text: "The rent is £1,450 a month.", page: 1, isNumbered: false,
                                   isFromScan: isFromScan, signNote: nil)
            let window = PageWindowController.makeWindow(line, page: page, of: pdf)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(page.annotations.count == marks && window.title == "Lease.pdf")
        }
        #expect(PDFDocument(url: file)?.page(at: 0)?.annotations.isEmpty == true)
    }

    @Test func knowsWhichPagesWereScanned() {
        let text = FileText(pages: ["Typed words here.", "Scanned words here."], scanned: [1])
        #expect(text.passages.map(\.isFromScan) == [false, true])
        #expect(FileText(pages: ["Only page."]).passages.map(\.isFromScan) == [false])
    }
}

@MainActor
struct ShowPageTests {
    private struct Model: AskModel {
        var limit: Int { 4096 }
        func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.yield("£1,450"); $0.finish() }
        }
    }

    @MainActor private final class File {
        var isCurrent = true
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShowPage-\(UUID().uuidString)")
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    /// A question asked about a file with these pages.
    private func asked(_ name: String, pages: [String], scanned: Set<Int> = [], _ state: File) async throws -> AskService {
        try FileManager.default.createDirectory(at: state.folder, withIntermediateDirectories: true)
        let file = state.folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        let ask = AskService(findModel: { Model() }, read: { _, _ in FileText(pages: pages, scanned: scanned) },
                             isCurrent: { _, _ in await state.isCurrent })
        ask.filesChanged([file])
        ask.open()
        ask.draft = "How much is the rent?"
        ask.submit()
        await ask.job?.value
        return ask
    }

    @Test func opensThePageTheLineIsOn() async throws {
        let ask = try await asked("Lease.pdf", pages: ["Pets are allowed.", "The rent is £1,450 a month."], scanned: [1], File())
        var shown: [ClosestLine] = [], contents: [Data] = []
        ask.onShowPage = { shown.append($0); contents.append($1) }
        ask.showPage()
        await ask.pageCheck?.value
        #expect(shown.map(\.page) == [2] && shown.first?.isNumbered == true && shown.first?.isFromScan == true)
        #expect(shown.first?.text == "The rent is £1,450 a month." && contents == [Data("x".utf8)])
    }

    @Test func theOnlyPageHasNoNumberAndOtherFilesHaveNone() async throws {
        let one = try await asked("One.pdf", pages: ["The rent is £1,450 a month."], File())
        #expect(one.closestLine?.page == 1 && one.closestLine?.isNumbered == false)
        let notes = try await asked("Notes.md", pages: ["The rent is £1,450 a month."], File())
        #expect(notes.closestLine != nil && notes.closestLine?.page == nil)
        var shown = 0
        notes.onShowPage = { _, _ in shown += 1 }
        notes.showPage()
        #expect(notes.pageCheck == nil && shown == 0)
    }

    /// The page must never be of another file than the answer.
    @Test func aChangedFileOpensNothing() async throws {
        let state = File()
        let ask = try await asked("Lease.pdf", pages: ["Pets are allowed.", "The rent is £1,450 a month."], state)
        var shown = 0, replaced: [String] = []
        ask.onShowPage = { _, _ in shown += 1 }
        ask.onFileReplaced = { replaced.append($0.lastPathComponent) }
        state.isCurrent = false
        ask.showPage()
        await ask.pageCheck?.value
        #expect(shown == 0 && replaced == ["Lease.pdf"] && ask.phase == .closed && ask.closestLine == nil)
    }

    /// What opens is what was there when it was looked at, not what's there by the time it's drawn.
    @Test func aFileChangedAsItOpensIsNotWhatOpens() async throws {
        let ask = try await asked("Lease.pdf", pages: ["Pets are allowed.", "The rent is £1,450 a month."], File())
        let file = try #require(ask.closestLine?.file)
        var contents: Data?
        ask.onShowPage = { line, data in
            try? Data("another".utf8).write(to: line.file)
            contents = data
        }
        ask.showPage()
        await ask.pageCheck?.value
        #expect(contents == Data("x".utf8))
        #expect(try Data(contentsOf: file) == Data("another".utf8))
    }

    /// Another version while it's copied, and the right one again before and after: the page
    /// that would open isn't the answer's.
    @Test func aVersionInBetweenIsNotWhatOpens() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Between-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Lease.pdf")
        try Data("A".utf8).write(to: file)
        let ask = AskService(findModel: { Model() }, read: { _, _ in FileText(pages: ["Pets are allowed.", "The rent is £1,450 a month."]) },
                             isCurrent: { revision, file in
                                 // The last look finds what was there at first.
                                 try? Data("A".utf8).write(to: file)
                                 return await revision.isCurrent(file)
                             })
        ask.filesChanged([file])
        ask.open()
        ask.draft = "How much is the rent?"
        ask.submit()
        await ask.job?.value
        var shown: [Data] = []
        ask.onShowPage = { shown.append($1) }
        ask.showPage()
        await ask.pageCheck?.value
        #expect(shown == [Data("A".utf8)])
        try Data("B".utf8).write(to: file)
        ask.showPage()
        await ask.pageCheck?.value
        #expect(shown.count == 1 && ask.phase == .closed)
    }

    /// Large enough not to be read at once, written over, then deleted.
    @Test func whatOpensOutlivesTheFile() async throws {
        let state = File()
        try FileManager.default.createDirectory(at: state.folder, withIntermediateDirectories: true)
        let file = state.folder.appendingPathComponent("Scan.pdf"), before = Data(repeating: 7, count: 3_000_000)
        try before.write(to: file)
        let contents = try #require(await AskService.contents(of: file)).data
        try Data(repeating: 9, count: 100).write(to: file)
        try FileManager.default.removeItem(at: file)
        #expect(contents == before)
        #expect(await AskService.contents(of: file) == nil)
    }

    /// A page asked for just before the answer went isn't opened after it.
    @Test func leavingTheAnswerCancelsIt() async throws {
        let ask = try await asked("Lease.pdf", pages: ["Pets are allowed.", "The rent is £1,450 a month."], File())
        var shown = 0
        ask.onShowPage = { _, _ in shown += 1 }
        ask.showPage()
        ask.close()
        await ask.pageCheck?.value
        #expect(shown == 0)
    }
}
