import Foundation
import Testing
@testable import YihaosNotch

/// Clicking an event opens that occurrence in Calendar, not the first in its series.
struct CalendarLinkTests {
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0,
                             in zone: TimeZone = tokyo) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static func link(start: Date, allDay: Bool = false, repeats: Bool) -> String? {
        CalendarItem.calendarURL(eventIdentifier: "CAL-1:EVENT-1", calendarItemIdentifier: "ITEM-1",
                                 start: start, isAllDay: allDay, repeats: repeats,
                                 timeZone: tokyo)?.absoluteString
    }

    /// The same link as before this change (the colon escaped, as it always was).
    @Test func aOneOffEventKeepsThePlainLink() {
        #expect(Self.link(start: Self.date(2026, 12, 18, 10), repeats: false)
                == "ical://ekevent/CAL-1%3AEVENT-1?method=show&options=more")
    }

    @Test func aRepeatingEventNamesTheOccurrenceInUTC() {
        // 10:00 in Tokyo is 01:00 UTC.
        #expect(Self.link(start: Self.date(2026, 12, 18, 10), repeats: true)
                == "ical://ekevent/20261218T010000Z/ITEM-1?method=show&options=more")
    }

    @Test func aRepeatingAllDayEventNamesItsLocalDate() {
        // Midnight in Tokyo is the previous day in UTC; Calendar wants the date as shown.
        #expect(Self.link(start: Self.date(2026, 12, 18), allDay: true, repeats: true)
                == "ical://ekevent/20261218T000000Z/ITEM-1?method=show&options=more")
    }

    @Test func noIdentifierMeansNoLink() {
        #expect(CalendarItem.calendarURL(eventIdentifier: nil, calendarItemIdentifier: "",
                                         start: .now, isAllDay: false, repeats: true) == nil)
    }
}
