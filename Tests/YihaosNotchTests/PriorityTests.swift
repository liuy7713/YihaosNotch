import SwiftUI
import Testing
@testable import YihaosNotch

/// What the closed notch shows when several things want it at once.
@MainActor
struct PriorityTests {
    let event = LiveActivity.event(id: "e", title: "Standup", start: Date(timeIntervalSince1970: 0), color: .blue)

    func pick(transient: LiveActivity? = nil, done: Bool = false, converting: Double? = nil, timer: Bool = false, paused: Bool = false,
              track: Bool = false, playing: Bool = false, recent: Bool = false, event: LiveActivity? = nil,
              starting: Bool = false, agent: AgentAlert? = nil, holding: Int = 0,
              onlyPressing: Bool = false, lapsed: Set<String> = []) -> LiveActivity? {
        NotchViewModel.prioritise(transient: transient, timerDone: done, converting: converting,
                                  timerRunning: timer, timerPaused: paused, hasTrack: track,
                                  isPlaying: playing, recentlyPlayed: recent, event: event,
                                  eventIsStarting: starting, agent: agent, holding: holding,
                                  onlyPressing: onlyPressing, lapsed: lapsed)
    }

    @Test func aFlashBeatsEverything() {
        let volume = LiveActivity.volume(level: 0.5, muted: false)
        #expect(pick(transient: volume, converting: 0.4, timer: true, track: true, playing: true, recent: true,
                     event: event, starting: true, holding: 2) == volume)
    }

    @Test func convertingShowsOverATimerAndMusicButNotAStartingMeeting() {
        #expect(pick(converting: 0.4, timer: true, track: true, playing: true) == .converting(progress: 0.4))
        #expect(pick(converting: 0.4, event: event, starting: true) == event)
    }

    @Test func aRunningTimerBeatsMusicAndEvents() {
        #expect(pick(timer: true, track: true, playing: true, event: event) == .timer)
    }

    @Test func playingMusicBeatsAnEvent() {
        #expect(pick(track: true, playing: true, recent: true, event: event) == .music)
    }

    @Test func anEventBeatsRecentlyPausedMusic() {
        #expect(pick(track: true, recent: true, event: event) == event)
    }

    @Test func pausedMusicStaysForAWhileThenGoes() {
        #expect(pick(track: true, recent: true) == .music)
        #expect(pick(track: true, recent: false) == nil)
    }

    @Test func aMeetingStartingTakesOverFromATimerAndMusic() {
        #expect(pick(timer: true, track: true, playing: true, event: event, starting: true) == event)
    }

    @Test(arguments: [(61.0, false), (60, true), (0, true), (-120, true), (-121, false)])
    func theStartingWindow(_ secondsUntilStart: TimeInterval, _ inside: Bool) {
        #expect(NotchViewModel.startingWindow.contains(secondsUntilStart) == inside)
    }

    @Test func aFinishedTimerWaitsOutAFlashAndBeatsTheRest() {
        let volume = LiveActivity.volume(level: 0.5, muted: false)
        #expect(pick(transient: volume, done: true) == volume)
        #expect(pick(done: true, track: true, playing: true, event: event, starting: true) == .timerDone)
    }

    @Test func heldFilesShowWhenNothingElseIsGoingOn() {
        #expect(pick(holding: 2) == .holding(count: 2))
        // Over music paused a moment ago, under everything that's happening.
        #expect(pick(track: true, recent: true, holding: 2) == .holding(count: 2))
        #expect(pick(track: true, playing: true, holding: 2) == .music)
        #expect(pick(timer: true, holding: 2) == .timer)
        #expect(pick(event: event, holding: 2) == event)
    }

    @Test func aWaitingAgentShowsOverWhatCarriesOnWithoutTheUser() throws {
        let alert = try #require(AgentAlert([AgentWait(agent: .claude, cwd: "/work/app", at: 0)]))
        #expect(pick(converting: 0.4, timer: true, track: true, playing: true, event: event, agent: alert, holding: 2)
            == .agent(alert))
        // A meeting starting, a finished timer and a flash go first.
        #expect(pick(event: event, starting: true, agent: alert) == event)
        #expect(pick(done: true, agent: alert) == .timerDone)
        let volume = LiveActivity.volume(level: 0.5, muted: false)
        #expect(pick(transient: volume, agent: alert) == volume)
    }

    /// Without a notch, a full-screen app's toolbar or tabs are under the tab.
    @Test func overAFullScreenAppOnlyWhatIsBriefOrNeedsTheUserShows() throws {
        #expect(pick(converting: 0.4, onlyPressing: true) == nil)
        #expect(pick(timer: true, onlyPressing: true) == nil)
        #expect(pick(track: true, playing: true, recent: true, onlyPressing: true) == nil)
        #expect(pick(event: event, onlyPressing: true) == nil)
        #expect(pick(holding: 2, onlyPressing: true) == nil)
        #expect(pick(paused: true, onlyPressing: true) == nil)

        let volume = LiveActivity.volume(level: 0.5, muted: false)
        #expect(pick(transient: volume, track: true, playing: true, onlyPressing: true) == volume)
        #expect(pick(done: true, onlyPressing: true) == .timerDone)
        #expect(pick(timer: true, event: event, starting: true, onlyPressing: true) == event)
        let alert = try #require(AgentAlert([AgentWait(agent: .claude, cwd: "/work/app", at: 0)]))
        #expect(pick(timer: true, agent: alert, onlyPressing: true) == .agent(alert))
        let finished = try #require(AgentAlert([AgentWait(agent: .claude, cwd: "/work/app", at: 0)], areDone: true))
        #expect(pick(agent: finished, onlyPressing: true) == .agent(finished))
        // What the user has just done, for a second or three.
        for flash in [LiveActivity.headphones(name: "AirPods Pro", symbol: "airpodspro"), .holding(count: 2)] {
            #expect(pick(transient: flash, timer: true, onlyPressing: true) == flash)
        }
    }

    @Test func whatHadItsMomentThereMakesWayForTheNext() throws {
        let alert = try #require(AgentAlert([AgentWait(agent: .claude, cwd: "/work/app", at: 0)]))
        let agent = LiveActivity.agent(alert)
        #expect(pick(done: true, agent: alert, onlyPressing: true, lapsed: ["timerDone"]) == agent)
        #expect(pick(done: true, track: true, playing: true, agent: alert, onlyPressing: true,
                     lapsed: ["timerDone", agent.kind]) == nil)
        // On the desktop they stay.
        #expect(pick(done: true, agent: alert, lapsed: ["timerDone"]) == .timerDone)
    }

    @Test func nothingToShow() {
        #expect(pick() == nil)
    }
}

/// A timer that ends while its card is open in front of the user needs no "Done" in
/// the closed notch afterwards; one that ends behind the calendar (or anything else)
/// does.
@MainActor
struct TimerDoneVisibilityTests {
    private func visible(open: Bool = true, camera: Bool = false, timer: Bool = false, convertIdle: Bool = true,
                         converting: Bool = false, cleanKeyboard: Bool = false) -> Bool {
        NotchViewModel.timerCardVisible(open: open, showingCamera: camera, showingTimer: timer,
                                        showsCards: NotchViewModel.showsCards(
                                            convertIdle: convertIdle, converting: converting,
                                            showingCamera: camera, showingTimer: timer),
                                        cleanKeyboard: cleanKeyboard)
    }

    @Test func endingOnTheTimerCardIsSeen() {
        #expect(visible(timer: true))
        // Opened over a conversion that's running.
        #expect(visible(timer: true, convertIdle: false, converting: true))
    }

    @Test func endingBehindTheCalendarIsNot() {
        #expect(!visible())
    }

    @Test func endingClosedOrBehindSomethingElseIsNot() {
        #expect(!visible(open: false, timer: true))
        #expect(!visible(camera: true, timer: true))
        #expect(!visible(timer: true, cleanKeyboard: true))
        // A conversion's result covers the cards.
        #expect(!visible(timer: true, convertIdle: false))
    }
}
