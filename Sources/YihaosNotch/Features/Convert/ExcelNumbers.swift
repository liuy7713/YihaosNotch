import Foundation

/// Numbers as Excel shows them: which styles are dates, times and durations, and
/// serial dates as text.
extension XLSX {
    /// How a number formatted with a style is shown.
    enum NumberStyle: Equatable {
        /// A date, with its time if it has one.
        case date
        /// A time of day: the date part is left out.
        case time
        /// A duration such as [h]:mm, shown as total hours: 30:00:00.
        case elapsed
    }

    /// Which cell styles (by index) show dates and times; nil if the styles aren't
    /// well-formed XML.
    static func numberStyles(_ data: Data) -> [Int: NumberStyle]? {
        var custom: [Int: String] = [:]
        var formats: [Int] = []
        var inCellFormats = false
        // Differential formats (<dxfs>, for conditional formatting) have numFmts of
        // their own, which may reuse an id: only the workbook's list counts.
        var inNumberFormats = false
        let complete = XMLWalker.walk(data, start: { element, attributes in
            switch element {
            case "numFmts": inNumberFormats = true
            case "numFmt" where inNumberFormats:
                if let id = attributes["numFmtId"].flatMap(Int.init), let code = attributes["formatCode"] {
                    custom[id] = code
                }
            case "cellXfs": inCellFormats = true
            case "xf" where inCellFormats:
                formats.append(attributes["numFmtId"].flatMap(Int.init) ?? 0)
            default: break
            }
            return true
        }, end: { element in
            if element == "cellXfs" { inCellFormats = false }
            if element == "numFmts" { inNumberFormats = false }
        })
        guard complete else { return nil }
        var result: [Int: NumberStyle] = [:]
        for (index, id) in formats.enumerated() {
            if let style = numberStyle(id: id, code: custom[id]) { result[index] = style }
        }
        return result
    }

    /// Excel's built-in date and time formats, or what a custom one shows: a date if it
    /// has a day, month or year, a time if it has only hours, minutes or seconds, a
    /// duration with [h], [mm] or [ss]. Quoted text, [colour] and [$-locale] codes,
    /// escaped characters and padding (_x, *x) don't count.
    static func numberStyle(id: Int, code: String?) -> NumberStyle? {
        switch id {
        case 14...17, 22, 27...36, 50...58: return .date
        case 18...21, 45, 47: return .time
        case 46: return .elapsed
        default: break
        }
        guard let code else { return nil }
        // The first section is the one for positive numbers.
        let section = code
            .replacingOccurrences(of: #""[^"]*""#, with: "", options: .regularExpression)
            .split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let lowered = section.lowercased()
        // [h], [mm], [ss]: a colour such as [Magenta] or [Red] isn't one.
        if lowered.range(of: #"\[(h+|m+|s+)\]"#, options: .regularExpression) != nil { return .elapsed }
        let stripped = lowered
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[\\_*]."#, with: "", options: .regularExpression)
        if stripped.contains(where: { $0 == "y" || $0 == "d" }) { return .date }
        if stripped.contains(where: { $0 == "h" || $0 == "s" }) { return .time }
        // m alone is a month (mmm, mmmm).
        if stripped.contains("m") { return .date }
        return nil
    }

    /// Whole numbers exactly (up to 2^53), others to 15 significant digits as Excel
    /// keeps them.
    static func format(_ number: Double) -> String {
        if number == 0 { return "0" }
        if number.rounded() == number, abs(number) < 9_007_199_254_740_992 { return String(Int64(number)) }
        return String(format: "%.15g", number)
    }

    static func dateTime(_ serial: Double, style: NumberStyle, date1904: Bool) -> String? {
        switch style {
        case .date: return date(serial, date1904: date1904)
        case .time: return serial >= 0 ? clock(Int(((serial - serial.rounded(.down)) * 86_400).rounded()) % 86_400) : nil
        case .elapsed:
            guard abs(serial) < 1e9 else { return nil }
            let seconds = Int((abs(serial) * 86_400).rounded())
            return (serial < 0 ? "-" : "") + String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
    }

    private static func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    /// A serial date as 2026-11-17, 2026-11-17 14:30:00, or 14:30:00 for a time alone.
    static func date(_ serial: Double, date1904: Bool) -> String? {
        guard serial >= 0, serial < 2_958_466 else { return nil }   // up to 9999-12-31
        var days = Int(serial.rounded(.down))
        var seconds = Int(((serial - Double(days)) * 86_400).rounded())
        if seconds >= 86_400 {
            days += 1
            seconds = 0
        }
        // Excel counts a 29 February 1900 that never was; dates before it are a day off.
        if !date1904, days < 60 { days += 1 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let epoch = date1904 ? DateComponents(year: 1904, month: 1, day: 1) : DateComponents(year: 1899, month: 12, day: 30)
        guard let start = calendar.date(from: epoch),
              let day = calendar.date(byAdding: .day, value: days, to: start)
        else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        let time = clock(seconds)
        if serial < 1, !date1904 { return time }
        let date = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return seconds == 0 ? date : "\(date) \(time)"
    }
}
