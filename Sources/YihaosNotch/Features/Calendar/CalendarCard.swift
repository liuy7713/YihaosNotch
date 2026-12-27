import SwiftUI

/// A scrollable strip of days (a week either side of today) above the agenda for
/// the selected day. Selection resets to today each time the notch opens.
///
/// There's no title row: the panel header already shows today's date, and the strip
/// shows the selected day. When another day is selected, a slim line above the agenda
/// names it and offers a way back to today.
struct CalendarCard: View {
    @Environment(CalendarService.self) private var calendar
    @Environment(AppSettings.self) private var settings
    @Environment(NotchViewModel.self) private var model
    /// nil means today.
    @State private var selection: Date?
    /// Whether the agenda is taller than its space; only then is its bottom faded.
    @State private var agendaOverflows = false

    private var selectedDay: Date { selection ?? calendar.today }
    private var isTodaySelected: Bool { selectedDay == calendar.today }

    /// Shared left inset for everything in the column, so text and colour bars line up.
    static let inset: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch calendar.access {
            case .granted:
                DayStrip(days: calendar.days,
                         selection: Binding(get: { selectedDay }, set: { selection = $0 }),
                         today: calendar.today,
                         haptics: settings.hapticsEnabled,
                         dots: dotColors(for:))
                if !isTodaySelected {
                    otherDayLine
                        .transition(.opacity)
                }
                agenda
                    .id(selectedDay)
                    .transition(.opacity)
            case .notDetermined:
                prompt(message: "See your week here and join meetings in one click.",
                       button: "Connect Calendar") { calendar.requestAccess() }
            case .denied:
                prompt(message: "Calendar access is turned off for Yihao's Notch.",
                       button: "Open Privacy Settings") { calendar.openPrivacySettings() }
            }
        }
        .animation(.easeOut(duration: 0.18), value: selectedDay)
        .onAppear { follow(model.eventFocus) }
        .onChange(of: model.eventFocus) { _, focus in follow(focus) }
    }

    /// The day of the event the notch was clicked for, which near midnight is tomorrow.
    private func follow(_ focus: EventFocus?) {
        guard let focus else { return }
        selection = focus.day == calendar.today || !calendar.days.contains(focus.day) ? nil : focus.day
    }

    // MARK: Selected-day line

    private var otherDayLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title(for: selectedDay))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondary)
            Text(selectedDay.formatted(.dateTime.day().month(.abbreviated)))
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            Spacer(minLength: 4)
            Button { selection = nil } label: {
                HStack(spacing: 2) {
                    Text("Today")
                    Image(systemName: selectedDay > calendar.today ? "arrow.uturn.left" : "arrow.uturn.right")
                        .font(.system(size: 8, weight: .bold))
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.fillStrong))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Back to today")
        }
        .padding(.horizontal, Self.inset)
        .frame(height: 16)
    }

    private func title(for day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInTomorrow(day) { return "Tomorrow" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide))
    }

    /// One dot per calendar with events that day, up to three.
    private func dotColors(for day: Date) -> [Color] {
        var colors: [Color] = []
        for item in calendar.events(on: day) where !colors.contains(item.color) {
            colors.append(item.color)
            if colors.count == 3 { break }
        }
        return colors
    }

    // MARK: Agenda

    private var allCalendarsHidden: Bool {
        !calendar.calendars.isEmpty && calendar.calendars.allSatisfy { settings.hiddenCalendars.contains($0.id) }
    }

    @ViewBuilder
    private var agenda: some View {
        let items = calendar.events(on: selectedDay)
        let allDay = items.filter(\.isAllDay)
        let timed = items.filter { !$0.isAllDay }
        if items.isEmpty {
            Text(allCalendarsHidden ? "All calendars are hidden in Settings"
                 : isTodaySelected ? "Nothing on today" : "No events")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
                .padding(.leading, Self.inset)
                .padding(.top, 6)
            if let next = nextUp { nextLine(next).padding(.top, 4) }
            Spacer(minLength: 0)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        if !allDay.isEmpty {
                            AllDayLine(items: allDay)
                        }
                        ForEach(timed) { item in
                            EventRow(item: item, day: selectedDay, now: calendar.now, isToday: isTodaySelected,
                                     isFocused: model.eventFocus?.id == item.id)
                                .id(item.id)
                        }
                        if let next = nextUp { nextLine(next).padding(.top, 2).id(Self.nextID) }
                    }
                    .padding(.bottom, agendaOverflows ? 10 : 0)
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height > geometry.containerSize.height + 1
                } action: { _, overflows in
                    agendaOverflows = overflows
                }
                // When the list scrolls, fade the last row out rather than cutting it off
                // at the panel edge.
                .mask {
                    if agendaOverflows {
                        LinearGradient(stops: [.init(color: .black, location: 0),
                                               .init(color: .black, location: 0.84),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    } else {
                        Rectangle()
                    }
                }
                .onAppear {
                    if let focus = model.eventFocus, timed.contains(where: { $0.id == focus.id }) {
                        proxy.scrollTo(focus.id, anchor: .top)
                        return
                    }
                    if nextUp != nil {
                        proxy.scrollTo(Self.nextID, anchor: .bottom)
                        return
                    }
                    // Today opens at the next event rather than ones already over.
                    guard isTodaySelected,
                          let next = timed.first(where: { !$0.hasEnded(at: calendar.now) }),
                          next.id != timed.first?.id
                    else { return }
                    proxy.scrollTo(next.id, anchor: .top)
                }
            }
        }
    }

    private static let nextID = "next"

    /// With nothing left today: the next event after it.
    private var nextUp: (day: Date, item: CalendarItem)? {
        isTodaySelected ? calendar.nextAfterToday : nil
    }

    /// "Next: Tomorrow 09:30 · Team standup". A click goes to that day.
    private func nextLine(_ next: (day: Date, item: CalendarItem)) -> some View {
        let text = "Next: \(title(for: next.day)) \(next.item.start.formatted(date: .omitted, time: .shortened)) · \(next.item.title)"
        return Button { selection = next.day } label: {
            Text(text)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.inset)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 9)
        .help("\(text)\nShow that day")
        .accessibilityLabel(text)
    }

    private func prompt(message: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                Text(button)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Theme.fillStrong))
            }
            .buttonStyle(PressableStyle())
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 4)
    }
}

// MARK: - Day strip

/// Five days in view, and the selected day always sits in the centre slot. Scrolling
/// slides the days underneath it and selects whichever lands in the middle, like a
/// picker wheel. Tapping a day slides it to the centre.
private struct DayStrip: View {
    let days: [Date]
    @Binding var selection: Date
    let today: Date
    let haptics: Bool
    let dots: (Date) -> [Color]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let visibleDays = 5
    /// The day under the centre slot, as reported by (and used to drive) the scroll view.
    /// Starts nil and is set on appear: an initial value isn't applied to the first layout.
    @State private var centered: Date?
    /// Only scrolls the user makes may change the selection; position reports from the
    /// scroll view's own initial layout are ignored.
    @State private var userHasScrolled = false

    private var slide: Animation? { reduceMotion ? nil : .snappy(duration: 0.3) }

    var body: some View {
        GeometryReader { geo in
            let cellWidth = geo.size.width / CGFloat(Self.visibleDays)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    edgeSpace(cellWidth)
                    ForEach(days, id: \.self) { day in
                        Button {
                            selection = day
                        } label: {
                            DayCell(day: day, isSelected: day == selection, isToday: day == today,
                                    isPast: day < today, dots: dots(day))
                        }
                        .buttonStyle(PressableStyle())
                        .frame(width: cellWidth)
                        .id(day)
                        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                        .accessibilityAddTraits(day == selection ? .isSelected : [])
                    }
                    edgeSpace(cellWidth)
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $centered, anchor: .center)
            .onScrollPhaseChange { _, phase in
                // Trackpad scrolls go through .interacting; a mouse wheel may only show
                // up as .decelerating. Programmatic scrolls are .animating.
                if phase == .interacting || phase == .decelerating { userHasScrolled = true }
            }
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: 0.14),
                                       .init(color: .black, location: 0.86),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            )
        }
        .frame(height: 46)
        .onAppear { centered = selection }
        // The detent tick plays only for days reached by scrolling, like a picker wheel;
        // taps and arrows move the selection without it.
        .onChange(of: centered) { _, day in
            guard userHasScrolled, let day, day != selection else { return }
            selection = day
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        .onChange(of: selection) { _, day in
            guard centered != day else { return }
            withAnimation(slide) { centered = day }
        }
    }

    /// Two cells of empty space either side let the first and last day reach the centre,
    /// and as scroll targets they keep snapping on whole cells. Not `contentMargins`: on
    /// macOS, clicks inside a scroll view's content margins miss the days drawn there,
    /// so only the centre day could be clicked.
    private func edgeSpace(_ cellWidth: CGFloat) -> some View {
        Color.clear
            .frame(width: cellWidth * 2)
            .accessibilityHidden(true)
    }
}

private struct DayCell: View {
    let day: Date
    let isSelected: Bool
    let isToday: Bool
    let isPast: Bool
    let dots: [Color]

    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 3) {
            Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isToday ? Theme.today : Theme.tertiary)
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(numberColor)
                .frame(width: 25, height: 25)
                .background(Circle().fill(circleColor))
                // Today is otherwise marked by red alone.
                .overlay {
                    if withoutColor && isToday && !isSelected {
                        Circle().strokeBorder(Theme.today, lineWidth: 1.5)
                    }
                }
            HStack(spacing: 2.5) {
                ForEach(Array(dots.enumerated()), id: \.offset) { _, color in
                    Circle()
                        .fill(color)
                        .frame(width: 4, height: 4)
                }
            }
            .frame(height: 4)
            .opacity(isPast ? (contrast == .increased ? 0.75 : 0.5) : 1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var numberColor: Color {
        // Dark on both fills: white on the coral would be about 3:1.
        if isSelected { return .black }
        if isToday { return Theme.today }
        return isPast ? Theme.tertiary : Theme.primary
    }

    private var circleColor: Color {
        guard isSelected else { return .clear }
        return isToday ? Theme.today : Theme.primary
    }
}

// MARK: - All-day line

/// All-day events share one line above the timed ones, so a holiday or a birthday
/// never pushes the next meeting out of view. The tooltip lists them all.
private struct AllDayLine: View {
    let items: [CalendarItem]

    private var summary: String {
        guard let first = items.first?.title else { return "" }
        return items.count > 1 ? "\(first), +\(items.count - 1)" : first
    }

    var body: some View {
        Button { items.first?.openInCalendar() } label: {
            HStack(spacing: 8) {
                VStack(spacing: 1.5) {
                    ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { _, item in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(item.color)
                    }
                }
                .frame(width: 3, height: 14)
                Text("All day")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                Text(summary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, CalendarCard.inset)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 9)
        .help(items.map(\.title).joined(separator: "\n"))
        .accessibilityLabel("All day: " + items.map(\.title).joined(separator: ", "))
    }
}

// MARK: - Event row

private struct EventRow: View {
    let item: CalendarItem
    /// Start of the day this row is listed under (multi-day events appear on several).
    let day: Date
    let now: Date
    let isToday: Bool
    /// The one the closed notch was clicked for.
    var isFocused = false

    private var isOngoing: Bool { item.isOngoing(at: now) }
    private var hasEnded: Bool { item.hasEnded(at: now) }
    private var isPast: Bool { hasEnded && !item.isAllDay }
    private var minutesUntilStart: Int { Int((item.start.timeIntervalSince(now) / 60).rounded(.up)) }
    /// Also for tomorrow's first meeting, late in the evening.
    private var startsThisDay: Bool { item.start >= day }
    private var showsCountdown: Bool { startsThisDay && (1..<60).contains(minutesUntilStart) }
    @Environment(\.colorSchemeContrast) private var contrast

    /// The Join button becomes solid from 10 minutes before the start.
    private var joinIsUrgent: Bool {
        (isToday && isOngoing) || (startsThisDay && !hasEnded && (0...10).contains(minutesUntilStart))
    }

    /// A call can still be joined until the event ends.
    private var joinableMeeting: MeetingLink? { hasEnded ? nil : item.meeting }

    var body: some View {
        Button { item.openInCalendar() } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(item.color)
                    .frame(width: 3, height: 24)
                    .opacity(isPast ? (contrast == .increased ? 0.65 : 0.42) : 1)
                // Text stays in the theme's greys, never the calendar's colour (which
                // can be any shade, dark blue included): an ongoing event's time is
                // brighter, and a past event's is dimmed only as far as stays readable.
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isPast ? Theme.tertiary : Theme.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11, weight: isOngoing ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isOngoing ? Theme.primary : isPast ? Theme.tertiary : Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                // Room for the Join button, which sits over the row as a separate button.
                if joinableMeeting != nil {
                    Color.clear.frame(width: JoinButton.width, height: 1)
                }
            }
            .padding(.horizontal, CalendarCard.inset)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isFocused ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 9)
        .help(tooltip)
        .overlay(alignment: .trailing) {
            if let meeting = joinableMeeting {
                JoinButton(meeting: meeting, urgent: joinIsUrgent)
                    .padding(.trailing, CalendarCard.inset - JoinButton.slop)
            }
        }
    }

    private var subtitle: String {
        if item.isAllDay { return "All day" }
        let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        let endsThisDay = item.end <= nextDay
        let start = item.start.formatted(date: .omitted, time: .shortened)
        // An end on a later day names that day, so "09:00 – Wed 17:00" can't be read as
        // a slot within this day.
        let end = endsThisDay
            ? item.end.formatted(date: .omitted, time: .shortened)
            : item.end.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        var text: String
        if isToday && isOngoing {
            text = "Now · until \(end)"
        } else if !startsThisDay {
            text = endsThisDay ? "Until \(end)" : "Continues · until \(end)"
        } else if showsCountdown {
            text = "\(start) · in \(minutesUntilStart)m"
        } else {
            text = "\(start) – \(end)"
        }
        // Last, so it's what gets cut off when there isn't room: it matters most just before
        // the start and just after.
        if item.meeting == nil, let place { text += " · \(place)" }
        return text
    }

    /// Where it is, unless that's a link.
    private var place: String? {
        item.location.flatMap { $0.isEmpty || $0.contains("://") ? nil : $0 }
    }

    /// What may be cut off in the row, in full.
    private var tooltip: String {
        [item.title, place, "Open in Calendar"].compactMap(\.self).joined(separator: "\n")
    }
}

/// The only control that joins a call. Icon-only, so event titles keep the room; the
/// tooltip and VoiceOver name the service.
private struct JoinButton: View {
    let meeting: MeetingLink
    let urgent: Bool

    static let width: CGFloat = 28
    /// Extra clickable margin around the capsule, so a near miss still joins rather
    /// than opening Calendar.
    static let slop: CGFloat = 6

    var body: some View {
        Button { meeting.open() } label: {
            Image(systemName: "video.fill")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(urgent ? Color.black : Theme.primary)
                .frame(width: Self.width, height: 20)
                .background(Capsule().fill(urgent ? Theme.primary : Theme.fillStrong))
                .padding(.horizontal, Self.slop)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help("Join on \(meeting.provider.name)")
        .accessibilityLabel("Join on \(meeting.provider.name)")
    }
}
