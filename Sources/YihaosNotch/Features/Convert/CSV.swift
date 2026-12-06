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
