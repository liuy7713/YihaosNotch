import Foundation

/// Reads the cells of an .xlsx workbook to write them as CSV, in UTF-8 (Excel's own CSV
/// on the Mac isn't, so Chinese or accented text would turn into question marks).
/// Values come out as stored: numbers without currency signs or thousands separators,
/// dates as 2026-11-17, times as 14:30:00. Needs no Excel: an .xlsx is a zip of XML
/// files, read with the system's `unzip`, one part at a time and never written to disk.
enum XLSX {
    struct Sheet: Equatable {
        let name: String
        let rows: [[String]]
    }

    /// Parts bigger than this aren't read (a zip can expand enormously).
    static let partLimit = 256 << 20
    /// Cells across the workbook, counting the empty ones that pad rows to the same
    /// width, and shared strings.
    static let cellLimit = 10_000_000
    /// All the text in the cells, in bytes: many can show the same long one.
    static let textLimit = 256 << 20

    static func canRead(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "xlsx"
    }

    /// Writes `<base>.csv` for a workbook with one sheet, or a folder `<base>` with a
    /// CSV per sheet. Hidden sheets and empty ones are left out; the note counts the hidden.
    @concurrent
    static func csv(_ input: URL, name: String, folder: URL, base: String) async throws -> (url: URL, note: ConvertNote?) {
        let (all, hidden, blank) = try read(input, name: name)
        let sheets = all.filter { !$0.rows.isEmpty }
        let left: String? = hidden == 0 ? nil : hidden == 1 ? "1 hidden sheet was left out." : "\(hidden) hidden sheets were left out."
        // Made by another program and never opened in one that works them out.
        let empty: String? = blank == 0 ? nil : (blank == 1 ? "1 formula has no saved result, so its cell is blank."
            : "\(blank) formulas have no saved result, so their cells are blank.") + " Open and save it in Excel or Numbers first."
        let said = [empty, left].compactMap(\.self).joined(separator: " ")
        let note: ConvertNote? = said.isEmpty ? nil : .init(kind: empty != nil ? .incomplete : .leftOut, text: said)
        // A file holding only the byte-order mark would look like a conversion that worked.
        guard !sheets.isEmpty else { throw ConvertError.noCells(name) }
        let bom = Data([0xEF, 0xBB, 0xBF])
        if sheets.count == 1 {
            let out = folder.appendingPathComponent("\(base).csv")
            try write(bom + Data(CSV.text(sheets[0].rows).utf8), to: out, name: name)
            return (out, note)
        }
        let sheetsFolder = folder.appendingPathComponent(Converters.folderName(base, of: "sheets"), isDirectory: true)
        try FileManager.default.createDirectory(at: sheetsFolder, withIntermediateDirectories: true)
        for sheet in sheets {
            try Task.checkCancellation()
            let out = OutputNaming.available(base: CSV.fileName(sheet.name), ext: "csv", in: sheetsFolder)
            try write(bom + Data(CSV.text(sheet.rows).utf8), to: out, name: name)
        }
        return (sheetsFolder, note)
    }

    private static func write(_ data: Data, to url: URL, name: String) throws {
        do {
            try data.write(to: url)
        } catch {
            throw ConvertError.failed(name)
        }
    }

    // MARK: Reading

    /// The sheets that show, how many worksheets are hidden, and how many formulas in those that
    /// show have no result in the file.
    static func read(_ input: URL, name: String) throws -> (sheets: [Sheet], hidden: Int, blankFormulas: Int) {
        guard let workbookData = try part("xl/workbook.xml", in: input, name: name),
              let relsData = try part("xl/_rels/workbook.xml.rels", in: input, name: name)
        else { throw ConvertError.unreadable(name) }
        // Broken part-way, these would leave sheets out, or read dates as plain numbers.
        guard let workbook = Workbook(workbookData), !workbook.sheets.isEmpty,
              let parts = relationships(relsData)
        else { throw ConvertError.unreadable(name) }
        // The usual places when the relationships don't say. A workbook may have no
        // shared strings (all its text inline): nil, and only a cell that refers to
        // one is an error.
        let strings = try part(parts.sharedStrings ?? "xl/sharedStrings.xml", in: input, name: name)
            .map { try sharedStrings($0, limit: cellLimit, name: name) }
        var styles: [Int: NumberStyle] = [:]
        if let data = try part(parts.styles ?? "xl/styles.xml", in: input, name: name) {
            guard let read = numberStyles(data) else { throw ConvertError.unreadable(name) }
            styles = read
        }

        var sheets: [Sheet] = []
        var cells = strings?.count ?? 0, text = 0
        var blankFormulas = 0
        for entry in workbook.sheets where !entry.hidden {
            try Task.checkCancellation()
            // Chart and dialog sheets have no cells: left out on purpose.
            if parts.otherSheets.contains(entry.relationship) { continue }
            // A worksheet the workbook lists but doesn't hold: a CSV without it would
            // look complete and isn't.
            guard let target = parts.worksheets[entry.relationship], let data = try part(target, in: input, name: name)
            else { throw ConvertError.unreadable(name) }
            let rows = try cellRows(data, strings: strings, styles: styles, date1904: workbook.date1904,
                                    budget: cellLimit - cells, name: name, blankFormulas: &blankFormulas)
            // Rows are padded to the widest when written.
            let width = rows.map(\.count).max() ?? 0
            let (padded, overflow) = rows.count.multipliedReportingOverflow(by: max(width, 1))
            cells += padded
            text += rows.reduce(0) { $1.reduce($0) { $0 + $1.utf8.count } }
            if overflow || cells > cellLimit || text > textLimit { throw ConvertError.tooLarge(name) }
            sheets.append(Sheet(name: entry.name, rows: rows))
        }
        return (sheets, workbook.sheets.filter { $0.hidden && parts.worksheets[$0.relationship] != nil }.count, blankFormulas)
    }

    struct Workbook {
        struct Entry {
            let name: String
            let relationship: String
            let hidden: Bool
        }
        var sheets: [Entry] = []
        var date1904 = false

        /// Nil if it isn't well-formed XML.
        init?(_ data: Data) {
            var sheets: [Entry] = []
            var date1904 = false
            let complete = XMLWalker.walk(data, start: { element, attributes in
                switch element {
                case "workbookPr":
                    let value = attributes["date1904"]?.lowercased()
                    date1904 = value == "1" || value == "true"
                case "sheet":
                    guard let id = attributes["id"] else { return }
                    let state = attributes["state"] ?? "visible"
                    sheets.append(Entry(name: attributes["name"] ?? "Sheet", relationship: id,
                                        hidden: state != "visible"))
                default: break
                }
            })
            guard complete else { return nil }
            self.sheets = sheets
            self.date1904 = date1904
        }
    }

    struct Parts {
        /// Relationship id to path, for worksheets (not chart sheets).
        var worksheets: [String: String] = [:]
        /// Relationship ids of chart, dialog and macro sheets, which hold no cells.
        var otherSheets: Set<String> = []
        var sharedStrings: String?
        var styles: String?
    }

    /// Where the workbook's parts are, from its relationships; nil if they aren't
    /// well-formed XML.
    static func relationships(_ data: Data) -> Parts? {
        var parts = Parts()
        let complete = XMLWalker.walk(data, start: { element, attributes in
            guard element == "Relationship", let id = attributes["Id"], let target = attributes["Target"],
                  let type = attributes["Type"], attributes["TargetMode"] != "External"
            else { return }
            let path = resolve(target)
            if type.hasSuffix("/worksheet") { parts.worksheets[id] = path }
            if type.hasSuffix("/chartsheet") || type.hasSuffix("/dialogsheet") || type.hasSuffix("/xlMacrosheet")
                || type.hasSuffix("/xlIntlMacrosheet") {
                parts.otherSheets.insert(id)
            }
            if type.hasSuffix("/sharedStrings") { parts.sharedStrings = path }
            if type.hasSuffix("/styles") { parts.styles = path }
        })
        return complete ? parts : nil
    }

    /// A relationship's target as a path in the zip: relative to xl/, or from the
    /// root when it starts with a slash, with "." and ".." worked out.
    static func resolve(_ target: String) -> String {
        var components: [Substring] = target.hasPrefix("/") ? [] : ["xl"]
        for component in target.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return components.joined(separator: "/")
    }
}
