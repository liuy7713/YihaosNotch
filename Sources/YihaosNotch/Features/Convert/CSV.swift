import Foundation

/// CSV as spreadsheets read it: written from rows of text, read back from what
/// Numbers exports, and tidied to match.
enum CSV {
    /// A sheet's name as a file name: no slashes or colons, not hidden.
    static func fileName(_ sheet: String) -> String {
        var name = sheet.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }
        return name.trimmingCharacters(in: .whitespaces).isEmpty ? "Sheet" : name
    }

    /// RFC 4180: commas, quotes around fields that need them, CRLF line ends. Every
    /// row is as wide as the widest, as spreadsheets expect.
    static func text(_ rows: [[String]]) -> String {
        let width = rows.map(\.count).max() ?? 0
        var result = ""
        for row in rows {
            var fields = row.map(field)
            if fields.count < width { fields += Array(repeating: "", count: width - fields.count) }
            result += fields.joined(separator: ",")
            result += "\r\n"
        }
        return result
    }

    /// Checked scalar by scalar: Swift counts CR LF as one Character, which equals
    /// neither "\r" nor "\n", so a Windows line break would slip through unquoted.
    static func field(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
            || value.first == " " || value.last == " "
        else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Numbers pads each row to the table's width, empty columns and rows included.
    /// Those trailing ones go; the rest is written as UTF-8 with a byte-order mark,
    /// as Excel needs to read accents and Asian text right.
    static func tidied(_ data: Data) -> Data {
        var read = String(decoding: data, as: UTF8.self)
        if read.hasPrefix("\u{FEFF}") { read.removeFirst() }
        var table = Self.rows(read)
        while let last = table.last, last.allSatisfy(\.isEmpty) { table.removeLast() }
        let width = table.map { ($0.lastIndex { !$0.isEmpty } ?? -1) + 1 }.max() ?? 0
        table = table.map { Array($0.prefix(width)) }
        return Data([0xEF, 0xBB, 0xBF]) + Data(Self.text(table).utf8)
    }

    /// A CSV as a spreadsheet app is given it.
    struct File {
        /// In UTF-8 without a byte-order mark, whatever it's stored as (Excel on Windows saves it in
        /// the country's old encoding); as it is if that can't be told.
        let text: Data
        /// In place of the file; nil where that's right as it is. Excel needs the mark, or it reads
        /// accented and Asian text as gibberish. Numbers knows UTF-8 without.
        let forExcel: Data?, forNumbers: Data?

        init(_ file: URL) throws {
            let data = try Data(contentsOf: file), mark = Data([0xEF, 0xBB, 0xBF])
            if data.starts(with: mark) {
                (text, forExcel, forNumbers) = (data.dropFirst(mark.count), nil, nil)
            } else if String(data: data, encoding: .utf8) != nil, !data.contains(0) {
                (text, forExcel, forNumbers) = (data, mark + data, nil)
            } else if let read = try? Data(TextDecoding.text(from: data, named: file.lastPathComponent,
                                                             saved: TextDecoding.savedEncoding(of: file)).utf8) {
                (text, forExcel, forNumbers) = (read, mark + read, read)
            } else {
                (text, forExcel, forNumbers) = (data, nil, nil)
            }
        }
    }

    /// Whether a field is all digits and begins with 0, or has more than the 15 digits that
    /// spreadsheets keep: phone and account numbers, which they take for amounts. `text` is UTF-8.
    static func hasNumbersThatChange(_ text: Data) -> Bool {
        text.withUnsafeBytes { bytes in
            var digits = 0, isNumber = true, beginsWithZero = false
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    if digits == 0 { beginsWithZero = byte == UInt8(ascii: "0") }
                    digits += 1
                // Between fields, or around one.
                case UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\""), 0x09, 0x0A, 0x0D:
                    if isNumber, digits > 15 || (beginsWithZero && digits > 1) { return true }
                    (digits, isNumber, beginsWithZero) = (0, true, false)
                default: isNumber = false
                }
            }
            return isNumber && (digits > 15 || (beginsWithZero && digits > 1))
        }
    }

    /// RFC 4180: fields split by commas, rows by line ends; quoted fields may hold
    /// commas, line ends and doubled quotes.
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            if quoted {
                if scalar == "\"" {
                    if next == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(scalar)
                }
            } else if scalar == "\"", field.isEmpty {
                quoted = true
            } else if scalar == "," {
                row.append(String(field))
                field = String.UnicodeScalarView()
            } else if scalar == "\r" || scalar == "\n" {
                if scalar == "\r", next == "\n" { index += 1 }
                row.append(String(field))
                rows.append(row)
                row = []
                field = String.UnicodeScalarView()
            } else {
                field.append(scalar)
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(String(field))
            rows.append(row)
        }
        return rows
    }
}
