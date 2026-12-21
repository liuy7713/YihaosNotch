import Testing
@testable import YihaosNotch

/// The order of focus and breaks.
struct PomodoroTests {
    @Test func fourRoundsThenALongBreakThenAgain() {
        var stage = Pomodoro()
        var seen: [Pomodoro] = []
        for _ in 0..<8 {
            seen.append(stage)
            stage = stage.next
        }
        #expect(seen.map(\.stage) == [.focus, .shortBreak, .focus, .shortBreak, .focus, .shortBreak, .focus, .longBreak])
        #expect(seen.map(\.round) == [1, 1, 2, 2, 3, 3, 4, 4])
        #expect(seen.map(\.minutes) == [25, 5, 25, 5, 25, 5, 25, 15])
        // Round again from the start.
        #expect(stage == Pomodoro())
    }

    @Test func whatItsCalled() {
        let focus = Pomodoro()
        #expect(focus.name == "Focus" && focus.title == "Focus · round 1 of 4")
        #expect(focus.next.name == "Break" && focus.next.title == "Break · round 1 of 4")
        let long = (0..<7).reduce(focus) { stage, _ in stage.next }
        #expect(long.name == "Break" && long.title == "Long break · round 4 of 4")
    }
}

/// The timer moving through a Pomodoro, on a fake clock.
@MainActor
struct PomodoroTimerTests {
    private final class FakeClock {
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        var now: ContinuousClock.Instant { start + elapsed }
    }

    private final class Heard {
        var sounds = 0, haptics = 0, finishes = 0
    }

    private func timer(_ clock: FakeClock, _ heard: Heard) -> TimerService {
        let timer = TimerService(now: { clock.now })
        timer.sound = { heard.sounds += 1 }
        timer.haptic = { heard.haptics += 1 }
        timer.onFinish = { heard.finishes += 1 }
        return timer
    }

    @Test func focusGivesWayToABreakByItself() {
        let clock = FakeClock(), heard = Heard()
        let timer = timer(clock, heard)
        timer.startPomodoro()
        #expect(timer.remaining() == 25 * 60)
        clock.elapsed = .seconds(25 * 60)
        timer.resync()
        #expect(timer.pomodoro?.stage == .shortBreak)
        #expect(timer.isActive && timer.remaining() == 5 * 60 && timer.total == 5 * 60)
        // Heard and felt like any timer's end, but not "Done": it isn't.
        #expect(heard.sounds == 1 && heard.haptics == 1 && heard.finishes == 0)
        timer.cancel()
    }

    /// Asleep through the end of focus and well past the break: the break is still had.
    @Test func sleepingPastTheEndStartsTheNextStageOnWaking() {
        let clock = FakeClock(), heard = Heard()
        let timer = timer(clock, heard)
        timer.startPomodoro()
        clock.elapsed = .seconds(3 * 60 * 60)
        timer.resync()
        #expect(timer.pomodoro?.stage == .shortBreak && timer.remaining() == 5 * 60)
        #expect(heard.sounds == 1)
        timer.cancel()
    }

    @Test func skippingIsQuietAndEndsAPause() {
        let clock = FakeClock(), heard = Heard()
        let timer = timer(clock, heard)
        timer.startPomodoro()
        timer.pause()
        timer.skip()
        #expect(timer.pomodoro?.stage == .shortBreak && !timer.isPaused && timer.remaining() == 5 * 60)
        timer.skip()
        #expect(timer.pomodoro?.round == 2 && timer.remaining() == 25 * 60)
        #expect(heard.sounds == 0 && heard.haptics == 0)
        timer.cancel()
    }

    @Test func pausingKeepsTheStage() {
        let clock = FakeClock(), heard = Heard()
        let timer = timer(clock, heard)
        timer.startPomodoro()
        clock.elapsed = .seconds(60)
        timer.pause()
        clock.elapsed = .seconds(60 * 60)
        timer.resync()
        timer.resume()
        #expect(timer.pomodoro == Pomodoro() && timer.remaining() == 24 * 60)
        timer.cancel()
    }

    @Test func stoppingLeavesAnOrdinaryTimer() {
        let clock = FakeClock(), heard = Heard()
        let timer = timer(clock, heard)
        timer.startPomodoro()
        timer.cancel()
        #expect(!timer.isActive && timer.pomodoro == nil)
        timer.skip()
        #expect(!timer.isActive)
        // Nor does one carry over into a timer started over it.
        timer.startPomodoro()
        timer.start(minutes: 1)
        #expect(timer.pomodoro == nil)
        clock.elapsed = .seconds(60)
        timer.resync()
        #expect(!timer.isActive && heard.finishes == 1)
    }
}
