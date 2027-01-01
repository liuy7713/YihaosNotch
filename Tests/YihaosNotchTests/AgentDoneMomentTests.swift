import SwiftUI
import Testing
@testable import YihaosNotch

/// When "Done" is in the closed notch, from the board's time and the view model's together. The
/// clock is made up, and the controller is never started, so there's no window.
@MainActor
struct AgentDoneMomentTests {
    /// Time in quarter seconds from the finish, and what sleeps until then.
    @MainActor private final class Clock {
        var now = 0.0
        /// When the user last touched something; nil for all the time.
        var touched: Double?
        var idle: Double { touched.map { now - $0 } ?? 0 }
        private var sleepers: [(due: Double, wake: CheckedContinuation<Void, Never>)] = []

        func sleep(_ seconds: Double) async {
            await withCheckedContinuation { sleepers.append((now + seconds, $0)) }
        }

        func step() {
            now += 0.25
            let due = sleepers.filter { $0.due <= now }
            sleepers.removeAll { $0.due <= now }
            due.forEach { $0.wake.resume() }
        }

        /// Nothing may be left asleep when a test ends.
        func finish() {
            touched = nil
            while !sleepers.isEmpty { step() }
        }
    }

    private let clock = Clock()
    private let agents: AgentService
    private let model: NotchViewModel
    private let controller: NotchController

    /// Claude Code has just finished, with its own app in front.
    init() {
        let finish = AgentWait(agent: .claude, cwd: "/work/site", at: 0)
        var board = AgentBoard(front: finish.host)
        _ = board.update([:], done: ["claude-1-main.done": finish], now: 0)
        agents = AgentService(board: board, clock: { [clock] in (clock.now, clock.idle) })
        let convert = ConvertService(settings: .shared)
        model = NotchViewModel(settings: .shared, nowPlaying: NowPlayingService(),
                               calendar: CalendarService(store: KeepAwakeEndedTests.NoEvents(), status: { .denied }),
                               timer: TimerService(), convert: convert, agents: agents)
        controller = NotchController(viewModel: model, settings: .shared, convert: convert,
                                     ask: AskService(findModel: { nil }), content: AnyView(EmptyView()))
    }

    private var isShowing: Bool {
        if case .agent(let alert) = model.activity { alert.isDone } else { false }
    }

    private func noteShown() {
        controller.noteShown(idle: { [clock] in clock.idle }, wait: { [clock] in await clock.sleep($0) })
    }

    /// Goes on to `end`. Returns when Done came and went.
    private func run(to end: Double) async -> [Double] {
        var changes: [Double] = []
        while clock.now < end {
            let before = isShowing
            clock.step()
            for _ in 1...10 { await Task.yield() }
            agents.tick()
            noteShown()
            for _ in 1...10 { await Task.yield() }
            if isShowing != before { changes.append(clock.now) }
        }
        return changes
    }

    /// They touched something a second before the finish, which makes them look present as it
    /// comes up, and had gone by then.
    @Test func leavingJustBeforeKeepsItForTheWayBack() async {
        model.overFullScreen = true
        clock.touched = -1
        #expect(await run(to: 20) == [3, 11])
        #expect(agents.alert?.isDone == true)
        clock.touched = 20
        let back = await run(to: 60)
        #expect(back.count == 2 && back[0] <= 25 && (7.5...8.5).contains(back[1] - back[0]))
        #expect(agents.alert == nil)
        clock.finish()
    }

    /// Nothing of an app's is under it there, so it just stays until they're back.
    @Test func leavingJustBeforeKeepsItUpOnTheDesktop() async {
        clock.touched = -1
        #expect(await run(to: 20) == [3])
        clock.touched = 20
        let gone = await run(to: 60)
        #expect(gone.count == 1 && (28...33.5).contains(gone[0]))
        clock.finish()
    }

    @Test func whatWasSeenInThePanelIsntRepeated() async {
        model.overFullScreen = true
        clock.touched = -1
        #expect(await run(to: 15) == [3, 11])
        agents.panelLookedAt()
        agents.panelDismissed()
        clock.touched = 20
        #expect(await run(to: 40).isEmpty && agents.alert == nil)
        clock.finish()
    }

    /// A timer that ended goes first. Done has all of its time after that.
    @Test(arguments: [(true, 10.0), (false, 62)]) func aTimersEndDoesntUseUpItsTime(_ fullScreen: Bool, _ free: Double) async {
        model.overFullScreen = fullScreen
        #expect(await run(to: 2).isEmpty)
        model.showTimerDone(idle: { [clock] in clock.idle }, wait: { [clock] in await clock.sleep($0) })
        noteShown()
        let shown = await run(to: 90)
        #expect(shown.count == 2 && abs(shown[0] - free) <= 0.5 && (7.5...8.5).contains(shown[1] - shown[0]))
        #expect(agents.alert == nil)
        clock.finish()
    }

    /// A volume change in the middle of it stops its time on the desktop.
    @Test func whatCoversItForAMomentStopsItsTime() async throws {
        #expect(await run(to: 5) == [3])
        model.flash(.volume(level: 0.5, muted: false), seconds: 600)
        noteShown()
        #expect(await run(to: 15).isEmpty && !isShowing)
        model.flash(.volume(level: 0.5, muted: false), seconds: 0)
        #expect(try await eventually { isShowing })
        noteShown()
        let gone = await run(to: 40)
        #expect(gone.count == 1 && abs(gone[0] - 21) <= 0.5)
        clock.finish()
    }

    /// A click on it a second after it's back is meant for it, however it came back.
    @Test func aClickOnItsSecondShowingLeadsToTheApp() async {
        model.overFullScreen = true
        clock.touched = -1
        #expect(await run(to: 15) == [3, 11])
        clock.touched = clock.now
        // Only once: what shows doesn't change again until it goes.
        noteShown()
        #expect(isShowing)
        #expect(!controller.canBeMeant() && controller.canBeMeant(at: .now + 1))
        clock.finish()
    }
}
