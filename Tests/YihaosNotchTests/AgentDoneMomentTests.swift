import SwiftUI
import Testing
@testable import YihaosNotch

/// When "Done" is in the closed notch, from the board's time and the view model's together, each
/// woken only as in the app: by what they wait for, and by what changes. The clock is made up,
/// and the controller is never started, so there's no window.
@MainActor
struct AgentDoneMomentTests {
    /// Seconds from the finish, and what sleeps until when.
    @MainActor private final class Clock {
        var now = 0.0
        /// When the user last touched something; nil for all the time.
        var touched: Double?
        var idle: Double { touched.map { now - $0 } ?? 0 }
        private var sleepers: [(due: Double, wake: CheckedContinuation<Void, Never>)] = []

        /// How many were woken and aren't back yet.
        private(set) var waking = 0

        func sleep(_ seconds: Double) async {
            await withCheckedContinuation { sleepers.append((now + seconds, $0)) }
            waking -= 1
        }

        /// When something is due next.
        var next: Double { sleepers.map(\.due).min() ?? now }

        /// To when something is due, by `end` at the latest.
        func step(to end: Double) {
            now = max(now, min(end, sleepers.map(\.due).min() ?? end))
            let due = sleepers.filter { $0.due <= now }
            sleepers.removeAll { $0.due <= now }
            waking += due.count
            due.forEach { $0.wake.resume() }
        }

        /// Nothing may be left asleep when a test ends.
        func finish() {
            touched = nil
            while !sleepers.isEmpty { step(to: .infinity) }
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
        agents = AgentService(board: board, clock: { [clock] in (clock.now, clock.idle) },
                              wait: { [clock] in await clock.sleep($0) })
        let convert = ConvertService(settings: .shared)
        model = NotchViewModel(settings: .shared, nowPlaying: NowPlayingService(),
                               calendar: CalendarService(store: KeepAwakeEndedTests.NoEvents(), status: { .denied }),
                               timer: TimerService(), convert: convert, agents: agents)
        controller = NotchController(viewModel: model, settings: .shared, convert: convert,
                                     ask: AskService(findModel: { nil }), content: AnyView(EmptyView()))
        controller.observeShape(idle: { [clock] in clock.idle }, wait: { [clock] in await clock.sleep($0) })
    }

    private var isShowing: Bool {
        if case .agent(let alert) = model.activity { alert.isDone } else { false }
    }

    /// Lets everything that was woken, or saw a change, do its part. What was woken comes back by
    /// way of another thread, and no number of turns is sure to be enough for that on a busy Mac.
    /// The rest of it stays on the main one, where a few are.
    private func settle() async {
        while clock.waking > 0 { await Task.yield() }
        for _ in 1...30 { await Task.yield() }
    }

    /// Goes on to `end`. Returns when Done came and went.
    private func run(to end: Double) async -> [Double] {
        var changes: [Double] = []
        await settle()
        while clock.now < end {
            let before = isShowing
            clock.step(to: end)
            await settle()
            if isShowing != before { changes.append(clock.now) }
        }
        return changes
    }

    private func near(_ changes: [Double], _ expected: [Double]) -> Bool {
        changes.count == expected.count && zip(changes, expected).allSatisfy { abs($0 - $1) < 0.3 }
    }

    /// They touched something a second before the finish, which makes them look present as it
    /// comes up, and had gone by then.
    @Test func leavingJustBeforeKeepsItForTheWayBack() async {
        model.overFullScreen = true
        clock.touched = -1
        #expect(near(await run(to: 20), [3, 11]))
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
        #expect(near(await run(to: 20), [3]))
        clock.touched = 20
        let gone = await run(to: 60)
        #expect(gone.count == 1 && (28...33.5).contains(gone[0]))
        clock.finish()
    }

    @Test func whatWasSeenInThePanelIsntRepeated() async {
        model.overFullScreen = true
        clock.touched = -1
        #expect(near(await run(to: 15), [3, 11]))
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
        let shown = await run(to: 90)
        #expect(shown.count == 2 && abs(shown[0] - free) <= 0.5 && (7.5...8.5).contains(shown[1] - shown[0]))
        #expect(agents.alert == nil)
        clock.finish()
    }

    private func changeVolume() { model.flash(.volume(level: 0.5, muted: false), seconds: 600) }

    private func volumeGoes() async throws {
        model.flash(.volume(level: 0.5, muted: false), seconds: 0)
        #expect(try await eventually { model.transient == nil })
    }

    /// A volume change in the middle of it stops its time on the desktop.
    @Test func whatCoversItForAMomentStopsItsTime() async throws {
        #expect(near(await run(to: 5), [3]))
        changeVolume()
        #expect(await run(to: 15).isEmpty && !isShowing)
        try await volumeGoes()
        #expect(near(await run(to: 40), [21]))
        #expect(agents.alert == nil)
        clock.finish()
    }

    /// It's due at 11.05, and its wake-up a little later. A volume change between the two puts
    /// that off, and mustn't leave it up with nothing to end it.
    @Test(arguments: [11.04, 11.05, 11.07, 11.09], [false, true])
    func whatCoversItAsItEndsDoesntKeepIt(_ covered: Double, _ fullScreen: Bool) async throws {
        model.overFullScreen = fullScreen
        #expect(near(await run(to: covered), [3]) || fullScreen)
        changeVolume()
        _ = await run(to: covered + 1.5)
        try await volumeGoes()
        _ = await run(to: covered + 1.7)
        #expect(!isShowing && agents.alert == nil)
        #expect(await run(to: 60).isEmpty)
        clock.finish()
    }

    /// The same for someone who had left just before: it still waits for them.
    @Test func whatCoversItAsItEndsKeepsItForWhoHadLeft() async throws {
        clock.touched = -1
        #expect(near(await run(to: 11.07), [3]))
        changeVolume()
        _ = await run(to: 12.57)
        try await volumeGoes()
        _ = await run(to: 20)
        #expect(isShowing)
        clock.touched = 20
        let gone = await run(to: 60)
        #expect(gone.count == 1 && (28...33.5).contains(gone[0]) && agents.alert == nil)
        clock.finish()
    }

    /// Whatever covers it and whenever something is touched: it waits for who hasn't been there
    /// since it came up, and is over soon for who is.
    @Test(arguments: 0..<300) func itAlwaysEndsOnceSomeoneIsThere(_ seed: Int) async {
        var state = UInt64(seed + 1)
        func random(_ range: Range<Int>) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Int(state >> 33) % range.count
        }
        model.overFullScreen = random(0..<2) == 0
        clock.touched = -1
        var touches = false
        for _ in 1...random(2..<12) {
            switch random(0..<4) {
            case 0:
                model.showTimerDone(idle: { [clock] in clock.idle }, wait: { [clock] in await clock.sleep($0) })
            case 1: model.acknowledgeTimerDone()
            case 2 where seed % 3 > 0: (clock.touched, touches) = (clock.now, true)
            default: break
            }
            // Often just before something is woken.
            let pause = [0.02, 1, 3, 8][random(0..<4)]
            _ = await run(to: random(0..<2) == 0 ? max(clock.now, clock.next - 0.03) : clock.now + pause)
        }
        if !touches { #expect(agents.alert != nil || clock.now < 3.1) }
        model.acknowledgeTimerDone()
        _ = await run(to: max(clock.now, 3.1))
        // There from now on. It can be 5 s before that's noticed.
        clock.touched = nil
        _ = await run(to: clock.now + 13.5)
        #expect(!isShowing && agents.alert == nil)
        clock.finish()
    }

    /// A click on it a second after it's back is meant for it, however it came back.
    @Test func aClickOnItsSecondShowingLeadsToTheApp() async {
        model.overFullScreen = true
        clock.touched = -1
        #expect(near(await run(to: 15), [3, 11]))
        clock.touched = clock.now
        // Only once: what shows doesn't change again until it goes.
        controller.noteShown(idle: { [clock] in clock.idle }, wait: { [clock] in await clock.sleep($0) })
        #expect(isShowing)
        #expect(!controller.canBeMeant() && controller.canBeMeant(at: .now + 1))
        clock.finish()
    }
}
