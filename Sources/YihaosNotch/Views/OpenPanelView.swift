import SwiftUI

/// The expanded notch: a header row either side of the hardware notch, then Now
/// Playing on the left and Calendar (or the camera mirror, or the timer) on the right.
struct OpenPanelView: View {
    @Environment(NotchViewModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(BatteryService.self) private var battery
    @Environment(CalendarService.self) private var calendar
    @Environment(TimerService.self) private var timer
    @Environment(UpdateService.self) private var updates
    @Environment(ConvertService.self) private var convert
    @Environment(CleanKeyboardSession.self) private var cleaner
    @Environment(AgentService.self) private var agents
    @Environment(AgentSessionsService.self) private var agentSessions
    @Environment(KeepAwakeService.self) private var keepAwake
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum RightMode { case camera, timer, agents, calendar, clock }

    private var rightMode: RightMode {
        if model.showingCamera { return .camera }
        if model.showingTimer { return .timer }
        if showsAgents { return .agents }
        return settings.calendarEnabled ? .calendar : .clock
    }

    /// The list goes with its last session, and its button with it.
    private var showsAgents: Bool {
        model.showingAgents && (!agentSessions.sessions.isEmpty || (model.choosingAgent && !agents.requests.isEmpty))
    }

    /// The list of sessions, unless it was opened to choose one and doesn't have them all
    /// (or is off): then what the hooks say. Decided once it's been read, so that rows don't
    /// change places under the pointer.
    private enum AgentList { case sessions, requests, reading }
    /// The list of sessions lacked one, so it isn't gone back to while choosing.
    @State private var staysOnRequests = false
    private var agentList: AgentList {
        guard model.choosingAgent, !agents.requests.isEmpty else { return .sessions }
        guard agentSessions.isOn, !staysOnRequests else { return .requests }
        guard agentSessions.hasRead else { return .reading }
        return AgentRequest.areAll(agents.requests, in: agentSessions.sessions, leads: AgentSessionsService.leads)
            ? .sessions : .requests
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if cleaner.phase.isShowing {
                    CleanKeyboardPanel()
                        .padding(.horizontal, 22)
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                        .transition(.contentSwap(reduceMotion: reduceMotion))
                } else if showsCards {
                    cards.transition(.contentSwap(reduceMotion: reduceMotion))
                } else {
                    ConvertPanel()
                        .padding(.horizontal, 22)
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                        .transition(.contentSwap(reduceMotion: reduceMotion))
                }
            }
            .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: showsCards)
            .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: cleaner.phase.isShowing)
        }
        // Files dragged in take over from the camera or timer.
        .onChange(of: convert.phase.step) { before, phase in
            // Files dragged in, or a result arriving, take over from the camera or
            // timer, so closing the result goes back to the usual cards.
            // (What a finished conversion couldn't convert being held again isn't news: the
            // camera or timer may be what closed its result.)
            // Nor does a result take the place of what the notch was clicked for: it waits.
            if phase == .hovering {
                model.uncover()
            } else if phase != .idle, !model.covering, !convert.isConverting, !(before == .finished && phase == .choosing) {
                model.showCards()
            }
            // Files dropped make way past a Clean Keyboard card (not a running session).
            if phase != .idle { cleaner.dismiss() }
        }
        // The list closes with its last session, rather than keep the converter out of sight
        // with nothing to show for it, or come back unasked with the next one.
        .onChange(of: agentSessions.sessions.isEmpty) { _, isEmpty in
            if isEmpty, !model.choosingAgent { model.showingAgents = false }
        }
        .onChange(of: agentList) { _, list in
            if list == .requests { staysOnRequests = true }
        }
        .onChange(of: model.choosingAgent) { staysOnRequests = false }
        .onChange(of: agents.requests.isEmpty) { _, isEmpty in
            if isEmpty, model.choosingAgent { (model.showingAgents, model.choosingAgent) = (false, false) }
        }
        // Files dragged onto the open panel (see also NotchGesturePanel for the closed notch).
        // Not during Clean Keyboard, when the converting panel is out of sight.
        .onDrop(of: cleaner.phase.holdsPanel ? [] : [.fileURL], delegate: ConvertDropDelegate(convert: convert))
    }

    /// The usual cards, unless files are held or being converted (see `NotchViewModel`).
    private var showsCards: Bool { model.showsCards }

    /// Now Playing on the left, and the calendar, camera or timer on the right.
    private var cards: some View {
            HStack(alignment: .top, spacing: 18) {
                // 300 + 37 (gap and divider) leaves 259 for the calendar: five 52 pt days,
                // and room for event titles beside the Join button.
                NowPlayingCard()
                    .frame(width: 300)
                    // In the gap under the scrubber, so nothing moves to make room.
                    .overlay(alignment: .bottomLeading) { CodexUsageRow() }
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1)
                    .padding(.vertical, 6)
                // Both the outgoing and incoming views share the space during a swap.
                ZStack(alignment: .topLeading) {
                    rightColumn
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: rightMode)
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 20)
    }

    // Nothing may be drawn in the middle of a MacBook's: the hardware notch covers it.
    private var header: some View {
        HStack(spacing: 0) {
            TimelineView(.everyMinute) { context in
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    // The date gives way to the clock (and a running timer): longest
                    // form that fits, down to nothing. Room varies with the language
                    // and with the notch's width on this Mac and display setting.
                    // So does it to an agent that's waiting or done.
                    if let alert = agents.alert {
                        AgentButton(alert: alert)
                            .transition(.opacity)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            ForEach(Self.dateStyles.indices, id: \.self) { index in
                                Text(context.date.formatted(Self.dateStyles[index]))
                            }
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .lineLimit(1)
                        .foregroundStyle(Theme.secondary)
                    }
                    ClockButton(now: context.date)
                        .fixedSize()
                        .layoutPriority(1)
                        .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
                        .allowsHitTesting(!cleaner.phase.holdsPanel)
                        .disabled(cleaner.phase.holdsPanel)
                }
                .font(.system(size: 12, weight: .semibold))
                .animation(.easeOut(duration: 0.2), value: agents.alert)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Color.clear.frame(width: model.geometry.gap + 16)

            // What comes and goes, or changes width, is on the side of the notch, so the camera
            // and the gear are always where they were. The battery's readings give way first.
            HStack(spacing: 2) {
                if battery.hasBattery {
                    batteryIndicator
                        .padding(.trailing, 4)
                }
                if model.hidesConversion {
                    conversionButton
                } else if convert.isHolding || (convert.last != nil && !convert.isConverting) {
                    trayButton
                }
                if !agentSessions.sessions.isEmpty { agentCounter }
                keepAwakeButton
                HeaderIconButton(systemName: "web.camera.fill", label: "Camera mirror", active: model.showingCamera) {
                    convert.makeWay()
                    cleaner.dismiss()
                    model.showingCamera.toggle()
                    model.showingTimer = false
                    model.showingAgents = false
                }
                .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
                .allowsHitTesting(!cleaner.phase.holdsPanel)
                .disabled(cleaner.phase.holdsPanel)
                HeaderIconButton(systemName: "gearshape.fill",
                                 label: updates.available == nil ? "Settings" : "Settings: an update is available",
                                 badge: updates.available != nil) {
                    SettingsWindowController.shared.show()
                }
                // A home for Clean Keyboard and Quit that adds nothing to the panel.
                .contextMenu {
                    Button("Settings…") { SettingsWindowController.shared.show() }
                    Divider()
                    Button("Clean Keyboard") { cleaner.request() }
                    Divider()
                    Button("Quit Yihao's Notch") { NSApp.terminate(nil) }
                }
                .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
                .allowsHitTesting(!cleaner.phase.holdsPanel)
                .disabled(cleaner.phase.holdsPanel)
            }
            // A volume or brightness change takes this side of the header for a moment,
            // as it takes the wings when the notch is closed. The icons stay laid out
            // underneath, so nothing shifts and the battery keeps its readings.
            .opacity(model.levelChange == nil ? 1 : 0)
            .allowsHitTesting(model.levelChange == nil)
            .overlay(alignment: .trailing) {
                if let change = model.levelChange {
                    LevelChangeView(change: change)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.levelChange == nil)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 22)
        .frame(height: model.geometry.height)
    }

    /// Shows or hides the coding agents' sessions. Only there while there are any.
    private var agentCounter: some View {
        AgentCounter(active: showsAgents && !model.showingCamera && !model.showingTimer && showsCards) {
            let show = !(showsAgents && !model.showingCamera && !model.showingTimer && showsCards)
            convert.makeWay()
            cleaner.dismiss()
            model.showCards()
            model.showingAgents = show
        }
        .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
        .allowsHitTesting(!cleaner.phase.holdsPanel)
        .disabled(cleaner.phase.holdsPanel)
        .transition(.opacity)
    }

    /// A cup: empty while the Mac may sleep, full while it's kept awake. A click turns it on
    /// until the next one; the times are in its menu.
    private var keepAwakeButton: some View {
        let state = !keepAwake.isOn ? "off" : keepAwake.until.map { "on until \($0.shortTime)" } ?? "on"
        return HeaderIconButton(systemName: keepAwake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer",
                                label: "Keep awake: \(state)", hint: "Right-click for 1, 2 or 5 hours", lit: keepAwake.isOn) {
            keepAwake.toggle()
        }
        .contextMenu {
            awakeChoice("Until I Turn It Off", hours: nil)
            Divider()
            ForEach(KeepAwakeService.choices, id: \.self) { hours in
                awakeChoice(hours == 1 ? "For 1 Hour" : "For \(hours) Hours", hours: hours)
            }
        }
        .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
        .allowsHitTesting(!cleaner.phase.holdsPanel)
        .disabled(cleaner.phase.holdsPanel)
    }

    /// Ticked when it's what's on. Choosing it again starts the time afresh.
    private func awakeChoice(_ title: String, hours: Int?) -> some View {
        let isChosen = if case .on(let chosen, _) = keepAwake.phase { chosen == hours } else { false }
        return Toggle(title, isOn: Binding(get: { isChosen }, set: { _ in keepAwake.turnOn(hours: hours) }))
    }

    /// Goes between the files being held, or the last conversion, and the usual cards. Only
    /// there while there is one.
    private var trayButton: some View {
        let count = convert.files.count
        let files = count == 1 ? "1 file" : "\(count) files"
        let holding = convert.isHolding
        return HeaderIconButton(systemName: holding ? "tray.full.fill" : "tray.fill",
                                label: !holding ? (convert.showingLast ? "Hide the last conversion" : "Last conversion")
                                    : showsCards ? "Show the \(files) held here" : "Keep the \(files) for later",
                                active: holding ? !showsCards : convert.showingLast,
                                // Something happened to them that needs an OK.
                                badge: showsCards && convert.news.needsOK) {
            cleaner.dismiss()
            let show = showsCards
            model.uncover()
            if holding {
                convert.showLast(false)
                convert.tuck(!show)
            } else {
                convert.showLast(!convert.showingLast)
            }
        }
        .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
        .allowsHitTesting(!cleaner.phase.holdsPanel)
        .disabled(cleaner.phase.holdsPanel)
        .transition(.opacity)
    }

    /// Back to a conversion, or its result, from what's over it.
    private var conversionButton: some View {
        HeaderIconButton(systemName: convert.isConverting ? "arrow.triangle.2.circlepath" : "tray.full.fill",
                         label: convert.isConverting ? "Show the conversion" : "Show the finished conversion",
                         badge: !convert.isConverting) {
            cleaner.dismiss()
            model.uncover()
        }
        .opacity(cleaner.phase.holdsPanel ? 0.35 : 1)
        .allowsHitTesting(!cleaner.phase.holdsPanel)
        .disabled(cleaner.phase.holdsPanel)
        .transition(.opacity)
    }

    private static let dateStyles: [Date.FormatStyle] = [
        .dateTime.weekday(.wide).day().month(.abbreviated),
        .dateTime.weekday(.abbreviated).day().month(.abbreviated),
        .dateTime.day().month(.abbreviated),
    ]

    /// Gives up the power coming in, then the percentage, when the buttons beside it leave
    /// no room, and all of it beside a wide notch with every button there.
    private var batteryIndicator: some View {
        ViewThatFits(in: .horizontal) {
            batteryReadings(power: true, level: true)
            batteryReadings(power: false, level: true)
            batteryReadings(power: false, level: false)
            Color.clear.frame(width: 0, height: 0)
        }
        .help(powerDescription)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(battery.level)%. \(powerDescription)")
        .onAppear { battery.beginLiveReadings() }
        .onDisappear { battery.endLiveReadings() }
    }

    private func batteryReadings(power: Bool, level: Bool) -> some View {
        HStack(spacing: 5) {
            if battery.isPluggedIn {
                let status = CompactActivityView.chargeStatus(battery.powerState)
                HStack(spacing: 3) {
                    Image(systemName: status.symbol)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(status.color)
                    // Live power coming in; the charger's rating until that's known.
                    if power, let watts = battery.inputWatts.map({ Int($0.rounded()) }) ?? battery.adapterWatts {
                        Text("\(watts) W")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.tertiary)
                            .contentTransition(.numericText())
                    }
                }
                .animation(.easeOut(duration: 0.25), value: battery.inputWatts.map { Int($0.rounded()) })
            }
            if level {
                Text("\(battery.level)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            BatteryGlyph(level: battery.level, charging: battery.isCharging)
        }
        .fixedSize()
    }

    /// The full story for the tooltip, e.g. "Charging at 42 W from a 65 W charger".
    private var powerDescription: String {
        let input = battery.inputWatts.map { "\(Int($0.rounded())) W" }
        let charger = battery.adapterWatts.map { "\($0) W charger" }
        switch battery.powerState {
        case .battery:
            return "On battery"
        case .charging:
            return (input.map { "Charging at \($0)" } ?? "Charging") + (charger.map { " from a \($0)" } ?? "")
        case .charged:
            return "Fully charged" + (charger.map { ", on a \($0)" } ?? "")
        case .pluggedIn:
            return "Plugged in, not charging" + (charger.map { ", on a \($0)" } ?? "")
        }
    }

    @ViewBuilder
    private var rightColumn: some View {
        let swap = AnyTransition.contentSwap(reduceMotion: reduceMotion)
        switch rightMode {
        case .camera: CameraMirrorView().transition(swap)
        case .timer: TimerPanel().transition(swap)
        case .agents:
            switch agentList {
            case .sessions: AgentSessionList().transition(swap)
            case .requests: AgentRequestList().transition(swap)
            case .reading: Color.clear
            }
        case .calendar: CalendarCard().transition(swap)
        case .clock: ClockView().transition(swap)
        }
    }
}

/// "Codex 41% · resets 18:00 · week 12%", when it's turned on and known.
private struct CodexUsageRow: View {
    @Environment(CodexUsageService.self) private var codex

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let usage = codex.usage?.current(at: context.date), let words = usage.words(time: \.shortTime) {
                HStack(spacing: 4) {
                    Text("Codex \(words.used)").foregroundStyle(Theme.secondary)
                    Text("· \(words.rest)").foregroundStyle(Theme.tertiary)
                }
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .help("As Codex last noted on this Mac, at \(usage.noted.shortTime) on \(usage.noted.formatted(.dateTime.day().month())). Use elsewhere since then isn't counted.")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Codex: \(words.used) used, \(words.rest)")
                .transition(.opacity)
            }
        }
    }
}

/// Shown in place of the calendar when it's turned off.
private struct ClockView: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 2) {
                Text(context.date.shortTime)
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.primary)
                Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

/// The header clock, which doubles as the way into the timer, so the timer needs no
/// button of its own. Hovering reveals a timer glyph to say what it does; while a
/// timer runs, its countdown sits beside the time.
private struct ClockButton: View {
    let now: Date

    @Environment(NotchViewModel.self) private var model
    @Environment(TimerService.self) private var timer
    @Environment(ConvertService.self) private var convert
    @Environment(CleanKeyboardSession.self) private var cleaner
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button {
            convert.makeWay()
            cleaner.dismiss()
            model.showingTimer.toggle()
            model.showingCamera = false
            model.showingAgents = false
        } label: {
            HStack(spacing: 6) {
                Text(now.shortTime)
                    .foregroundStyle(Theme.primary)
                if timer.isActive {
                    let isPaused = timer.isPaused
                    TimelineView(.animation(minimumInterval: 1, paused: isPaused)) { _ in
                        HStack(spacing: 3) {
                            Image(systemName: "timer")
                                .font(.system(size: 10, weight: .bold))
                            Text(timer.remaining().compactCountdownText)
                        }
                        .foregroundStyle(Theme.secondary)
                    }
                } else if hovering || model.showingTimer {
                    Image(systemName: "timer")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(model.showingTimer ? Theme.fillStrong : hovering ? Theme.fill : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.2), value: model.showingTimer)
        .animation(.easeOut(duration: 0.2), value: timer.isActive)
        .help("Timer")
        .accessibilityLabel(timer.isActive ? "Timer running" : "Timer")
    }
}

/// Which agent is waiting or done and in which project, in the header; a click goes to it.
private struct AgentButton: View {
    let alert: AgentAlert

    @Environment(AgentService.self) private var agents
    @Environment(NotchViewModel.self) private var model
    @Environment(ConvertService.self) private var convert
    @Environment(CleanKeyboardSession.self) private var cleaner

    /// To the one there is, or shows (and hides) which to choose from.
    private func go() {
        guard alert.count > 1 else {
            _ = agents.openOnly()
            return
        }
        let show = !(model.showingAgents && model.showsCards)
        convert.makeWay()
        cleaner.dismiss()
        model.showCards()
        (model.showingAgents, model.choosingAgent) = (show, show)
    }

    var body: some View {
        Button(action: go) {
            HStack(spacing: 5) {
                AgentMark(alert: alert)
                Text(alert.who).foregroundStyle(Theme.primary)
                    .fixedSize()
                // In full, or cut short with enough left to tell which it is, or (beside a
                // running timer) not at all.
                ViewThatFits(in: .horizontal) {
                    place
                    place.frame(minWidth: 44, idealWidth: 44, maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 11)
        // Lines the dot up with where the date starts.
        .padding(.leading, -6)
        .help("\(alert.who): \(alert.what.lowercased()) in \(alert.place). \(alert.count > 1 ? "Click to choose one." : "Click to go there.")")
        .accessibilityLabel("\(alert.who): \(alert.what.lowercased()) in \(alert.place)")
    }

    private var place: some View {
        Text(alert.place)
            .foregroundStyle(Theme.secondary)
            .truncationMode(.tail)
    }
}

/// The header's volume or brightness indicator: the wings' symbol and a longer bar.
private struct LevelChangeView: View {
    let change: LiveActivity

    var body: some View {
        HStack(spacing: 8) {
            switch change {
            case .volume(let level, let muted):
                Image(systemName: CompactActivityView.speakerSymbol(level: level, muted: muted))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18)
                LevelBar(level: muted ? 0 : level, width: 120)
            case .brightness(let level):
                Image(systemName: level < 0.5 ? "sun.min.fill" : "sun.max.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18)
                LevelBar(level: level, width: 120)
            default:
                EmptyView()
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.primary)
    }
}
