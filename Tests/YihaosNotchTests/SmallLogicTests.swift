import Foundation
import Testing
@testable import YihaosNotch

struct CountdownTests {
    @Test(arguments: [(754.0, "12:34"), (0.2, "0:01"), (0, "0:00"), (3600, "60:00"),
                      (3600.5, "1:00:01"), (5400, "1:30:00"), (10_800, "3:00:00")])
    func text(_ seconds: TimeInterval, _ expected: String) {
        #expect(seconds.countdownText == expected)
    }

    /// The wings fit "mm:ss" only, so past an hour it's "1h 30", minutes rounded up.
    @Test(arguments: [(754.0, "12:34"), (3600, "60:00"), (3601, "1h 01"), (5400, "1h 30"),
                      (7199, "2h 00"), (10_800, "3h 00")])
    func compactText(_ seconds: TimeInterval, _ expected: String) {
        #expect(seconds.compactCountdownText == expected)
    }
}

@MainActor
struct HeadphoneNameTests {
    @Test(arguments: [("Yihao's AirPods Pro", "AirPods Pro"), ("Yihao’s AirPods", "AirPods"),
                      ("AirPods Max", "AirPods Max"), ("Sam's Beats Studio", "Beats Studio")])
    func ownerIsDropped(_ name: String, _ expected: String) {
        #expect(HeadphoneMonitor.displayName(for: name) == expected)
    }

    @Test(arguments: [("AirPods Pro", "airpods.pro"), ("AirPods Max", "airpods.max"),
                      ("AirPods", "airpods"), ("Beats Solo", "beats.headphones"), ("WH-1000XM5", "headphones"),
                      ("Kitchen Speaker", "hifispeaker.fill"), ("Beats Pill+", "hifispeaker.fill")])
    func symbol(_ name: String, _ expected: String) {
        #expect(HeadphoneMonitor.symbol(for: name) == expected)
    }
}

/// Which copy carries on when two are running.
@MainActor
struct SingleInstanceTests {
    typealias Rank = SingleInstance.Rank

    @Test func anInstalledCopyBeatsADiskImageWhateverTheBuild() {
        #expect(Rank(installed: false, build: 99) < Rank(installed: true, build: 1))
    }

    @Test func thenTheHigherBuildWins() {
        #expect(Rank(installed: true, build: 15) < Rank(installed: true, build: 16))
        #expect(Rank(installed: true, build: 16) == Rank(installed: true, build: 16))
    }

    @Test(arguments: [("/Volumes/Yihao's Notch/Yihao's Notch.app", true),
                      ("/private/var/folders/ab/T/AppTranslocation/1234/d/Yihao's Notch.app", true),
                      ("/Applications/Yihao's Notch.app", false),
                      ("/Users/x/Applications/Yihao's Notch.app", false)])
    func diskImagePaths(_ path: String, _ onDiskImage: Bool) {
        #expect(WelcomePermissions.isDiskImagePath(path) == onDiskImage)
    }
}

/// Who sees the welcome or the tour at launch.
struct WelcomeGatingTests {
    @Test func updatersSeeTheTourAgain() {
        // New installs: the whole welcome.
        #expect(AppSettings.needsWelcome(completed: 0))
        // Finished the welcome in 1.5 or 1.6 (they saved 1): the tour again.
        #expect(AppSettings.needsWelcome(completed: 1))
        // Finished this version's tour: nothing.
        #expect(!AppSettings.needsWelcome(completed: AppSettings.welcomeVersion))
        // 1.7 added converting to the tour, so it must be above what 1.6 saved.
        #expect(AppSettings.welcomeVersion >= 2)
        // 1.9 added Clean Keyboard: those who finished 1.7's tour see it again.
        #expect(AppSettings.needsWelcome(completed: 2))
        #expect(AppSettings.welcomeVersion >= 3)
        // Holding files and merging them in order came after 1.10.
        #expect(AppSettings.needsWelcome(completed: 3))
        #expect(AppSettings.welcomeVersion >= 4)
        // Finished before the tour covered coding agents and Pomodoro.
        #expect(AppSettings.needsWelcome(completed: 4))
        #expect(AppSettings.welcomeVersion >= 5)
        // …and since 1.13, about screens without a notch.
        #expect(AppSettings.needsWelcome(completed: 5))
        #expect(AppSettings.welcomeVersion >= 6)
        // Finished before it covered the list of agents' sessions.
        #expect(AppSettings.needsWelcome(completed: 6))
        #expect(AppSettings.welcomeVersion >= 7)
    }

    @Test func theCleanSecondsFlagIsReadOnlyWithANumber() {
        #expect(AppSettings.cleanSecondsOverride(arguments: ["app", "--clean-seconds", "5"]) == 5)
        #expect(AppSettings.cleanSecondsOverride(arguments: ["app", "--clean-seconds"]) == nil)
        #expect(AppSettings.cleanSecondsOverride(arguments: ["app", "--clean-seconds", "x"]) == nil)
        #expect(AppSettings.cleanSecondsOverride(arguments: ["app"]) == nil)
    }
}

/// The camera's setup, with a fake session (tests never touch the real camera).
struct CaptureSetupTests {
    private final class FakeBackend: CaptureBackend {
        var refusals: Int
        var attached = 0
        var starts = 0
        var isRunning = false
        var cameraIsPresent = true
        var detached = 0

        init(refusals: Int) { self.refusals = refusals }

        func attachCamera() -> Bool {
            if refusals > 0 {
                refusals -= 1
                return false
            }
            attached += 1
            cameraIsPresent = true
            return true
        }

        func detachCamera() {
            detached += 1
            isRunning = false
        }

        func startRunning() {
            starts += 1
            isRunning = attached > 0
        }
    }

    @Test func retriesAfterTheSessionRefusesTheCamera() {
        let backend = FakeBackend(refusals: 1)
        var setup = CaptureSetup()
        let first = setup.start(backend)
        #expect(!first)
        #expect(backend.starts == 0)
        #expect(!setup.configured)

        let second = setup.start(backend)
        #expect(second)
        #expect(backend.attached == 1)
        #expect(backend.starts == 1)
    }

    @Test func attachesOnlyOnce() {
        let backend = FakeBackend(refusals: 0)
        var setup = CaptureSetup()
        let first = setup.start(backend)
        backend.isRunning = false  // the mirror closed
        let second = setup.start(backend)
        #expect(first && second)
        #expect(backend.attached == 1)
        #expect(backend.starts == 2)
    }

    @Test func picksAnotherCameraWhenItsOwnIsUnplugged() {
        let backend = FakeBackend(refusals: 0)
        var setup = CaptureSetup()
        _ = setup.start(backend)
        backend.cameraIsPresent = false
        backend.refusals = 1  // none to be found at first
        let without = setup.start(backend)
        #expect(!without && !setup.configured && backend.detached == 1)
        let again = setup.start(backend)
        #expect(again && backend.attached == 2)
        #expect(backend.detached == 1)
    }
}

/// A made-up camera going away behind a closed lid and coming back.
@MainActor
struct SuspensionWatchTests {
    private final class FakeCamera: NSObject, @unchecked Sendable {
        @objc dynamic var isSuspended = false
    }

    /// Looks for a camera again on every change, as the mirror does.
    @MainActor
    private final class Mirror {
        let cameras: [FakeCamera]
        let suspension = SuspensionWatch()
        private(set) var found: FakeCamera?
        private(set) var looks = 0

        init(_ cameras: [FakeCamera]) { self.cameras = cameras }

        func look() {
            looks += 1
            suspension.watch(cameras, \.isSuspended) { [weak self] in self?.look() }
            found = cameras.first { !$0.isSuspended }
        }

        func hasLooked(_ times: Int) async -> Bool {
            _ = try? await eventually { looks >= times }
            return looks == times
        }
    }

    @Test func aSuspendedCameraIsFoundAgainWhenItComesBack() async {
        let camera = FakeCamera()
        let mirror = Mirror([camera])
        mirror.look()
        camera.isSuspended = true
        #expect(await mirror.hasLooked(2))
        #expect(mirror.found == nil)
        // Nothing else says so: no display change, nothing plugged in.
        camera.isSuspended = false
        #expect(await mirror.hasLooked(3))
        #expect(mirror.found === camera)
    }

    @Test func oneThatStartsSuspendedIsWatchedToo() async {
        let camera = FakeCamera()
        camera.isSuspended = true
        let mirror = Mirror([camera])
        mirror.look()
        #expect(mirror.found == nil)
        camera.isSuspended = false
        #expect(await mirror.hasLooked(2))
        #expect(mirror.found === camera)
    }

    @Test func nothingIsWatchedOnceStopped() async {
        let camera = FakeCamera()
        let mirror = Mirror([camera])
        mirror.look()
        mirror.suspension.stop()
        camera.isSuspended = true
        try? await Task.sleep(for: .milliseconds(50))
        #expect(mirror.looks == 1)
    }
}

/// The "Open at login" switch across a first welcome put away and opened again, with
/// a fake login item.
@MainActor
struct WelcomeSessionTests {
    @MainActor
    private final class LoginItem {
        var on = false
        var registered = 0
        var unregistered = 0
        var fake: WelcomePermissions.LoginItem {
            .init(isOn: { self.on }, register: { self.registered += 1 }, unregister: { self.unregistered += 1 })
        }
    }

    @Test func turnedOffItStaysOffThroughARedClose() {
        let login = LoginItem()
        let session = WelcomeSession { WelcomePermissions(firstRun: $0, loginItem: login.fake) }
        let first = session.open(firstRun: true)
        #expect(first.wantsLaunchAtLogin)
        first.wantsLaunchAtLogin = false
        #expect(!session.close(.dismissed, firstRun: true, complete: {}))

        let again = session.open(firstRun: true)
        #expect(again === first)
        #expect(!again.wantsLaunchAtLogin)
        var completed = false
        #expect(session.close(.finished, firstRun: true, complete: { completed = true }))
        #expect(completed)
        #expect(login.registered == 0 && login.unregistered == 0)
    }

    @Test func leftOnItsRegisteredOnceFinished() {
        let login = LoginItem()
        let session = WelcomeSession { WelcomePermissions(firstRun: $0, loginItem: login.fake) }
        _ = session.open(firstRun: true)
        session.close(.dismissed, firstRun: true, complete: {})
        #expect(login.registered == 0)
        _ = session.open(firstRun: true)
        session.close(.finished, firstRun: true, complete: {})
        #expect(login.registered == 1)
    }

    /// Once complete, the next opening (the tour from Settings' Help) starts afresh
    /// from what's set now.
    @Test func aCompletedWelcomeStartsAfresh() {
        let login = LoginItem()
        let session = WelcomeSession { WelcomePermissions(firstRun: $0, loginItem: login.fake) }
        let first = session.open(firstRun: true)
        session.close(.finished, firstRun: true, complete: {})
        login.on = true
        let tour = session.open(firstRun: false)
        #expect(tour !== first)
        #expect(tour.wantsLaunchAtLogin)
        session.close(.dismissed, firstRun: false, complete: {})
        #expect(login.registered == 1 && login.unregistered == 0)
    }
}

/// Closing the welcome: only its last button finishes a first welcome.
struct WelcomeClosingTests {
    private final class Calls {
        var login = 0
        var completed = 0
        var closing: WelcomeClosing {
            WelcomeClosing(applyLaunchAtLogin: { self.login += 1 }, complete: { self.completed += 1 })
        }
    }

    @Test func finishingAFirstWelcomeCompletesItAndSetsTheLoginItem() {
        let calls = Calls()
        #expect(calls.closing.close(.finished, firstRun: true))
        #expect(calls.login == 1 && calls.completed == 1)
    }

    /// The red button, on any page: nothing is set up or started.
    @Test func closingAFirstWelcomeOnlyPutsItAway() {
        let calls = Calls()
        #expect(!calls.closing.close(.dismissed, firstRun: true))
        #expect(calls.login == 0 && calls.completed == 0)
    }

    /// The tour shown again after an update is done however it's closed.
    @Test func aReturningUsersTourIsDoneEitherWay() {
        for how in [WelcomeClose.finished, .dismissed] {
            let calls = Calls()
            #expect(calls.closing.close(how, firstRun: false))
            #expect(calls.login == 1 && calls.completed == 1)
        }
    }
}

@MainActor
struct TourTests {
    @Test func itRestsWhileItsWindowIsCovered() async {
        var looks = 0
        #expect(await NotchDemo.untilSeen(checkingEvery: .milliseconds(1)) { looks += 1; return looks == 4 })
        #expect(looks == 4)
        // Closed meanwhile.
        let covered = Task { await NotchDemo.untilSeen(checkingEvery: .milliseconds(1)) { false } }
        covered.cancel()
        #expect(await covered.value == false)
    }
}
