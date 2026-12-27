import Foundation

/// The text in a workbook: its shared strings, and each sheet's cells.
extension XLSX {
    /// The workbook's text, by index. Phonetic guides (Japanese furigana) are skipped.
    static func sharedStrings(_ data: Data, limit: Int, name: String) throws -> [String] {
        var strings: [String] = []
        var current = ""
        var inText = false
        var inPhonetic = false
        var overLimit = false
        let complete = XMLWalker.walk(data, start: { element, _ in
            switch element {
            case "si": current = ""
            case "t": inText = true
            case "rPh": inPhonetic = true
            default: break
            }
            return !overLimit
        }, end: { element in
            switch element {
            case "si":
                strings.append(unescape(current))
                if strings.count > limit { overLimit = true }
            case "t": inText = false
            case "rPh": inPhonetic = false
            default: break
            }
        }, text: { text in
            if inText, !inPhonetic { current += text }
        })
        try Task.checkCancellation()
        if overLimit { throw ConvertError.tooLarge(name) }
        if !complete { throw ConvertError.unreadable(name) }
        return strings
    }

    /// Excel writes characters XML can't hold, such as a carriage return, as _x000D_
    /// (and a literal "_x" as _x005F_x).
    static func unescape(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        let regex = /_x([0-9A-Fa-f]{4})_/
        return text.replacing(regex) { match in
            guard let value = UInt32(match.1, radix: 16), let scalar = Unicode.Scalar(value) else {
                return String(match.0)
            }
            return String(Character(scalar))
        }
    }

    /// The cells of one sheet, row by row from A1, as text. `strings` is nil when the
    /// workbook has no shared strings. `blankFormulas` counts the formulas without a result.
    static func cellRows(_ data: Data, strings: [String]?, styles: [Int: NumberStyle], date1904: Bool,
                         budget: Int, name: String, blankFormulas: inout Int) throws -> [[String]] {
        let maxRows = 1_048_576
        let maxColumns = 16_384
        var rows: [[String]] = []
        var cells = 0
        var overBudget = false
        /// A cell refers to a shared string that isn't there.
        var missingString = false
        var rowIndex = -1
        var columnIndex = -1
        var type = "n"
        var style = 0
        var value = ""
        var inValue = false
        var inPhonetic = false
        var hasFormula = false, hasValue = false, blank = 0

        let complete = XMLWalker.walk(data, start: { element, attributes in
            switch element {
            case "row":
                if let number = attributes["r"].flatMap(Int.init) {
                    rowIndex = (1...maxRows).contains(number) ? number - 1 : maxRows
                } else {
                    rowIndex = min(rowIndex + 1, maxRows)
                }
                columnIndex = -1
            case "c":
                let reference = attributes["r"].flatMap(cell)
                columnIndex = reference?.column ?? min(columnIndex + 1, maxColumns)
                if let row = reference?.row { rowIndex = row }
                type = attributes["t"] ?? "n"
                style = attributes["s"].flatMap(Int.init) ?? 0
                value = ""
                (hasFormula, hasValue) = (false, false)
            // One that comes to nothing (="") does have a value: an empty one.
            case "v", "t": (inValue, hasValue) = (true, true)
            case "f": hasFormula = true
            case "rPh": inPhonetic = true
            default: break
            }
            return !overBudget && !missingString
        }, end: { element in
            switch element {
            case "v", "t": inValue = false
            case "rPh": inPhonetic = false
            case "c":
                if hasFormula, !hasValue { blank += 1 }
                guard !overBudget, (0..<maxRows).contains(rowIndex), (0..<maxColumns).contains(columnIndex) else {
                    return
                }
                guard let text = display(value, type: type, style: styles[style], date1904: date1904,
                                         strings: strings)
                else {
                    missingString = true
                    return
                }
                guard !text.isEmpty else { return }
                let newRows = max(0, rowIndex + 1 - rows.count)
                let newCells = max(0, columnIndex + 1 - (rowIndex < rows.count ? rows[rowIndex].count : 0))
                cells += newRows + newCells
                if cells > budget {
                    overBudget = true
                    return
                }
                if newRows > 0 { rows += Array(repeating: [], count: newRows) }
                if newCells > 0 { rows[rowIndex] += Array(repeating: "", count: newCells) }
                rows[rowIndex][columnIndex] = text
            default: break
            }
        }, text: { text in
            if inValue, !inPhonetic { value += text }
        })
        try Task.checkCancellation()
        if overBudget { throw ConvertError.tooLarge(name) }
        // Broken part-way, or text that isn't there: the cells read so far aren't the
        // sheet, and a blank in its place would look like real data.
        if !complete || missingString { throw ConvertError.unreadable(name) }
        blankFormulas += blank
        return rows
    }

    /// "B12" → column 1, row 11 (both from zero). The row is nil when it's missing or
    /// out of range.
    static func cell(_ reference: String) -> (column: Int, row: Int?)? {
        var column = 0
        var letters = 0
        var digits = Substring()
        for (offset, scalar) in reference.unicodeScalars.enumerated() {
            let value = scalar.value
            if value >= 65 && value <= 90 {
                column = column * 26 + Int(value - 64)
                letters += 1
                if letters > 3 { return nil }
            } else {
                digits = reference.dropFirst(offset)
                break
            }
        }
        guard letters > 0 else { return nil }
        let row = Int(digits).flatMap { (1...1_048_576).contains($0) ? $0 - 1 : nil }
        return (column - 1, row)
    }

    /// "B12" → 1.
    static func column(_ reference: String) -> Int? {
        cell(reference)?.column
    }

    /// A cell's value as text; nil when it refers to a shared string that isn't there
    /// (no table, or an index past its end). A shared-string cell with no value at all
    /// is blank.
    static func display(_ value: String, type: String, style: NumberStyle?, date1904: Bool,
                        strings: [String]?) -> String? {
        switch type {
        case "s":
            let reference = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if reference.isEmpty { return "" }
            guard let strings, let index = Int(reference), strings.indices.contains(index) else { return nil }
            return strings[index]
        case "b":
            return value == "1" ? "TRUE" : value == "0" ? "FALSE" : value
        case "str", "inlineStr":
            return unescape(value)
        case "e", "d":
            return value
        default:
            guard let number = Double(value.trimmingCharacters(in: .whitespaces)), number.isFinite else { return value }
            if let style, let text = dateTime(number, style: style, date1904: date1904) { return text }
            return format(number)
        }
    }
}
