import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// What a conversion leaves behind is said, in a line of its own.
final class LeftOutTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LeftOutTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("out"), withIntermediateDirectories: true)
        return url
    }()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func note(_ file: URL, to target: ConvertTarget) async throws -> ConvertNote? {
        try await Converters.convert(file, to: target, options: .init(useWord: false),
                                     into: folder.appendingPathComponent("out")) { _ in }.note
    }

    /// The parts as a zip, which is what Office and OpenDocument files are.
    private func zip(_ name: String, _ parts: [String: String]) throws -> URL {
        let inside = folder.appendingPathComponent(UUID().uuidString)
        for (path, text) in parts {
            let url = inside.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let out = folder.appendingPathComponent(name)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = inside
        zip.arguments = ["-qr", out.path, "."]
        try zip.run()
        zip.waitUntilExit()
        return out
    }

    // MARK: Pictures

    private func makePicture(_ name: String, _ type: UTType, frames: Int) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames, nil))
        for frame in 0..<frames {
            let context = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: CGFloat(frame) / 5, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func anAnimatedPictureSaysItsFirstFrameWasKept() async throws {
        for (name, type) in [("a.gif", UTType.gif), ("b.png", .png)] {
            let said = try await note(try makePicture(name, type, frames: 5), to: .jpeg)
            #expect(said?.text == "It's animated: only the first of its 5 frames was kept.")
            // Nothing went wrong, so no amber.
            #expect(said?.needsLook == false)
        }
        #expect(try await note(try makePicture("still.gif", .gif, frames: 1), to: .jpeg) == nil)
    }

    /// In a PDF too, on its own or among others, where it's said which.
    @Test func anAnimatedPictureInAPDFSaysSo() async throws {
        let cat = try makePicture("cat.gif", .gif, frames: 5), still = try makePicture("still.gif", .gif, frames: 1)
        let dog = try makePicture("dog.png", .png, frames: 3), page = folder.appendingPathComponent("page.pdf")
        #expect(try await note(still, to: .pdf) == nil)
        #expect(try await note(cat, to: .pdf) == .init(kind: .leftOut, text: "It's animated: only the first of its 5 frames was kept."))
        #expect(try await Converters.combinedPDF([still], out: page, stripLocation: true) == nil)

        func said(_ files: [URL]) async throws -> ConvertNote? {
            // Through what a drop goes through, as one PDF.
            let outcome = await ConvertService.run(files, to: .pdf, combining: true, options: .init(useWord: false),
                                                   destination: .folder, folder: folder.appendingPathComponent("out").path,
                                                   sizer: { _ in 1 }) { _, _ in }
            #expect(outcome.failures.isEmpty && outcome.converted == 1)
            return outcome.warnings.first?.note
        }
        #expect(try await said([still, page]) == nil)
        let one = try await said([page, still, cat])
        #expect(one == .init(kind: .leftOut, text: "cat.gif is animated: only the first of its 5 frames was kept."))
        #expect(one?.needsLook == false)
        #expect(try await said([cat, page, dog])?.text == "cat.gif, dog.png are animated: only the first frame of each was kept.")
    }

    // MARK: Workbooks

    private func workbook(_ name: String, hidden: [String]) throws -> URL {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let states = [""] + hidden.map { " state=\"\($0)\"" }
        var parts = [
            "xl/workbook.xml": "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets>"
                + states.enumerated().map { "<sheet name=\"S\($0)\" sheetId=\"\($0 + 1)\"\($1) r:id=\"r\($0)\"/>" }.joined()
                + "</sheets></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + states.indices.map { "<Relationship Id=\"r\($0)\" Type=\"\(rel)/worksheet\" Target=\"worksheets/s\($0).xml\"/>" }.joined()
                + "</Relationships>",
        ]
        for index in states.indices {
            parts["xl/worksheets/s\(index).xml"] =
                "<worksheet xmlns=\"\(main)\"><sheetData><row r=\"1\"><c r=\"A1\"><v>\(index)</v></c></row></sheetData></worksheet>"
        }
        return try zip(name, parts)
    }

    @Test func hiddenSheetsAreCounted() async throws {
        #expect(try await note(try workbook("none.xlsx", hidden: []), to: .csv) == nil)
        let one = try await note(try workbook("one.xlsx", hidden: ["hidden"]), to: .csv)
        #expect(one?.text == "1 hidden sheet was left out.")
        #expect(one?.needsLook == false)
        let two = try await note(try workbook("two.xlsx", hidden: ["hidden", "veryHidden"]), to: .csv)
        #expect(two?.text == "2 hidden sheets were left out.")
    }

    /// Made by a program that doesn't work formulas out, and never opened in one that does.
    @Test func formulasWithoutAResultAreCounted() async throws {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        func said(_ cells: String) async throws -> ConvertNote? {
            let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            return try await note(try zip("made.xlsx", [
                "xl/workbook.xml": "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"S\" sheetId=\"1\" r:id=\"r1\"/></sheets></workbook>",
                "xl/_rels/workbook.xml.rels": """
                    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
                    <Relationship Id="r1" Type="\(rel)/worksheet" Target="worksheets/s.xml"/></Relationships>
                    """,
                "xl/worksheets/s.xml": "<worksheet xmlns=\"\(main)\"><sheetData><row r=\"1\">\(cells)</row></sheetData></worksheet>",
            ]), to: .csv)
        }
        let one = try await said("<c r=\"A1\"><v>5</v></c><c r=\"B1\"><f>A1*2</f></c>")
        #expect(one?.text == "1 formula has no saved result, so its cell is blank. Open and save it in Excel or Numbers first.")
        #expect(one?.needsLook == true)
        // One that comes to nothing isn't missing anything.
        #expect(try await said("<c r=\"A1\"><f>2+3</f><v>5</v></c><c r=\"B1\" t=\"str\"><f>\"\"</f><v></v></c>") == nil)
    }

    // MARK: Documents

    /// `parts` are others it has, by name ("footnotes"), with what they say.
    private func word(_ name: String, picture: Bool, parts: [String: String] = [:], numbering: String? = nil,
                      body: String = "<w:p><w:r><w:t>Hello</w:t></w:r></w:p>") throws -> URL {
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let others = parts.map { part, words in
            ("word/\(part).xml", "<w:x xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:p><w:r>\(words)</w:r></w:p></w:x>")
        }
        let lists = numbering.map { ["word/numbering.xml": "<w:numbering>\($0)</w:numbering>"] } ?? [:]
        return try zip(name, Dictionary(uniqueKeysWithValues: others).merging(lists) { first, _ in first }.merging([
            "[Content_Types].xml": """
                <Types xmlns="\(package)/content-types">
                <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
                <Default Extension="png" ContentType="image/png"/>
                <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
                """,
            "_rels/.rels": """
                <Relationships xmlns="\(package)/relationships"><Relationship Id="r1" Type="\(rel)/officeDocument" Target="word/document.xml"/></Relationships>
                """,
            "word/_rels/document.xml.rels": """
                <Relationships xmlns="\(package)/relationships"><Relationship Id="r1" Type="\(rel)/styles" Target="styles.xml"/>
                \(picture ? "<Relationship Id=\"r2\" Type=\"\(rel)/image\" Target=\"media/image1.png\"/>" : "")\
                \(parts.keys.enumerated().map { "<Relationship Id=\"p\($0)\" Type=\"\(rel)/part\" Target=\"\($1).xml\"/>" }.joined())</Relationships>
                """,
            "word/document.xml": """
                <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" xmlns:v="urn:schemas-microsoft-com:vml" xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><w:body>\(body)</w:body></w:document>
                """,
        ]) { first, _ in first })
    }

    @Test func aWordFilesFootnotesAndHeadersAreMentioned() async throws {
        func said(_ parts: [String: String], picture: Bool = false, to target: ConvertTarget = .text) async throws -> String? {
            try await note(try word("contract.docx", picture: picture, parts: parts), to: target)?.text
        }
        #expect(try await said(["footnotes": "<w:t>See clause 4.</w:t>"]) == "Its footnotes were left out.")
        #expect(try await said(["footnotes": "<w:t>See</w:t>", "header2": "<w:t xml:space=\"preserve\">Draft </w:t>", "footer1": "<w:t>Ltd</w:t>"])
                == "Its footnotes, headers and footers were left out.")
        // Word writes these when there's nothing to say, and nobody misses a page number.
        #expect(try await said(["footnotes": "<w:separator/>", "footer1": "<w:t>Page 1 of 7</w:t>"]) == nil)
        #expect(try await said(["endnotes": "<w:t>1</w:t>"], picture: true, to: .word)
                == "Its pictures were left out: they need Microsoft Word or Pages. Its endnotes were left out.")
    }

    @Test func aWordFilesTextBoxesComeOnce() async throws {
        func line(_ text: String) -> String { "<w:p><w:r><w:t>\(text)</w:t></w:r></w:p>" }
        func box(_ text: String) -> String {
            """
            <w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing><wps:txbx><w:txbxContent>\(text)</w:txbxContent></wps:txbx></w:drawing></mc:Choice>\
            <mc:Fallback><w:pict><v:textbox><w:txbxContent>\(text)</w:txbxContent></v:textbox></w:pict></mc:Fallback></mc:AlternateContent></w:r></w:p>
            """
        }
        let body = line("Before") + box(line("Pay by Friday") + box(line("Or Monday"))) + line("After")
            + "<w:p><w:r><w:t>Clause 3</w:t><w:br w:type=\"page\"/><w:t>Clause 4</w:t></w:r></w:p>"
        let letter = try word("letter.docx", picture: false, body: body)
        let before = try Data(contentsOf: letter)
        #expect(try await note(letter, to: .text) == nil)
        let text = try String(contentsOf: folder.appendingPathComponent("out/letter.txt"), encoding: .utf8)
        #expect(text.split(separator: "\n") == ["Before", "Pay by Friday", "Or Monday", "After", "Clause 3", "Clause 4"], "\(text)")
        // The copy that was read is gone, and the original is as it was.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("out").path) == ["letter.txt"])
        #expect(try Data(contentsOf: letter) == before)
        // One that's only in the older way stays.
        #expect(WordBoxes.withoutRepeats(Data("<mc:Choice><w:drawing/></mc:Choice><mc:Fallback><w:txbxContent/></mc:Fallback>".utf8)) == nil)
    }

    /// Long files are gone through once, however their parts are nested. (Each took minutes.)
    @Test(.timeLimit(.minutes(1))) func longWordFilesTakeNoLonger() async throws {
        let count = 60_000, older = "<mc:Fallback><w:txbxContent/></mc:Fallback>"
        #expect(WordBoxes.withoutRepeats(Data((String(repeating: older, count: count)).utf8)) == nil)
        let nested = String(repeating: "<mc:Fallback>", count: count) + "txbxContent" + String(repeating: "</mc:Fallback>", count: count)
        #expect(WordBoxes.withoutRepeats(Data(("<mc:Choice>txbxContent</mc:Choice>" + nested + "x").utf8)) == Data("<mc:Choice>txbxContent</mc:Choice>x".utf8))
        // The newer one's text counts for the older ones after it, up to the next newer one.
        let pairs = "<mc:Choice>txbxContent</mc:Choice>\(older)a\(older)<mc:Choice></mc:Choice>\(older)b"
        #expect(WordBoxes.withoutRepeats(Data(pairs.utf8)) == Data("<mc:Choice>txbxContent</mc:Choice>a<mc:Choice></mc:Choice>\(older)b".utf8))
        let item = "<w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr></w:pPr><w:r><w:t>Term</w:t></w:r></w:p>"
        let lists = try word("lists.docx", picture: false, numbering: String(repeating: "<w:num w:numId=\"1\"/>", count: count), body: item)
        #expect(try await note(lists, to: .text) == nil)
    }

    @Test func aWordFilesLostNumbersAreMentioned() async throws {
        func said(_ format: String) async throws -> String? {
            let kinds = "<w:abstractNum w:abstractNumId=\"7\"><w:lvl w:ilvl=\"0\"><w:numFmt w:val=\"\(format)\"/></w:lvl></w:abstractNum>"
                + "<w:abstractNum w:abstractNumId=\"8\"><w:lvl w:ilvl=\"0\"><w:numFmt w:val=\"decimal\"/></w:lvl></w:abstractNum>"
            let lists = "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"7\"/></w:num><w:num w:numId=\"2\"><w:abstractNumId w:val=\"8\"/></w:num>"
            let item = "<w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr></w:pPr><w:r><w:t>Term</w:t></w:r></w:p>"
            return try await note(try word("terms.docx", picture: false, numbering: kinds + lists, body: item), to: .text)?.text
        }
        #expect(try await said("decimal") == "Its numbered lists have bullets instead.")
        // Another list, that isn't used, has numbers.
        #expect(try await said("bullet") == nil)
    }

    @Test func aWordFilesLostPicturesAreMentioned() async throws {
        let letter = try word("letter.docx", picture: true)
        let said = try await note(letter, to: .pdf)
        #expect(said?.text == "Its pictures were left out: they need Microsoft Word or Pages.")
        #expect(said?.needsLook == true)
        // Nobody expects pictures in plain text.
        #expect(try await note(letter, to: .text) == nil)
        #expect(try await note(try word("plain.docx", picture: false), to: .pdf) == nil)
    }

    @Test func otherDocumentsLostPicturesAreMentioned() async throws {
        let png = try Data(contentsOf: try makePicture("dot.png", .png, frames: 1))
        let rtf = folder.appendingPathComponent("letter.rtf")
        let hex = png.map { String(format: "%02x", $0) }.joined()
        try "{\\rtf1\\ansi Hello\\par {\\pict\\pngblip\\picw20\\pich20 \(hex)}\\par}".write(to: rtf, atomically: true, encoding: .utf8)
        #expect(try await note(rtf, to: .pdf)?.text == "Its pictures were left out: they need Microsoft Word.")

        // A picture that macOS does read comes out in a PDF, but not in a Word file.
        let page = folder.appendingPathComponent("page.html")
        try "<p>Hello</p><img src=\"dot.png\">".write(to: page, atomically: true, encoding: .utf8)
        #expect(try await note(page, to: .pdf) == nil)
        #expect(try await note(page, to: .word)?.text == "Its pictures were left out: they need Microsoft Word.")
    }

    // MARK: MKV

    /// `sounds` tracks of uncompressed sound, which macOS can always read.
    private func film(_ name: String, sounds: Int = 1, dts: Bool = false, subtitles: Bool = false, chapters: Bool = false) throws -> URL {
        var tracks = (1...sounds).map { track in
            MKV.element(0xAE, [MKV.uint(0xD7, UInt64(track)), MKV.uint(0x83, 2), MKV.string(0x86, dts ? "A_DTS" : "A_PCM/INT/LIT"),
                               MKV.element(0xE1, [MKV.float(0xB5, 48_000), MKV.uint(0x9F, 2), MKV.uint(0x6264, 16)])])
        }
        if subtitles { tracks.append(MKV.element(0xAE, [MKV.uint(0xD7, 9), MKV.uint(0x83, 17), MKV.string(0x86, "S_TEXT/UTF8")])) }
        var blocks: [Data] = []
        for step in 0..<20 {
            for track in 1...sounds { blocks.append(MKV.block(track: UInt8(track), time: Int16(step * 20), frames: [MKV.frame(960 * 4)])) }
        }
        if subtitles { blocks.append(MKV.block(track: 9, frames: [Data("Hello".utf8)])) }
        let url = folder.appendingPathComponent(name)
        try MKV.file(tracks: tracks, clusters: [blocks], chapters: chapters).write(to: url)
        return url
    }

    @Test func whatAnMKVLosesIsMentioned() async throws {
        #expect(try await note(try film("plain.mkv"), to: .mp4) == nil)
        let all = try film("all.mkv", sounds: 2, subtitles: true, chapters: true)
        let said = try await note(all, to: .mp4)
        #expect(said?.text == "Left out: the other sound track, the subtitles and the chapters.")
        #expect(said?.needsLook == false)
        // Only its sound was asked for.
        #expect(try await note(all, to: .m4a)?.text == "Left out: the other sound track.")
        #expect(try await note(try film("three.mkv", sounds: 3, subtitles: true), to: .mp4)?.text
                == "Left out: 2 other sound tracks and the subtitles.")
    }

    /// Losing all the sound still leads, in the same line.
    @Test func noSoundComesBeforeTheRest() throws {
        let film = try film("dts.mkv", dts: true, subtitles: true)
        let mkv = try Matroska(url: film)
        let note = MatroskaConverter.note(for: mkv, to: .mp4, sound: nil, lost: mkv.tracks.first)
        #expect(note?.kind == .noSound)
        #expect(note?.text == "No sound: its DTS audio can't be converted. Also left out: the subtitles.")
    }
}
