import Foundation
import SwiftUI
import Testing
@testable import YihaosNotch

/// Which days an event is listed under: across midnight, over several days, in other time
/// zones, and where the clocks change. Made-up events; nothing reads a calendar.
struct CalendarDayTests {
    private struct Diary {
        let calendar: Calendar

        init(_ zone: String = "Europe/London") {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            self.calendar = calendar
        }

        /// "2026-03-29 01:30" here.
        func at(_ text: String) -> Date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.date(from: text)!
        }

        func day(_ text: String) -> Date { calendar.startOfDay(for: at(text + " 12:00")) }

        func item(_ title: String, _ start: Date, _ end: Date, allDay: Bool = false) -> CalendarItem {
            CalendarItem(id: title, calendarURL: nil, title: title, start: start, end: end, isAllDay: allDay,
                         location: nil, color: .blue, meeting: nil)
        }

        /// The titles listed on each day of the month, with `from` and `to` (not listed itself).
        func listed(_ items: [CalendarItem], from: String, to: String) -> [String: [String]] {
            var days: [String: [String]] = [:]
            for (day, items) in CalendarService.byDay(items, from: day(from), to: day(to), calendar: calendar) {
                #expect(day == calendar.startOfDay(for: day))
                let parts = calendar.dateComponents([.month, .day], from: day)
                days["\(parts.month!)-\(parts.day!)"] = items.map(\.title)
            }
            return days
        }
    }

    @Test func allDayFirstThenByStart() {
        let diary = Diary()
        let items = [diary.item("Late", diary.at("2026-06-10 15:00"), diary.at("2026-06-10 16:00")),
                     diary.item("Early", diary.at("2026-06-10 09:00"), diary.at("2026-06-10 10:00")),
                     diary.item("Holiday", diary.day("2026-06-10"), diary.at("2026-06-10 23:59"), allDay: true)]
        #expect(diary.listed(items, from: "2026-06-08", to: "2026-06-15") == ["6-10": ["Holiday", "Early", "Late"]])
    }

    /// Ending as the day does isn't being on the next one.
    @Test func overMidnightIsOnBothDays() {
        let diary = Diary()
        let party = diary.item("Party", diary.at("2026-06-10 22:00"), diary.at("2026-06-11 01:00"))
        let film = diary.item("Film", diary.at("2026-06-10 22:00"), diary.at("2026-06-11 00:00"))
        #expect(diary.listed([party], from: "2026-06-08", to: "2026-06-15") == ["6-10": ["Party"], "6-11": ["Party"]])
        #expect(diary.listed([film], from: "2026-06-08", to: "2026-06-15") == ["6-10": ["Film"]])
    }

    /// A reminder with no length, at midnight too.
    @Test func noLengthAtAllIsOnItsDay() {
        let diary = Diary()
        let midnight = diary.at("2026-06-10 00:00")
        #expect(diary.listed([diary.item("Now", midnight, midnight)], from: "2026-06-08", to: "2026-06-15") == ["6-10": ["Now"]])
    }

    /// Only the days that are shown, for one that began before or ends after them.
    @Test func aLongOneIsOnEveryDayShown() {
        let diary = Diary()
        let trip = diary.item("Trip", diary.at("2026-06-01 09:00"), diary.at("2026-06-30 18:00"))
        #expect(diary.listed([trip], from: "2026-06-08", to: "2026-06-11")
            == ["6-8": ["Trip"], "6-9": ["Trip"], "6-10": ["Trip"]])
    }

    /// Calendar gives an all-day event as ending a second before midnight, or at it.
    @Test(arguments: ["2026-06-11 23:59", "2026-06-12 00:00"])
    func allDayOverTwoDays(_ end: String) {
        let diary = Diary()
        let away = diary.item("Away", diary.day("2026-06-10"), diary.at(end), allDay: true)
        #expect(diary.listed([away], from: "2026-06-08", to: "2026-06-15") == ["6-10": ["Away"], "6-11": ["Away"]])
    }

    /// The same moment is another day elsewhere.
    @Test func theDayIsTheOneHere() {
        let london = Diary(), tokyo = Diary("Asia/Tokyo"), angeles = Diary("America/Los_Angeles")
        let call = london.item("Call", london.at("2026-06-10 20:00"), london.at("2026-06-10 21:00"))
        #expect(london.listed([call], from: "2026-06-08", to: "2026-06-15") == ["6-10": ["Call"]])
        #expect(tokyo.listed([call], from: "2026-06-08", to: "2026-06-15") == ["6-11": ["Call"]])
        let early = london.item("Early", london.at("2026-06-10 05:00"), london.at("2026-06-10 06:00"))
        #expect(angeles.listed([early], from: "2026-06-08", to: "2026-06-15") == ["6-9": ["Early"]])
    }

    /// Days of 23 and 25 hours, and one that begins at 1:00 (Cairo's clocks change at
    /// midnight): each day once, and each its own beginning.
    @Test(arguments: [("Europe/London", "2026-03-28", "2026-03-29", "2026-03-30"),
                      ("Europe/London", "2026-10-24", "2026-10-25", "2026-10-26"),
                      ("Africa/Cairo", "2026-04-23", "2026-04-24", "2026-04-25")])
    func whereTheClocksChange(_ zone: String, _ before: String, _ on: String, _ after: String) {
        let diary = Diary(zone)
        func key(_ day: String) -> String {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            return "\(parts[1])-\(parts[2])"
        }
        let long = diary.item("Long", diary.at(before + " 22:00"), diary.at(after + " 02:00"))
        let next = diary.item("Next", diary.at(after + " 09:00"), diary.at(after + " 10:00"))
        let year = String(on.prefix(4))
        #expect(diary.listed([next, long], from: year + "-01-01", to: year + "-12-31")
            == [key(before): ["Long"], key(on): ["Long"], key(after): ["Long", "Next"]])
    }
}
