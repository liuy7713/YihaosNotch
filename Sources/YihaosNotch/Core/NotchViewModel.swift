import SwiftUI

enum NotchState: Equatable {
    /// Looks like the hardware notch (or a live activity, if one is showing).
    case closed
    /// Pointer is resting on the notch; it swells slightly before opening.
    case arming
    case open
}

/// Small status shown on either side of the closed notch.
enum LiveActivity: Equatable {
    case music
    case charging(level: Int)
    case lowBattery(level: Int)
    case event(id: String, title: String, start: Date, color: Color)
    case volume(level: Float, muted: Bool)
    case brightness(level: Float)
    case headphones(name: String, symbol: String)
    case timer
    case timerDone
    /// Files converting while the panel is closed, 0–1.
    case converting(progress: Double)
    /// Converting ended: how many files were made, out of how many, and whether they aren't
    /// quite what was asked for (a video without its sound).
    case converted(count: Int, total: Int, needsLook: Bool = false)
    /// Files dropped on the notch, waiting to be converted.
    case holding(count: Int)
    /// Claude Code or Codex is waiting for the user, or done with something long.
    case agent(AgentAlert)
    /// Keep Awake's time ran out.
    case awakeEnded

    /// Stable identity for animations, ignoring the changing payload.
    var kind: String {
        switch self {
        case .music: "music"
        case .charging: "charging"
        case .lowBattery: "lowBattery"
        case .event(let id, _, let start, _): "event-\(id)-\(start.timeIntervalSince1970)"
        case .volume: "volume"
        case .brightness: "brightness"
        case .headphones(let name, _): "headphones-\(name)"
        case .timer: "timer"
        case .timerDone: "timerDone"
        case .converting: "converting"
        case .converted: "converted"
        case .holding: "holding"
        case .agent(let alert): "agent-\(alert.who)-\(alert.what)-\(alert.at)"
        case .awakeEnded: "awakeEnded"
        }
    }
}

/// The event a click on the closed notch was about, and the day it's listed under.
struct EventFocus: Equatable {
    let id: String
    let day: Date
}

/// Where a click on the closed notch goes: to what it was showing.
enum ClickTarget: Equatable {
    /// The usual cards, or whatever is being converted or has just been.
    case overview
    case agenda(EventFocus)
    case timer
    /// The held files, tucked away or not.
    case files
    case agents

    init(_ activity: LiveActivity?, calendar: Calendar = .current) {
        self = switch activity {
        case .event(let id, _, let start, _): .agenda(.init(id: id, day: calendar.startOfDay(for: start)))
        case .timer: .timer
        case .holding: .files
        case .agent: .agents
        default: .overview
        }
    }
}

@MainActor
@Observable
final class NotchViewModel {
    var state: NotchState = .closed
    /// The closed notch's measurements on the screen it's on.
    var geometry = NotchGeometry.hardware(CGSize(width: 185, height: 32))
    /// A file is being dragged, on a screen without a notch.
    var pull: DragPull?
    /// On a screen without a notch, a full-screen app is under it. Its toolbar or tabs are
    /// then where the menu bar was, so what goes on for long (music, a timer, a countdown)
    /// leaves only the lip there. What's brief shows as ever, and what needs the user shows
    /// for a moment (see `timePressing`).
    var overFullScreen = false
    /// What has had its moment over a full-screen app, by `kind`.
    private(set) var lapsed: Set<String> = []
    /// What had it with nobody touching the Mac: it has another once someone does.
    @ObservationIgnored private var missed: Set<String> = []
    @ObservationIgnored private var missedTask: Task<Void, Never>?
    /// What has had that one too. Someone who reads on without touching anything isn't told again.
    @ObservationIgnored private var repeated: Set<String> = []
    /// What's having it.
    @ObservationIgnored private var timing: String?
    @ObservationIgnored private var lapseTask: Task<Void, Never>?
    private static let pressingTime: Double = 8
    var showingCamera = false
    var showingTimer = false
    /// The coding agents' sessions, in the calendar's place.
    var showingAgents = false
    /// Opened by a click on an alert about several sessions, to choose one.
    var choosingAgent = false
    /// What the notch was clicked for is over files being held or converted, or a result.
    /// They're all still there underneath, and a button in the header goes back to them.
    var covering = false {
        didSet { if covering != oldValue { convert.isCovered = covering } }
    }
    /// The event the notch was clicked for, to bring into view.
    private(set) var eventFocus: EventFocus?

    /// The panel is opening on this.
    func prepare(for target: ClickTarget) {
        showCards()
        eventFocus = nil
        switch target {
        case .overview: break
        case .files: convert.tuck(false)
        case .timer: showingTimer = true
        case .agents: (showingAgents, choosingAgent) = (true, true)
        case .agenda(let event): eventFocus = event
        }
        covering = target != .overview && target != .files
    }

    /// Nothing in the calendar's place.
    func showCards() {
        (showingCamera, showingTimer, showingAgents, choosingAgent) = (false, false, false, false)
    }

    /// Something in the converter can be gone back to from the usual cards. (Held files have
    /// their own way.)
    var hidesConversion: Bool {
        showsCards && !convert.isHolding && convert.phase != .idle
    }

    /// Back to the files, their progress or their result.
    func uncover() {
        showCards()
        covering = false
    }

    /// Body size of the open panel (excluding the top flares).
    let openSize = CGSize(width: 640, height: 244)
    let openTopRadius: CGFloat = 14

    /// The open panel is glass rather than black.
    private(set) var usesGlass = false

    /// After the setting or the Accessibility display options change. The text's colours
    /// go first, so they're right by the time the views hear of it.
    func updateLook() {
        let glass = settings.panelLook.usesGlass(offered: PanelLook.offersGlass, needsSolid: PanelLook.needsSolid)
        Theme.onGlass = glass
        if glass != usesGlass { usesGlass = glass }
    }

    private(set) var transient: LiveActivity?
    @ObservationIgnored private var transientTask: Task<Void, Never>?
    /// A finished timer. Kept apart from `transient` so a volume or charger flash
    /// meanwhile doesn't wipe it; it shows again once the flash is over.
    private(set) var timerDone = false
    @ObservationIgnored private var timerDoneTask: Task<Void, Never>?
    @ObservationIgnored private(set) var awakeEndedTask: Task<Void, Never>?

    private let settings: AppSettings
    private let nowPlaying: NowPlayingService
    private let calendar: CalendarService
    private let timer: TimerService
    private let convert: ConvertService
    private let agents: AgentService

    init(settings: AppSettings, nowPlaying: NowPlayingService, calendar: CalendarService, timer: TimerService,
         convert: ConvertService, agents: AgentService) {
        self.settings = settings
        self.nowPlaying = nowPlaying
        self.calendar = calendar
        self.timer = timer
        self.convert = convert
        self.agents = agents
    }

    /// The highest-priority activity right now: brief events (power, volume,
    /// headphones, a finished timer), then a running timer, then music that's
    /// playing, then an imminent calendar event, then a paused timer, then files being held, then music
    /// paused in the last two minutes. A meeting that's about to start (or just has) jumps the queue,
    /// and so does a coding agent that can't go on without the user, or that's just done.
    var activity: LiveActivity? {
        // The flash after a drop follows what's held now, not what it was then.
        guard case .holding = transient else { return activity(over: transient) }
        return activity(over: holding > 0 ? .holding(count: holding) : nil)
    }

    private var holding: Int { convert.isHolding ? convert.files.count : 0 }

    private func activity(over transient: LiveActivity?) -> LiveActivity? {
        var event: LiveActivity?
        var eventIsStarting = false
        if settings.calendarEnabled, settings.eventReminderMinutes > 0,
           let item = calendar.imminentEvent(withinMinutes: settings.eventReminderMinutes) {
            event = .event(id: item.id, title: item.title, start: item.start, color: item.color)
            eventIsStarting = Self.startingWindow.contains(item.start.timeIntervalSince(calendar.now))
        }
        var converting: Double?
        if case .converting(_, let done, let total, let fraction) = convert.phase {
            converting = (Double(done) + min(max(fraction, 0), 1)) / Double(max(total, 1))
        }
        return Self.prioritise(transient: transient,
                               timerDone: timerDone,
                               converting: converting,
                               timerRunning: timer.isActive && !timer.isPaused,
                               timerPaused: timer.isPaused,
                               hasTrack: settings.showMusicActivity && nowPlaying.track != nil,
                               isPlaying: nowPlaying.isPlaying,
                               recentlyPlayed: nowPlaying.isRecentlyActive,
                               event: event,
                               eventIsStarting: eventIsStarting,
                               agent: agents.alert,
                               holding: holding,
                               onlyPressing: overFullScreen,
                               lapsed: lapsed)
    }

    /// Over a full-screen app, a finished timer, a meeting starting or an agent's alert goes
    /// back to the lip after a moment, touched or not: a film or a talk can go on for an hour
    /// without the mouse. Only its tab goes: the alert itself is as it was, and the open panel
    /// still says so. If nobody touched the Mac meanwhile, they may not have been there to see
    /// it, so it has one more moment when they do. Called whenever what shows may have changed.
    /// (`idle` and `wait` are for tests.)
    func timePressing(idle: @escaping @MainActor () -> TimeInterval = { SystemIdle.seconds },
                      wait: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        defer { agents.cover(coversAgents) }
        // The next timer's end is news again. (The others' kinds say which one it is.)
        let done = LiveActivity.timerDone.kind
        if !timerDone, lapsed.contains(done) {
            lapsed.remove(done)
            missed.remove(done)
            repeated.remove(done)
        }
        if !overFullScreen { forgetMoments() }
        if !missed.isEmpty, idle() < SystemIdle.present { showMissed() }
        // Also with a volume change over it, which mustn't make its moment longer.
        let up = overFullScreen ? activity(over: nil)?.kind : nil
        guard up != timing else { return }
        timing = up
        lapseTask?.cancel()
        guard let up else { return }
        lapseTask = Task { [weak self] in
            await wait(Self.pressingTime)
            guard !Task.isCancelled, let self else { return }
            timing = nil
            lapsed.insert(up)
            guard idle() >= Self.pressingTime, !repeated.contains(up) else { return }
            missed.insert(up)
            guard missedTask == nil else { return }
            missedTask = Task { [weak self] in
                repeat { await wait(SystemIdle.present) } while !Task.isCancelled && idle() >= SystemIdle.present
                if !Task.isCancelled { self?.showMissed() }
            }
        }
    }

    /// Something else is in the closed notch, where an agent's alert would be.
    private var coversAgents: Bool {
        guard state != .open, let activity else { return false }
        if case .agent = activity { return false }
        return true
    }

    /// Takes them out of `lapsed`, which has them timed again.
    private func showMissed() {
        missedTask?.cancel()
        missedTask = nil
        lapsed.subtract(missed)
        repeated.formUnion(missed)
        missed = []
    }

    private func forgetMoments() {
        missedTask?.cancel()
        missedTask = nil
        (missed, repeated) = ([], [])
        if !lapsed.isEmpty { lapsed = [] }
    }

    /// The user is back, from a locked or dark screen: what came up meanwhile has its moment now.
    func userReturned(idle: @escaping @MainActor () -> TimeInterval = { SystemIdle.seconds },
                      wait: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        guard overFullScreen else { return }
        forgetMoments()
        timing = nil
        lapseTask?.cancel()
        timePressing(idle: idle, wait: wait)
    }

    /// Seconds until the start during which a meeting takes the wings from a timer or
    /// music: from a minute before until two minutes after.
    static let startingWindow: ClosedRange<TimeInterval> = -120...60

    /// The priority rules on their own, so they can be checked without live services.
    static func prioritise(transient: LiveActivity?, timerDone: Bool = false, converting: Double? = nil,
                           timerRunning: Bool, timerPaused: Bool = false, hasTrack: Bool,
                           isPlaying: Bool, recentlyPlayed: Bool, event: LiveActivity?,
                           eventIsStarting: Bool = false, agent: AgentAlert? = nil,
                           holding: Int = 0, onlyPressing: Bool = false, lapsed: Set<String> = []) -> LiveActivity? {
        if let transient { return transient }
        if onlyPressing {
            // The rest can go on for hours, over a full-screen app's own controls.
            return [timerDone ? .timerDone : nil, eventIsStarting ? event : nil, agent.map { .agent($0) }]
                .compactMap { $0 }.first { !lapsed.contains($0.kind) }
        }
        if timerDone { return .timerDone }
        // Otherwise music played all day, or a focus timer, would hide the countdown at
        // exactly the moment it's for.
        if let event, eventIsStarting { return event }
        // Work has stopped until the user answers; it's gone once they've been to the app.
        // Done goes by itself, after a minute at most of the user being there.
        if let agent { return .agent(agent) }
        // Shows that a conversion carries on after the panel closed.
        if let converting { return .converting(progress: converting) }
        if timerRunning { return .timer }
        // A playing track keeps the wings; the event countdown waits until it pauses or stops.
        if hasTrack, isPlaying { return .music }
        if let event { return event }
        // Nothing's being counted, so one that's been forgotten hides none of the above.
        if timerPaused { return .timer }
        if holding > 0 { return .holding(count: holding) }
        // Paused music stays a while, so a quick pause doesn't make the wings flicker,
        // then goes: a paused track would otherwise cover menu-bar items beside the
        // notch indefinitely.
        if hasTrack, recentlyPlayed { return .music }
        return nil
    }

    /// A volume or brightness change being shown, for the open panel's header (closed,
    /// the wings show it).
    var levelChange: LiveActivity? {
        switch transient {
        case .volume, .brightness: transient
        default: nil
        }
    }

    /// True while Clean Keyboard's card covers the open panel; set by the app.
    @ObservationIgnored var cleanKeyboardShowing: () -> Bool = { false }

    /// The open panel shows the usual cards rather than the converter: nothing to
    /// convert, the files held are tucked away, or the camera, timer or list of agents'
    /// sessions (which counts as `showingTimer` here) opened over them
    /// or over a conversion that's running.
    static func showsCards(convertIdle: Bool, converting: Bool, showingCamera: Bool, showingTimer: Bool,
                           holding: Bool = false, tucked: Bool = false) -> Bool {
        convertIdle || (holding && tucked) || ((converting || holding) && (showingCamera || showingTimer))
    }

    var showsCards: Bool {
        // The last conversion, brought back from the tray.
        if convert.showingLast { return false }
        if covering, convert.phase != .hovering { return true }
        return Self.showsCards(convertIdle: convert.phase == .idle, converting: convert.isConverting,
                        showingCamera: showingCamera, showingTimer: showingTimer || showingAgents,
                        // While more files are over the panel, it's their drop target.
                        holding: convert.isHolding && convert.phase != .hovering, tucked: convert.tucked)
    }

    /// The timer's card is on screen: the panel is open, on the timer rather than the
    /// calendar or camera, and not covered by the converter or Clean Keyboard.
    static func timerCardVisible(open: Bool, showingCamera: Bool, showingTimer: Bool, showsCards: Bool,
                                 cleanKeyboard: Bool) -> Bool {
        open && showingTimer && !showingCamera && !cleanKeyboard && showsCards
    }

    var timerCardVisible: Bool {
        Self.timerCardVisible(open: state == .open, showingCamera: showingCamera, showingTimer: showingTimer,
                              showsCards: showsCards, cleanKeyboard: cleanKeyboardShowing())
    }

    /// The timer ended. Watched to the end in the open panel, it needs no "Done" in
    /// the closed notch afterwards; anywhere else (the panel on the calendar, say),
    /// it does.
    func timerFinished() {
        guard !timerCardVisible else { return }
        showTimerDone()
    }

    /// Shows a finished timer's "Done" until the user opens the notch, or for a minute of
    /// them being at the Mac: it doesn't run out while they're away. (`idle` and `wait` are
    /// for tests.)
    func showTimerDone(idle: @escaping @MainActor () -> TimeInterval = { SystemIdle.seconds },
                       wait: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        timerDone = true
        timerDoneTask?.cancel()
        timerDoneTask = Task { [weak self] in
            repeat {
                while idle() >= SystemIdle.present, !Task.isCancelled { await wait(SystemIdle.present) }
                guard !Task.isCancelled else { return }
                await wait(60)
                guard !Task.isCancelled else { return }
                // Nothing touched in all that minute: they had just left as it began.
            } while idle() >= 60
            self?.timerDone = false
        }
    }

    func acknowledgeTimerDone() {
        guard timerDone else { return }
        timerDoneTask?.cancel()
        timerDone = false
    }

    /// Shows an activity for a few seconds, then falls back to whatever is ongoing.
    func flash(_ activity: LiveActivity, seconds: Double = 3.5) {
        transient = activity
        transientTask?.cancel()
        transientTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.transient = nil
        }
    }

    /// Keep Awake's time ran out: a moment in the wings, unless the open panel shows it. If
    /// the low battery's moment is showing, as it can be when a MacBook wakes, that goes
    /// first (`wait` is for tests).
    func awakeEnded(afterLowBattery wait: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(3.6)) }) {
        awakeEndedTask?.cancel()
        awakeEndedTask = Task { [weak self] in
            if case .lowBattery = self?.transient { await wait() }
            guard !Task.isCancelled, let self, state != .open else { return }
            flash(.awakeEnded)
        }
    }

    /// Turned on again: "Off" is no longer so, whether it's showing or still to come.
    func awakeStarted() {
        awakeEndedTask?.cancel()
        guard case .awakeEnded = transient else { return }
        transientTask?.cancel()
        transient = nil
    }

    // MARK: Geometry

    /// Width of each side wing: 40 normally, a little more for the timer's "mm:ss", and
    /// just enough for a headphone name (both wings match, so the notch stays centred).
    var wingWidth: CGFloat {
        switch activity {
        case .headphones(let name, _):
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let textWidth = (name as NSString).size(withAttributes: [.font: font]).width
            return min(max(textWidth.rounded(.up) + 16, 40), 110)
        case .timer, .converting, .converted:
            return 48
        case .charging:
            return CompactActivityView.chargingWingWidth
        case .agent(let alert):
            return CompactActivityView.agentWingWidth(alert)
        default:
            return 40
        }
    }

    /// What the closed notch shows: a file being dragged comes before anything else.
    var showing: NotchGeometry.Showing {
        if geometry.isDrawn, let pull { return .drag(pull) }
        guard let activity else { return .nothing }
        return .activity(wing: wingWidth, tab: geometry.isDrawn ? tabWidth(activity) : 0)
    }

    /// Body size of the black shape while closed.
    var closedSize: CGSize { geometry.closedSize(showing) }

    /// Only the lip is there: no notch in the screen, and nothing to show.
    var isLip: Bool { geometry.isDrawn && state != .open && showing == .nothing }

    /// Body size of the black shape for the current state.
    var shapeSize: CGSize {
        switch state {
        case .open: openSize
        case .arming: geometry.armedSize(showing)
        case .closed: closedSize
        }
    }

    var topRadius: CGFloat {
        state == .open ? openTopRadius : geometry.radii(showing, armed: state == .arming).top
    }

    var bottomRadius: CGFloat {
        state == .open ? 26 : geometry.radii(showing, armed: state == .arming).bottom
    }

    /// Without a notch between them, both sides of an activity fit in one tab, each only
    /// as wide as it needs.
    private func tabWidth(_ activity: LiveActivity) -> CGFloat {
        CompactActivityView.tabWidth(activity, timerLabel: timer.pomodoro?.name)
    }
}
