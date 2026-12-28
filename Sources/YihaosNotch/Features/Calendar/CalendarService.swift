import AppKit
import EventKit
import SwiftUI

struct CalendarItem: Identifiable, Equatable {
    let id: String
    /// Calendar's link to this occurrence (see `calendarURL`); nil for demo events.
    let calendarURL: URL?
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let location: String?
    let color: Color
    let meeting: MeetingLink?

    func isOngoing(at now: Date) -> Bool { !isAllDay && start <= now && end > now }
    func hasEnded(at now: Date) -> Bool { end <= now }

    /// Shows the event in Calendar. Only the Join button joins a call, so browsing the
    /// agenda can never drop the user into a meeting that has ended or is days away.
    @MainActor
    func openInCalendar() {
        if let calendarURL {
            NSWorkspace.shared.open(calendarURL)
        } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// Calendar's link to one event. Every occurrence of a repeating event shares its
    /// identifiers, and the identifier alone opens the series' first occurrence (a yearly
    /// event made in 2022 opened on its 2022 date), so a repeating event's link also names
    /// the occurrence by its start and uses the calendar item identifier, which is what
    /// Calendar pairs with a date. The start is in UTC for a timed event; an all-day date
    /// has no time zone, so it's the local wall-clock time, still written with a Z.
    /// One-off events keep the plain link.
    static func calendarURL(eventIdentifier: String?, calendarItemIdentifier: String,
                            start: Date, isAllDay: Bool, repeats: Bool,
                            timeZone: TimeZone = .current) -> URL? {
        if repeats, !calendarItemIdentifier.isEmpty,
           let item = calendarItemIdentifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = isAllDay ? timeZone : TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return URL(string: "ical://ekevent/\(formatter.string(from: start))/\(item)?method=show&options=more")
        }
        guard let eventIdentifier,
              let encoded = eventIdentifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        return URL(string: "ical://ekevent/\(encoded)?method=show&options=more")
    }
}

/// One of the user's calendars, as listed in Settings.
struct CalendarSource: Identifiable, Equatable {
    let id: String
    let title: String
    /// The account it belongs to ("iCloud", "Work", "Other"), and that account's
    /// identifier (two accounts can share a name).
    let account: String
    let accountID: String
    let color: Color
}

/// What CalendarService reads events from: EventKit's store, or a fake in tests (which
/// must never touch EventKit).
protocol EventStore: AnyObject {
    func reset()
    func calendars(for entityType: EKEntityType) -> [EKCalendar]
    func predicateForEvents(withStart startDate: Date, end endDate: Date, calendars: [EKCalendar]?) -> NSPredicate
    func events(matching predicate: NSPredicate) -> [EKEvent]
    func requestFullAccessToEvents(completion: @escaping @Sendable (Bool, (any Error)?) -> Void)
}

extension EKEventStore: EventStore {}

/// Loads events for a window of days around today (a week either side) and keeps
/// them current.
@MainActor
@Observable
final class CalendarService {
    enum Access { case notDetermined, granted, denied }

    static let daysBefore = 7
    static let daysAfter = 7

    private(set) var access: Access = .notDetermined
    /// Start-of-day dates from `daysBefore` days ago to `daysAfter` days ahead.
    private(set) var days: [Date] = []
    /// Advances on each minute boundary, so countdowns and "now" stay accurate.
    private(set) var now = Date()
    private var eventsByDay: [Date: [CalendarItem]] = [:]
    /// Every event calendar, for choosing which to show.
    private(set) var calendars: [CalendarSource] = []
    /// Calendars whose events are left out, by identifier.
    @ObservationIgnored var hiddenCalendars: Set<String> = [] {
        didSet { if hiddenCalendars != oldValue { refresh() } }
    }

    @ObservationIgnored private let store: EventStore
    @ObservationIgnored private let status: () -> Access
    /// The store has been read since access was last granted. A store made before
    /// access was granted (in System Settings, while the app runs) keeps returning
    /// nothing until it's reset.
    @ObservationIgnored private var storeHasAccess = false
    @ObservationIgnored private var minuteTimer: Timer?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var loadedDay: Date?
    /// Meeting-link detection runs NSDataDetector over long invite notes, so results are
    /// kept per event revision (identifier + last-modified date).
    @ObservationIgnored private var meetingCache: [String: MeetingLink?] = [:]
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?

    init(store: EventStore = EKEventStore(), status: @escaping () -> Access = CalendarService.liveStatus) {
        self.store = store
        self.status = status
    }

    var today: Date { Calendar.current.startOfDay(for: now) }

    /// All-day events first, then timed events by start time.
    func events(on day: Date) -> [CalendarItem] {
        eventsByDay[day] ?? []
    }

    /// The first event with a time on a later day, and that day; nil while today still has
    /// one that isn't over.
    var nextAfterToday: (day: Date, item: CalendarItem)? {
        Self.nextAfterToday(days: days.filter { $0 >= today }, now: now, events: events(on:))
    }

    /// `days` from today on.
    static func nextAfterToday(days: [Date], now: Date, events: (Date) -> [CalendarItem]) -> (day: Date, item: CalendarItem)? {
        guard let today = days.first,
              !events(today).contains(where: { !$0.isAllDay && !$0.hasEnded(at: now) }) else { return nil }
        for day in days.dropFirst() {
            // (Not one that only carries on into that day.)
            if let item = events(day).first(where: { !$0.isAllDay && $0.start >= day }) { return (day, item) }
        }
        return nil
    }

    /// `requestingAccess: false` leaves the permission prompt to the welcome screen, so
    /// a new user isn't asked before they know what the app is. Deliberately no
    /// default: every caller decides whether the user is looking (prompts at launch,
    /// often login, are what the welcome exists to avoid).
    func start(requestingAccess: Bool) {
        guard !started else { return }
        started = true
        updateAccess()

        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { self.scheduleRefresh() }
        }))
        // Midnight, a time-zone change and waking from sleep can all change "today".
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.refresh() }
            }))
        }
        // Timers don't count sleep, and a clock change moves the minute boundary: either
        // way the next tick would come late, and countdowns with it.
        let realign: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                self.tick()
                self.scheduleMinuteTick()
            }
        }
        observers.append((center, center.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main,
                                                      using: realign)))
        // Coming back from System Settings, where access may have been granted: Settings
        // shows it without the notch being opened first.
        observers.append((center, center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                     queue: .main) { _ in
            MainActor.assumeIsolated { self.noteOpened() }
        }))
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: realign)))
        scheduleMinuteTick()

        if access == .notDetermined, requestingAccess { requestAccess() } else { refresh() }
    }

    /// Called when the calendar is turned off in Settings.
    func stop() {
        guard started else { return }
        started = false
        minuteTimer?.invalidate()
        minuteTimer = nil
        pendingRefresh?.cancel()
        observers.forEach { $0.center.removeObserver($0.token) }
        observers.removeAll()
        eventsByDay = [:]
        calendars = []
        meetingCache = [:]
    }

    /// Development aid for `--demo`: shows made-up events instead of the user's, without
    /// touching EventKit. `start` is never called alongside it, so nothing replaces them.
    func showDemo(_ items: [CalendarItem]) {
        access = .granted
        now = .now
        let calendar = Calendar.current
        let today = self.today
        days = (-Self.daysBefore...Self.daysAfter).compactMap {
            calendar.date(byAdding: .day, value: $0, to: today).map(calendar.startOfDay(for:))
        }
        eventsByDay = Dictionary(grouping: items) { calendar.startOfDay(for: $0.start) }
            .mapValues { items in
                items.sorted { a, b in a.isAllDay != b.isAllDay ? a.isAllDay : a.start < b.start }
            }
    }

    func requestAccess() {
        store.requestFullAccessToEvents { _, _ in
            Task { @MainActor in self.refresh() }
        }
    }

    /// Cheap check when the notch opens: picks up access granted or revoked in System
    /// Settings, without re-reading events (store notifications keep those current).
    func noteOpened() {
        guard started else { return }
        let previous = access
        updateAccess()
        if access != previous { refresh() } else { now = .now }
    }

    /// The next timed event starting within `minutes`, or one that started in the
    /// last two.
    func imminentEvent(withinMinutes minutes: Int) -> CalendarItem? {
        Self.imminentEvent(withinMinutes: minutes, at: now, events: events(on:))
    }

    /// Looks through every day the reminder window touches, so at 23:59 a meeting at
    /// 00:00 is found in tomorrow's events. An event listed on two days counts once.
    nonisolated static func imminentEvent(withinMinutes minutes: Int, at now: Date,
                                          calendar: Calendar = .current,
                                          events: (Date) -> [CalendarItem]) -> CalendarItem? {
        let earliest = now.addingTimeInterval(-120)
        let latest = now.addingTimeInterval(Double(minutes) * 60)
        var days: [Date] = []
        var day = calendar.startOfDay(for: earliest)
        while day <= latest {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        var seen = Set<String>()
        return days.flatMap(events)
            .filter { item in
                guard !item.isAllDay, seen.insert(item.id).inserted else { return false }
                // A short one can be over within the two minutes.
                guard !item.hasEnded(at: now) else { return false }
                let untilStart = item.start.timeIntervalSince(now)
                return untilStart <= Double(minutes) * 60 && untilStart > -120
            }
            .min { $0.start < $1.start }
    }

    func refresh() {
        guard started else { return }
        updateAccess()
        now = .now
        let calendar = Calendar.current
        let today = self.today
        loadedDay = today

        // startOfDay on each step: where DST begins at midnight, "+1 day" can land at 01:00.
        let newDays = (-Self.daysBefore...Self.daysAfter).compactMap {
            calendar.date(byAdding: .day, value: $0, to: today).map(calendar.startOfDay(for:))
        }
        if newDays != days { days = newDays }
        if access != .granted { storeHasAccess = false }

        guard access == .granted, let rangeStart = newDays.first, let lastDay = newDays.last,
              let rangeEnd = calendar.date(byAdding: .day, value: 1, to: lastDay).map(calendar.startOfDay(for:))
        else {
            if !eventsByDay.isEmpty { eventsByDay = [:] }
            return
        }
        if !storeHasAccess {
            store.reset()
            storeHasAccess = true
        }

        let allCalendars = store.calendars(for: .event)
        let sources = allCalendars
            .map { CalendarSource(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "Other",
                                  accountID: $0.source?.sourceIdentifier ?? "", color: Color(nsColor: $0.color)) }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
        if sources != calendars { calendars = sources }
        let shown = allCalendars.filter { !hiddenCalendars.contains($0.calendarIdentifier) }

        var items: [CalendarItem] = []
        var seenMeetingKeys = Set<String>()
        // An empty list would mean "every calendar" to EventKit.
        let events = shown.isEmpty ? [] : store.events(matching: store.predicateForEvents(
            withStart: rangeStart, end: rangeEnd, calendars: shown))
        for event in events where event.status != .canceled && !Self.isDeclined(event) {
            items.append(item(from: event, seenMeetingKeys: &seenMeetingKeys))
        }
        let buckets = Self.byDay(items, from: rangeStart, to: rangeEnd, calendar: calendar)
        if buckets != eventsByDay { eventsByDay = buckets }
        meetingCache = meetingCache.filter { seenMeetingKeys.contains($0.key) }
    }

    /// Which day each event is listed under, all-day ones first. `start` and `end` are the
    /// beginnings of the first day and of the one after the last.
    nonisolated static func byDay(_ items: [CalendarItem], from start: Date, to end: Date,
                                  calendar: Calendar) -> [Date: [CalendarItem]] {
        var buckets: [Date: [CalendarItem]] = [:]
        for item in items {
            // Multi-day events appear on every day they touch.
            var day = max(calendar.startOfDay(for: item.start), start)
            repeat {
                buckets[day, default: []].append(item)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = calendar.startOfDay(for: next)
            } while day < item.end && day < end
        }
        for (day, items) in buckets {
            buckets[day] = items.sorted { a, b in
                if a.isAllDay != b.isAllDay { return a.isAllDay }
                return a.start < b.start
            }
        }
        return buckets
    }

    /// A calendar sync posts store changes in bursts; refetch once it settles.
    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
        NSWorkspace.shared.open(url)
    }

    // MARK: Private

    private func tick() {
        now = .now
        if today != loadedDay { refresh() }
    }

    /// Fires just after each minute boundary rather than on a free-running interval,
    /// so a "2 minutes before" countdown appears on time instead of up to 30 s late.
    private func scheduleMinuteTick() {
        minuteTimer?.invalidate()
        let nextMinute = (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60.2
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: nextMinute), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                self.tick()
                self.scheduleMinuteTick()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
    }

    private func updateAccess() {
        let current = status()
        if current != access { access = current }
    }

    nonisolated static func liveStatus() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    private static func isDeclined(_ event: EKEvent) -> Bool {
        event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
    }

    private func item(from event: EKEvent, seenMeetingKeys: inout Set<String>) -> CalendarItem {
        let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        let revision = event.lastModifiedDate?.timeIntervalSince1970 ?? 0
        // A detached occurrence (one edited on its own) can carry a different link from
        // its series, so it gets its own entry; ordinary occurrences share the series'.
        let occurrence = event.isDetached ? "-\(event.occurrenceDate?.timeIntervalSince1970 ?? 0)" : ""
        let meetingKey = "\(event.calendarItemIdentifier)-\(revision)\(occurrence)"
        seenMeetingKeys.insert(meetingKey)
        let meeting: MeetingLink?
        if let cached = meetingCache[meetingKey] {
            meeting = cached
        } else {
            meeting = MeetingLink.find(in: event)
            meetingCache[meetingKey] = meeting
        }
        return CalendarItem(
            // Recurring events share an identifier, so add the occurrence's start.
            id: "\(event.calendarItemIdentifier)-\(event.startDate.timeIntervalSince1970)",
            calendarURL: CalendarItem.calendarURL(
                eventIdentifier: event.eventIdentifier,
                calendarItemIdentifier: event.calendarItemIdentifier,
                start: event.startDate, isAllDay: event.isAllDay,
                repeats: event.hasRecurrenceRules || event.isDetached),
            title: event.title?.isEmpty == false ? event.title : "Untitled",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            location: location?.isEmpty == false ? location : nil,
            color: Color(nsColor: event.calendar.color),
            meeting: meeting
        )
    }
}
