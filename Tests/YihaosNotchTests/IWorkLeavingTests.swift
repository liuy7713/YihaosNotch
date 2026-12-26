import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Stop pressed while macOS asks whether to allow control of Keynote, Numbers or
/// Pages, which the conversion launched: it quits again, but only that very run of
/// the app, never when someone has opened a document in it meanwhile, and never when
/// that can't be told.
@MainActor
struct IWorkLeavingTests {
    private static let ours = IWorkAutomation.Instance(pid: 501, started: Date(timeIntervalSince1970: 1_000))

    @MainActor
    private final class FakeApp {
        var running = [IWorkLeavingTests.ours]
        var windows: [pid_t: Bool?] = [501: false, 502: false]
        var terminated: [IWorkAutomation.Instance] = []
        /// Looks before the app has finished launching.
        var launchingLooks = 0
        /// Quit requests that can't go out (the app isn't answering yet) before one does.
        var refusedQuits = 0
        var quitRequests = 0
        var pauses = 0
        /// Runs at each pause, as time passes.
        var meanwhile: (FakeApp) -> Void = { _ in }

        var leaving: IWorkAutomation.Leaving {
            IWorkAutomation.Leaving(
                running: { _ in self.running }, hasWindows: { self.windows[$0] ?? nil },
                finishedLaunching: { _ in
                    guard self.launchingLooks == 0 else { self.launchingLooks -= 1; return false }
                    return true
                },
                terminate: {
                    self.quitRequests += 1
                    guard self.refusedQuits == 0 else { self.refusedQuits -= 1; return false }
                    self.terminated.append($0)
                    return true
                },
                pause: { self.pauses += 1; self.meanwhile(self) })
        }

        func quit() async -> Bool {
            await IWorkAutomation.quitIfUntouched(.keynote, launched: IWorkLeavingTests.ours, leaving: leaving)
        }
    }

    @Test func quitsAnUntouchedRunItLaunched() async {
        let app = FakeApp()
        #expect(await app.quit())
        #expect(app.terminated == [Self.ours])
    }

    @Test func leavesItOpenWithADocumentOpenedDuringTheWait() async {
        let app = FakeApp()
        app.windows[501] = true
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }

    @Test func leavesItOpenWhenUnsure() async {
        let app = FakeApp()
        app.windows[501] = .some(nil)
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }

    /// Quit and reopened during the wait: the new run is the user's, even with no
    /// window yet, and even if it got the same pid.
    @Test func leavesAReplacementRunAlone() async {
        let app = FakeApp()
        app.running = [IWorkAutomation.Instance(pid: 502, started: Date(timeIntervalSince1970: 2_000))]
        #expect(!(await app.quit()))
        app.running = [IWorkAutomation.Instance(pid: 501, started: Date(timeIntervalSince1970: 2_000))]
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }

    /// Our own launch: the run it started is ours, and quits on Stop when windowless.
    @Test func aRunThisLaunchStartedIsOwned() async {
        let app = FakeApp()
        var leaving = app.leaving
        leaving.now = { Date(timeIntervalSince1970: 999) }
        leaving.launch = { _ in IWorkLeavingTests.ours }
        let owned = await IWorkAutomation.launchOwned(at: URL(fileURLWithPath: "/Applications/Keynote.app"),
                                                      leaving: leaving)
        #expect(owned == Self.ours)
        #expect(await app.quit())
        #expect(app.terminated == [Self.ours])
    }

    /// The user opened the app between the check and the launch: the launch reaches
    /// their run, which started earlier, so it isn't ours and is never quit.
    @Test func aRunTheUserStartedFirstIsntOwned() async {
        let app = FakeApp()
        var leaving = app.leaving
        leaving.now = { Date(timeIntervalSince1970: 1_500) }
        leaving.launch = { _ in IWorkLeavingTests.ours }
        #expect(await IWorkAutomation.launchOwned(at: URL(fileURLWithPath: "/Applications/Keynote.app"),
                                                  leaving: leaving) == nil)
        leaving.launch = { _ in nil }
        #expect(await IWorkAutomation.launchOwned(at: URL(fileURLWithPath: "/Applications/Keynote.app"),
                                                  leaving: leaving) == nil)
        #expect(app.terminated.isEmpty)
    }

    /// Stop right after the launch, before the app answers Apple events (seen on a
    /// Mac: Stop 50 ms before Keynote could take a quit, and nothing was sent): it
    /// waits until the app has finished launching, from a task that's already
    /// cancelled, and the run it launched is asked to quit exactly once.
    @Test func stopRightAfterTheLaunchQuitsItOnceItCanTakeIt() async {
        let app = FakeApp()
        app.launchingLooks = 3
        app.refusedQuits = 1
        let stopped = Task { @MainActor in
            await app.quit()
        }
        stopped.cancel()
        #expect(await stopped.value)
        #expect(app.terminated == [Self.ours])
        // Not asked while launching; then one refused request and one that went out.
        #expect(app.quitRequests == 2)
        #expect(app.pauses == 4)
    }

    /// Someone opens a document in it while it finishes launching: left open.
    @Test func leavesItOpenIfTouchedWhileItFinishesLaunching() async {
        let app = FakeApp()
        app.launchingLooks = 5
        app.meanwhile = { if $0.pauses == 2 { $0.windows[501] = true } }
        #expect(!(await app.quit()))
        #expect(app.quitRequests == 0)
        #expect(app.terminated.isEmpty)
    }

    /// Never able to take a quit: gives up after `quitTries` looks rather than for ever.
    @Test func givesUpOnAnAppThatNeverFinishesLaunching() async {
        let app = FakeApp()
        app.launchingLooks = .max
        #expect(!(await app.quit()))
        #expect(app.pauses == IWorkAutomation.quitTries - 1)
        #expect(app.terminated.isEmpty)
    }

    /// macOS's list of running apps was seen to be empty for 7 ms as Keynote started.
    @Test func quitsItThoughTheListOfAppsIsEmptyForAMoment() async {
        let app = FakeApp()
        app.running = []
        app.meanwhile = { $0.running = [Self.ours] }
        #expect(await app.quit())
        #expect(app.terminated == [Self.ours])
    }

    @Test func anAppIsntRunningOnlyWhenItsMissingTwice() async {
        for (looks, isSeen, taken) in [([true], true, 1), ([false, true], true, 2), ([false, false, true], false, 2)] as [([Bool], Bool, Int)] {
            var count = 0
            let seen = await ConvertApp.isSeen(pause: {}) { count += 1; return looks[count - 1] }
            #expect(seen == isSeen && count == taken)
        }
    }

    @Test func nothingToDoOnceItHasGone() async {
        let app = FakeApp()
        app.running = []
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }
}

/// Which runs of Keynote, Numbers or Pages a conversion quits when it's done: only
/// the one it launched itself.
struct IWorkQuittingTests {
    private let launched = IWorkAutomation.Instance(pid: 501, started: Date(timeIntervalSince1970: 1_000))

    @Test func aRunItLaunchedQuits() {
        #expect(IWorkAutomation.quitsAfterwards(wasRunning: false, launched: launched))
    }

    /// The launch reached a run someone opened just before, or failed and the ready
    /// script starts the app, which may reach a run someone opens meanwhile: either
    /// way it stays, even with no document open in it.
    @Test func aRunItDidntLaunchItselfStays() {
        #expect(!IWorkAutomation.quitsAfterwards(wasRunning: false, launched: nil))
    }

    @Test func aRunningAppStays() {
        #expect(!IWorkAutomation.quitsAfterwards(wasRunning: true, launched: nil))
    }
}
