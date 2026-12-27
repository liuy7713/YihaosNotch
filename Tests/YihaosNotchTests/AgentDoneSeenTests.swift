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
        // Finished a moment ago, with nobody at the Mac.
        let now = Date.now.timeIntervalSince1970
        var board = AgentBoard()
        _ = board.update([:], done: ["claude-1-main.done": AgentWait(agent: .claude, cwd: "/work/site", at: now - 10)],
                         now: now, idle: 600)
        agents = AgentService(board: board)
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
