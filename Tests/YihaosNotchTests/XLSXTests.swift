import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Reading .xlsx files for CSV, without Excel.
struct XLSXTests {
    /// Zips the parts into an .xlsx with the system's `zip`.
    private func workbook(_ parts: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for (path, xml) in parts {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try xml.write(to: url, atomically: true, encoding: .utf8)
        }
        let out = folder.appendingPathExtension("xlsx")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = folder
        zip.arguments = ["-qr", out.path, "."]
        try zip.run()
        zip.waitUntilExit()
        try FileManager.default.removeItem(at: folder)
        return out
    }

    private let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private func sample() throws -> URL {
        try workbook([
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><workbookPr/><sheets>
                <sheet name="Sales" sheetId="1" r:id="rId1"/>
                <sheet name="Secret" sheetId="2" state="hidden" r:id="rId2"/>
                <sheet name="Q1/Q2" sheetId="3" r:id="rId3"/>
                </sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>
                <Relationship Id="rId2" Type="\(rel)/worksheet" Target="worksheets/sheet2.xml"/>
                <Relationship Id="rId3" Type="\(rel)/worksheet" Target="/xl/worksheets/sheet3.xml"/>
                </Relationships>
                """,
            "xl/sharedStrings.xml": """
                <sst xmlns="\(main)"><si><t>名前</t></si><si><r><t>Hello, </t></r><r><t>"world"</t></r></si>
                <si><t>東京</t><rPh sb="0" eb="2"><t>トウキョウ</t></rPh></si></sst>
                """,
            "xl/styles.xml": """
                <styleSheet xmlns="\(main)"><numFmts><numFmt numFmtId="164" formatCode="yyyy/mm/dd;@"/>
                <numFmt numFmtId="165" formatCode="#,##0 &quot;days&quot;"/></numFmts>
                <cellStyleXfs><xf numFmtId="14"/></cellStyleXfs>
                <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="22"/></cellXfs></styleSheet>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData>
                <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>
                <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" s="1"><v>46343</v></c><c r="C2" s="2"><v>12</v></c></row>
                <row r="4"><c r="A4" t="b"><v>1</v></c><c r="B4" s="3"><v>46343.5</v></c><c r="C4"><f>1/3</f><v>0.33333333333333331</v></c></row>
                <row r="5"><c r="A5" t="inlineStr"><is><t>line
                two</t></is></c><c r="B5" s="1"/></row>
                </sheetData></worksheet>
                """,
            "xl/worksheets/sheet2.xml": """
                <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData></worksheet>
                """,
            "xl/worksheets/sheet3.xml": """
                <x:worksheet xmlns:x="\(main)"><x:sheetData><x:row><x:c><x:v>7</x:v></x:c><x:c t="str"><x:v>ok</x:v></x:c></x:row></x:sheetData></x:worksheet>
                """,
        ])
    }

    @Test func readsVisibleSheetsAsText() throws {
        let url = try sample()
        defer { try? FileManager.default.removeItem(at: url) }
        let sheets = try XLSX.read(url, name: "Book.xlsx").sheets
        #expect(sheets.map(\.name) == ["Sales", "Q1/Q2"])
        #expect(sheets[0].rows == [
            ["名前", "", "Hello, \"world\""],
            ["東京", "2026-11-17", "12"],
            [],
            ["TRUE", "2026-11-17 12:00:00", "0.333333333333333"],
            ["line\ntwo"],
        ])
        #expect(sheets[1].rows == [["7", "ok"]])
    }

    /// unzip takes some signs in a name for a pattern, which another file's name can match.
    @Test(arguments: [("a[1].xlsx", "a1.xlsx"), ("a*.xlsx", "ab.xlsx"), ("a?.xlsx", "ab.xlsx"), ("[a].xlsx", "a.xlsx"), ("é[1].xlsx", "é1.xlsx"),
                      ("a\\[1].xlsx", "a1.xlsx"), ("a[1]", "a1")])
    func theFileItselfIsReadAndNotItsNeighbour(name: String, neighbour: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("d[1]-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (file, words) in [(name, "Its own"), (neighbour, "Another's")] {
            let made = try workbook(["x.xml": words])
            try FileManager.default.moveItem(at: made, to: folder.appendingPathComponent(file))
        }
        let read = try XLSX.part("x.xml", in: folder.appendingPathComponent(name), name: name)
        #expect(read.map { String(decoding: $0, as: UTF8.self) } == "Its own")
    }

    /// A long text that many cells show is as long as it is in each of them.
    @Test func textShownManyTimesIsCounted() throws {
        let rows = (1...300).map { "<row r=\"\($0)\"><c r=\"A\($0)\" t=\"s\"><v>0</v></c></row>" }.joined()
        let book = try oneSheet(rows, ["xl/sharedStrings.xml": "<sst xmlns=\"\(main)\"><si><t>\(String(repeating: "x", count: 1_000_000))</t></si></sst>"])
        defer { try? FileManager.default.removeItem(at: book) }
        #expect(throws: ConvertError.tooLarge("a.xlsx")) { try XLSX.read(book, name: "a.xlsx") }
    }

    @Test func writesOneCSVOrAFolderOfThem() async throws {
        let url = try sample()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        let made = try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book").url
        #expect(made.lastPathComponent == "Book")
        let names = try FileManager.default.contentsOfDirectory(atPath: made.path).sorted()
        #expect(names == ["Q1-Q2.csv", "Sales.csv"])
        let data = try Data(contentsOf: made.appendingPathComponent("Sales.csv"))
        #expect(data.starts(with: [0xEF, 0xBB, 0xBF]))
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        #expect(text.hasPrefix("名前,,\"Hello, \"\"world\"\"\"\r\n東京,2026-11-17,12\r\n,,\r\n"))
    }

    /// A colour in a number format doesn't make it a duration, and a conditional
    /// format's numFmt doesn't replace the workbook's own with the same id.
    @Test func coloursAndConditionalFormatsStayNumbers() async throws {
        let url = try workbook([
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
                """,
            "xl/styles.xml": """
                <styleSheet xmlns="\(main)"><numFmts>
                <numFmt numFmtId="164" formatCode="[Magenta]0.00"/><numFmt numFmtId="165" formatCode="[mm]:ss"/>
                <numFmt numFmtId="166" formatCode="0.0"/></numFmts>
                <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="166"/></cellXfs>
                <dxfs><dxf><numFmt numFmtId="166" formatCode="[h]:mm"/></dxf></dxfs></styleSheet>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData>
                <row r="1"><c r="A1" s="1"><v>12.5</v></c><c r="B1" s="2"><v>0.0625</v></c><c r="C1" s="3"><v>2.5</v></c></row>
                </sheetData></worksheet>
                """,
        ])
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        let styles = try #require(XLSX.numberStyles(Data("""
            <styleSheet><numFmts><numFmt numFmtId="164" formatCode="[Magenta]0.00"/>
            <numFmt numFmtId="165" formatCode="[mm]:ss"/><numFmt numFmtId="166" formatCode="0.0"/></numFmts>
            <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="166"/></cellXfs>
            <dxfs><dxf><numFmt numFmtId="166" formatCode="[h]:mm"/></dxf></dxfs></styleSheet>
            """.utf8)))
        #expect(styles == [2: .elapsed])
        let made = try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book").url
        let text = String(decoding: try Data(contentsOf: made).dropFirst(3), as: UTF8.self)
        // 0.0625 days is 1.5 hours.
        #expect(text == "12.5,1:30:00,2.5\r\n")
    }

    @Test func hostileFilesDontCrashOrBalloon() throws {
        let url = try workbook([
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData>
                <row r="-9223372036854775808"><c><v>1</v></c></row>
                <row r="9223372036854775807"/><row/><row/>
                <row r="1"><c r="XFD1"><v>1</v></c></row><row r="1048576"><c r="A1048576"><v>1</v></c></row>
                </sheetData></worksheet>
                """,
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ConvertError.tooLarge("Big.xlsx")) { try XLSX.read(url, name: "Big.xlsx") }
    }

    /// Two visible sheets and a chart sheet; `second` is the second sheet's XML, or nil
    /// to leave its part out.
    private func twoSheets(second: String?) throws -> URL {
        var parts = [
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets>
                <sheet name="One" sheetId="1" r:id="rId1"/><sheet name="Chart" sheetId="2" r:id="rId2"/>
                <sheet name="Two" sheetId="3" r:id="rId3"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>
                <Relationship Id="rId2" Type="\(rel)/chartsheet" Target="chartsheets/sheet1.xml"/>
                <Relationship Id="rId3" Type="\(rel)/worksheet" Target="worksheets/sheet2.xml"/></Relationships>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData></worksheet>
                """,
        ]
        if let second { parts["xl/worksheets/sheet2.xml"] = second }
        return try workbook(parts)
    }

    @Test func chartSheetsAreLeftOutOnPurpose() throws {
        let url = try twoSheets(second: """
            <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><v>2</v></c></row></sheetData></worksheet>
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try XLSX.read(url, name: "Book.xlsx").sheets.map(\.name) == ["One", "Two"])
    }

    @Test(arguments: [
        nil,
        // Cut off part-way: the first cell parses, then the XML breaks.
        "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData><row r=\"1\"><c r=\"A1\"><v>2</v></c></row><row r=\"2\"><c r=\"A2\"><v>3",
    ])
    func aMissingOrBrokenSheetFailsWithNothingSaved(second: String?) async throws {
        let url = try twoSheets(second: second)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        #expect(throws: ConvertError.unreadable("Book.xlsx")) { try XLSX.read(url, name: "Book.xlsx") }
        await #expect(throws: ConvertError.unreadable("Book.xlsx")) {
            try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    /// One visible sheet holding `cells` (a row's XML), with `extra` parts added or,
    /// as "", left out.
    private func oneSheet(_ cells: String, _ extra: [String: String] = [:]) throws -> URL {
        var parts = [
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData><row r="1">\(cells)</row></sheetData></worksheet>
                """,
        ]
        for (path, xml) in extra { parts[path] = xml.isEmpty ? nil : xml }
        return try workbook(parts)
    }

    /// Fails as unreadable, and saves nothing.
    private func expectUnreadable(_ url: URL) async throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        #expect(throws: ConvertError.unreadable("Book.xlsx")) { try XLSX.read(url, name: "Book.xlsx") }
        await #expect(throws: ConvertError.unreadable("Book.xlsx")) {
            try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    /// Every visible sheet empty: no CSV holding only a byte-order mark.
    @Test func anEmptyWorkbookSaysSoAndSavesNothing() async throws {
        let url = try oneSheet("")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        await #expect(throws: ConvertError.noCells("Book.xlsx")) {
            try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func inlineTextNeedsNoSharedStrings() throws {
        let url = try oneSheet(#"<c r="A1" t="inlineStr"><is><t>hi</t></is></c><c r="B1"><v>2</v></c><c r="C1" t="s"/>"#)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try XLSX.read(url, name: "Book.xlsx").sheets == [XLSX.Sheet(name: "S", rows: [["hi", "2"]])])
    }

    @Test func aSharedStringThatIsntThereFails() async throws {
        // No table at all.
        try await expectUnreadable(try oneSheet(#"<c r="A1" t="s"><v>0</v></c>"#))
        // Past the end of the table, or not a number.
        let table = ["xl/sharedStrings.xml": #"<sst xmlns="\#(main)"><si><t>only</t></si></sst>"#]
        try await expectUnreadable(try oneSheet(#"<c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>"#, table))
        try await expectUnreadable(try oneSheet(#"<c r="A1" t="s"><v>x</v></c>"#, table))
        // In range: fine.
        let fine = try oneSheet(#"<c r="A1" t="s"><v>0</v></c>"#, table)
        defer { try? FileManager.default.removeItem(at: fine) }
        #expect(try XLSX.read(fine, name: "Book.xlsx").sheets.first?.rows == [["only"]])
    }

    @Test(arguments: ["xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml"])
    func cutOffWorkbookPartsFail(path: String) async throws {
        let whole = [
            "xl/workbook.xml": #"<workbook xmlns="\#(main)" xmlns:r="\#(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/><sheet name="T" sheetId="2" r:id="rId2"/></sheets></workbook>"#,
            "xl/_rels/workbook.xml.rels": #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="\#(rel)/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="\#(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>"#,
            "xl/styles.xml": #"<styleSheet xmlns="\#(main)"><cellXfs><xf numFmtId="0"/><xf numFmtId="14"/></cellXfs></styleSheet>"#,
        ]
        // Whole, it reads; cut off after the first sheet, relationship or style, it fails.
        let good = try oneSheet(#"<c r="A1" s="1"><v>46343</v></c>"#, whole)
        #expect(try XLSX.read(good, name: "Book.xlsx").sheets.first?.rows == [["2026-11-17"]])
        try? FileManager.default.removeItem(at: good)
        let text = try #require(whole[path])
        let cut = String(text[..<text.range(of: "/>")!.upperBound])
        try await expectUnreadable(try oneSheet(#"<c r="A1" s="1"><v>46343</v></c>"#, [path: cut].merging(whole) { a, _ in a }))
    }

    @Test func brokenSharedStringsFail() {
        #expect(throws: ConvertError.unreadable("B.xlsx")) {
            try XLSX.sharedStrings(Data("<sst><si><t>a</t></si><si><t>b".utf8), limit: 10, name: "B.xlsx")
        }
    }

    @Test func quotesEveryKindOfLineBreak() {
        let fields = ["a\r\nb", "\r\n", "a\rb", "a\nb", "plain", "x,y"]
        for value in fields where value != "plain" {
            #expect(CSV.field(value).hasPrefix("\""), "\(value.debugDescription)")
        }
        #expect(CSV.field("plain") == "plain")
        // Read back by a reader that goes scalar by scalar: one record, the same fields.
        let rows = CSV.rows(CSV.text([fields]))
        #expect(rows == [fields])
    }

    @Test func notAWorkbook() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).xlsx")
        try Data("not a zip".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ConvertError.unreadable("Fake.xlsx")) { try XLSX.read(url, name: "Fake.xlsx") }
    }

    @Test func cellsAndDates() {
        #expect(XLSX.column("A1") == 0)
        #expect(XLSX.column("AB12") == 27)
        #expect(XLSX.column("XFD1") == 16_383)
        #expect(XLSX.column("12") == nil)
        #expect(XLSX.date(1, date1904: false) == "1900-01-01")
        #expect(XLSX.date(61, date1904: false) == "1900-03-01")
        #expect(XLSX.date(1, date1904: true) == "1904-01-02")
        #expect(XLSX.date(0.75, date1904: false) == "18:00:00")
        #expect(XLSX.date(-1, date1904: false) == nil)
        #expect(XLSX.numberStyle(id: 14, code: nil) == .date)
        #expect(XLSX.numberStyle(id: 170, code: "[$-409]mmm d, yyyy") == .date)
        #expect(XLSX.numberStyle(id: 171, code: "#,##0.00 \"days\"") == nil)
        #expect(XLSX.numberStyle(id: 172, code: "[Red]0.0") == nil)
        #expect(XLSX.numberStyle(id: 173, code: "0.0 _s") == nil)
        #expect(XLSX.numberStyle(id: 174, code: "h:mm AM/PM") == .time)
        #expect(XLSX.numberStyle(id: 175, code: "[h]:mm") == .elapsed)
        #expect(XLSX.numberStyle(id: 176, code: "[mm]:ss") == .elapsed)
        #expect(XLSX.numberStyle(id: 177, code: "[SS]") == .elapsed)
        #expect(XLSX.numberStyle(id: 178, code: "[Magenta]0.00") == nil)
        #expect(XLSX.numberStyle(id: 179, code: "[Black]#,##0;[Red]-#,##0") == nil)
        #expect(XLSX.numberStyle(id: 180, code: "[Red][h]:mm") == .elapsed)
        #expect(XLSX.numberStyle(id: 0, code: nil) == nil)
        #expect(XLSX.dateTime(1.25, style: .elapsed, date1904: false) == "30:00:00")
        #expect(XLSX.dateTime(46343.75, style: .time, date1904: false) == "18:00:00")
        #expect(XLSX.format(1e15) == "1000000000000000")
        #expect(XLSX.format(0.1 + 0.2) == "0.3")
        #expect(XLSX.unescape("a_x000D_b_x005F_x") == "a\rb_x")
        #expect(XLSX.resolve("../xl/worksheets/sheet1.xml") == "xl/worksheets/sheet1.xml")
        #expect(XLSX.resolve("/xl/a.xml") == "xl/a.xml")
        #expect(XLSX.cell("B12")! == (1, 11))
        #expect(XLSX.cell("A0")?.row == nil)
        #expect(CSV.text([["a", "b c", " x"], ["1"]]) == "a,b c,\" x\"\r\n1,,\r\n")
        #expect(CSV.fileName(".hidden/one:two") == "_hidden-one-two")
    }
}
