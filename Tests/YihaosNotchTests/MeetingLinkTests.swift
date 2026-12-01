import Foundation
import Testing
@testable import YihaosNotch

/// Invites can come from anyone, so Join must only ever appear for real meeting links,
/// and only ever open https.
struct MeetingLinkTests {
    @Test func findsAZoomLink() throws {
        let link = try #require(MeetingLink.find(in: "Join at https://acme.zoom.us/j/123?pwd=abc please"))
        #expect(link.provider == .zoom)
        #expect(link.url.absoluteString == "https://acme.zoom.us/j/123?pwd=abc")
    }

    @Test(arguments: [
        "https://evilzoom.us/j/123",
        "https://zoom.us.evil.com/j/123",
        "https://teams.microsoft.com.evil.com/l/meetup-join/x",
        "https://meet.google.com.evil.com/abc-defg-hij",
    ])
    func ignoresLookAlikeDomains(_ text: String) {
        #expect(MeetingLink.find(in: text) == nil)
    }

    @Test func rebuildsAsHttpsWithoutCredentials() throws {
        let link = try #require(MeetingLink.find(in: "http://user:secret@zoom.us/j/1"))
        #expect(link.url.absoluteString == "https://zoom.us/j/1")
    }

    @Test(arguments: ["zoommtg://zoom.us/join?confno=1", "file:///zoom.us/j/1", "smb://zoom.us/j/1"])
    func ignoresNonWebSchemes(_ text: String) {
        #expect(MeetingLink.find(in: text) == nil)
    }

    @Test func unwrapsOutlookSafeLinks() throws {
        let wrapped = "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fl%2Fmeetup-join%2Fabc&data=x"
        let link = try #require(MeetingLink.find(in: wrapped))
        #expect(link.provider == .teams)
        #expect(link.url.host == "teams.microsoft.com")
    }

    @Test func unwrapsGoogleRedirects() throws {
        let link = try #require(MeetingLink.find(in: "https://www.google.com/url?q=https://meet.google.com/abc-defg-hij&sa=D"))
        #expect(link.provider == .meet)
    }

    @Test func webexMeetingsButNotItsHelpPages() {
        #expect(MeetingLink.find(in: "https://acme.webex.com/meet/jane")?.provider == .webex)
        #expect(MeetingLink.find(in: "https://help.webex.com/en-us/article/abc") == nil)
    }

    @Test func aBareMeetHostIsNotAMeeting() {
        #expect(MeetingLink.find(in: "https://meet.google.com/") == nil)
    }

    @Test func zoomOpensInItsAppWithOnlyTheJoinParameters() throws {
        let link = MeetingLink(provider: .zoom, url: try #require(URL(string: "https://acme.zoom.us/j/123?pwd=abc&evil=1&tk=t")))
        #expect(link.zoomAppURL?.absoluteString == "zoommtg://acme.zoom.us/join?action=join&confno=123&pwd=abc&tk=t")
    }

    @Test func zoomPersonalLinksStayInTheBrowser() throws {
        let link = MeetingLink(provider: .zoom, url: try #require(URL(string: "https://acme.zoom.us/my/jane")))
        #expect(link.zoomAppURL == nil)
    }

    @Test func teamsOpensInItsApp() throws {
        let link = MeetingLink(provider: .teams, url: try #require(URL(string: "https://teams.microsoft.com/l/meetup-join/19%3ameeting/0?context=x")))
        #expect(link.teamsAppURL?.absoluteString == "msteams:/l/meetup-join/19%3ameeting/0?context=x")
    }
}

/// The meeting reminder looks across midnight.
struct ImminentEventTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    private static func item(_ id: String, start: Date, minutes: Int = 30, allDay: Bool = false) -> CalendarItem {
        CalendarItem(id: id, eventIdentifier: nil, title: id, start: start,
                     end: start.addingTimeInterval(Double(minutes) * 60), isAllDay: allDay,
                     location: nil, color: .red, meeting: nil)
    }

    /// Events bucketed by start of day, as CalendarService keeps them.
    private static func find(_ items: [CalendarItem], at now: Date, within minutes: Int = 5) -> CalendarItem? {
        let buckets = Dictionary(grouping: items) { calendar.startOfDay(for: $0.start) }
        return CalendarService.imminentEvent(withinMinutes: minutes, at: now, calendar: calendar) { buckets[$0] ?? [] }
    }

    @Test func seesAMidnightMeetingBeforeMidnight() {
        let midnight = Self.item("standup", start: Self.date(2, 0, 0))
        #expect(Self.find([midnight], at: Self.date(1, 23, 59))?.id == "standup")
    }

    @Test func stillSeesItJustAfterMidnight() {
        let late = Self.item("late", start: Self.date(1, 23, 59, 30))
        #expect(Self.find([late], at: Self.date(2, 0, 1))?.id == "late")
    }

    @Test func ignoresAllDayEventsAndOnesTooFarAhead() {
        let allDay = Self.item("holiday", start: Self.date(2, 0, 0), minutes: 24 * 60, allDay: true)
        let later = Self.item("later", start: Self.date(2, 0, 10))
        #expect(Self.find([allDay, later], at: Self.date(1, 23, 59)) == nil)
    }

    /// A timed event spanning midnight is listed on both days.
    @Test func countsAnEventOnTwoDaysOnce() {
        let overnight = Self.item("overnight", start: Self.date(1, 23, 58), minutes: 120)
        let buckets = [Self.calendar.startOfDay(for: Self.date(1, 12, 0)): [overnight],
                       Self.calendar.startOfDay(for: Self.date(2, 12, 0)): [overnight]]
        var asked = 0
        let found = CalendarService.imminentEvent(withinMinutes: 5, at: Self.date(1, 23, 59), calendar: Self.calendar) {
            asked += 1
            return buckets[$0] ?? []
        }
        #expect(found?.id == "overnight")
        #expect(asked == 2)
    }

    @Test func picksTheEarliest() {
        let first = Self.item("first", start: Self.date(1, 23, 59, 50))
        let second = Self.item("second", start: Self.date(2, 0, 2))
        #expect(Self.find([second, first], at: Self.date(1, 23, 59))?.id == "first")
    }
}
