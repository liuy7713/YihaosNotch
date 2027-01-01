import SwiftUI
import Testing
@testable import YihaosNotch

/// "Done" goes once it has been seen in the open panel, not whenever the panel is told to close.
/// The controller is never started, so there's no window.
@MainActor
struct AgentDoneSeenTests {
    private let agents: AgentService
    private let model: NotchViewModel
    private let controller: NotchController
    private let closings = Counter()

    private final class Counter { var count = 0 }

    init() {
        // Finished a moment ago, with nobody at the Mac until now.
        let now = Date.now.timeIntervalSince1970
        var board = AgentBoard()
        _ = board.update([:], done: ["claude-1-main.done": AgentWait(agent: .claude, cwd: "/work/site", at: now - 10)],
                         now: now, idle: 600)
        agents = AgentService(board: board, clock: { (Date.now.timeIntervalSince1970, 0) })
        let convert = ConvertService(settings: .shared)
        model = NotchViewModel(settings: .shared, nowPlaying: NowPlayingService(),
                               calendar: CalendarService(store: KeepAwakeEndedTests.NoEvents(), status: { .denied }),
                               timer: TimerService(), convert: convert, agents: agents)
        controller = NotchController(viewModel: model, settings: .shared, convert: convert,
                                     ask: AskService(findModel: { nil }), content: AnyView(EmptyView()))
        controller.onLook = { [agents] in agents.panelLookedAt() }
        controller.onDismiss = { [agents] in agents.panelDismissed() }
        controller.onClose = { [agents, closings] in
            agents.panelClosed()
            closings.count += 1
        }
    }

    private var isUp: Bool { agents.alert?.isDone == true }

    /// The screen locked, the display went off, the Mac slept, a full-screen app covered it.
    @Test(arguments: [NotchState.closed, .arming, .open]) func leavingDoesntCountAsSeen(_ state: NotchState) {
        #expect(isUp)
        model.state = state
        if state == .open { controller.onLook?() }
        controller.userLeft()
        #expect(isUp && model.state == .closed)
        // What else goes with the panel still hears of it.
        #expect(closings.count == 1)
    }

    /// Covered or locked away, the mirror mustn't go on: what stops the camera is told at once.
    @Test func leavingStopsTheMirror() {
        var stops = 0
        controller.onUserLeft = { stops += 1 }
        model.state = .open
        model.showingCamera = true
        controller.userLeft()
        #expect(stops == 1 && !model.showingCamera && model.state == .closed)
    }

    /// Over a full-screen app its tab goes after a moment, also with nobody touching the Mac
    /// (nothing asks whether anyone does), and only its tab: the session is as it was, and
    /// shows again on the desktop.
    @Test func aFullScreenAppGetsItsToolbarBack() async throws {
        let alert = LiveActivity.agent(try #require(agents.alert))
        var waits: [Double] = []
        func time() {
            model.timePressing(idle: { 0 }) { seconds in
                waits.append(seconds)
                await Task.yield()
            }
        }
        time()
        #expect(model.activity == alert && waits.isEmpty)
        model.overFullScreen = true
        time()
        time()
        #expect(model.activity == alert)
        #expect(try await eventually { model.activity == nil })
        // Once, however often it's asked for.
        time()
        #expect(waits == [8] && isUp && model.activity == nil)

        // Back from a locked or dark screen, it has another.
        model.userReturned(idle: { 0 }) { waits.append($0) }
        #expect(model.activity == alert)
        #expect(try await eventually { model.activity == nil })
        #expect(waits == [8, 8] && isUp)

        model.overFullScreen = false
        time()
        #expect(model.lapsed.isEmpty && isUp)
        #expect(model.activity == alert)
    }

    /// Nobody touched the Mac while it showed: it has one more moment once someone does, and
    /// only one, as they may just be reading.
    @Test func whatNobodyWasThereForShowsOnceMore() async throws {
        let alert = LiveActivity.agent(try #require(agents.alert))
        var idle = 600.0
        var waits: [Double] = []
        let (touched, touch) = AsyncStream<Void>.makeStream()
        func time() {
            model.timePressing(idle: { idle }) { seconds in
                waits.append(seconds)
                if seconds == SystemIdle.present { for await _ in touched { break } } else { await Task.yield() }
            }
        }
        model.overFullScreen = true
        time()
        #expect(try await eventually { waits == [8, 5] })
        #expect(model.activity == nil)
        // Still nobody.
        touch.yield()
        #expect(try await eventually { waits == [8, 5, 5] })
        time()
        #expect(model.activity == nil)
        idle = 1
        touch.yield()
        #expect(try await eventually { model.activity == alert })
        // They read on for its whole moment.
        idle = 9
        time()
        #expect(try await eventually { model.activity == nil })
        idle = 0
        time()
        #expect(model.activity == nil && waits == [8, 5, 5, 8])

        // Heard of sooner, as when its time starts to run.
        model.overFullScreen = false
        time()
        model.overFullScreen = true
        idle = 600
        time()
        #expect(try await eventually { waits.count == 6 && model.activity == nil })
        idle = 0
        time()
        #expect(model.activity == alert)
    }

    /// However often the volume changes over it, its moment ends when it would have.
    @Test func aVolumeChangeDoesntMakeItsMomentLonger() async throws {
        let alert = LiveActivity.agent(try #require(agents.alert))
        let volume = LiveActivity.volume(level: 0.5, muted: false)
        let (ended, end) = AsyncStream<Void>.makeStream()
        var waits = 0
        func time() {
            model.timePressing(idle: { 0 }) { _ in
                waits += 1
                for await _ in ended { break }
            }
        }
        model.overFullScreen = true
        time()
        #expect(try await eventually { waits == 1 })
        for _ in 1...3 {
            model.flash(volume, seconds: 60)
            time()
            #expect(model.activity == volume)
            model.flash(volume, seconds: 0)
            #expect(try await eventually { model.activity == alert })
            time()
        }
        #expect(waits == 1)
        end.yield()
        #expect(try await eventually { model.activity == nil })
        #expect(isUp)
    }

    /// The end of the next timer is news again, and leaving full screen forgets the moment
    /// that was under way.
    @Test func eachTimersEndHasItsMoment() async throws {
        let forever: @MainActor (Double) async -> Void = { _ in try? await Task.sleep(for: .seconds(60)) }
        model.overFullScreen = true
        for _ in 1...2 {
            model.showTimerDone(idle: { 0 }, wait: forever)
            model.timePressing(idle: { 0 }) { _ in }
            #expect(model.activity == .timerDone)
            #expect(try await eventually { model.lapsed.contains("timerDone") })
            #expect(model.activity != .timerDone)
            model.acknowledgeTimerDone()
            model.timePressing(wait: forever)
            #expect(!model.lapsed.contains("timerDone"))
        }
        model.overFullScreen = false
        model.timePressing()
        #expect(model.lapsed.isEmpty)
    }

    /// The screen the notch was on has gone.
    @Test func losingTheScreenDoesntCountAsSeen() {
        model.state = .open
        controller.onLook?()
        controller.hideAndReset()
        #expect(isUp && closings.count == 1)
    }

    @Test func closingThePanelAfterLookingDoes() {
        model.state = .open
        controller.onLook?()
        controller.onLook?()
        controller.dismissPanel()
        #expect(!isUp && closings.count == 1)
    }

    /// It came up as the pointer had left already, or behind Clean Keyboard's countdown.
    @Test func closingThePanelWithoutLookingDoesnt() {
        model.state = .open
        controller.dismissPanel()
        #expect(isUp && closings.count == 1)
    }

    /// Having been on the panel before the screen locked says nothing about the next time.
    @Test func lookingIsForgottenWhenTheUserLeaves() {
        model.state = .open
        controller.onLook?()
        controller.userLeft()
        model.state = .open
        controller.dismissPanel()
        #expect(isUp)
        model.state = .open
        controller.onLook?()
        controller.dismissPanel()
        #expect(!isUp)
    }
}
