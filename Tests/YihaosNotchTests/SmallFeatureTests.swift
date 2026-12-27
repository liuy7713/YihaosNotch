import EventKit
import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import YihaosNotch

/// A timer carries on after the app restarts.
@MainActor
struct TimerRestoreTests {
    /// Both clocks, and what a quit leaves behind.
    private final class Mac {
        let start = ContinuousClock.now
        var elapsed: TimeInterval = 0
        /// How far the clock on the wall was moved by hand.
        var set: TimeInterval = 0
        var saved: [String: Double]?
        var sounds = 0, finishes = 0

        @MainActor func launch() -> TimerService {
            let timer = TimerService(now: { self.start + .milliseconds(Int64(self.elapsed * 1000)) },
                                     date: { Date(timeIntervalSince1970: 1_000_000 + self.elapsed + self.set) },
                                     save: { self.saved = $0 })
            timer.sound = { self.sounds += 1 }
            timer.haptic = {}
            timer.onFinish = { self.finishes += 1 }
            return timer
        }

        /// The app is closed for a while: only what was saved is left.
        @MainActor func relaunch(after seconds: TimeInterval = 0) -> TimerService {
            elapsed += seconds
            let timer = launch()
            timer.restore(saved)
            return timer
        }
    }

    private func isClose(_ a: TimeInterval, _ b: TimeInterval) -> Bool { abs(a - b) < 0.01 }

    @Test func carriesOnWhereItWouldHaveBeen() {
        let mac = Mac()
        mac.launch().start(minutes: 30)
        let timer = mac.relaunch(after: 600)
        #expect(isClose(timer.remaining(), 20 * 60) && timer.total == 30 * 60 && timer.pomodoro == nil)
        timer.addMinute()
        #expect(isClose(mac.relaunch(after: 60).remaining(), 20 * 60))
        timer.cancel()
        #expect(mac.saved == nil && !mac.relaunch().isActive)
        #expect(mac.sounds == 0)
    }

    @Test func aPausedOneStaysPaused() {
        let mac = Mac()
        let timer = mac.launch()
        timer.start(minutes: 10)
        mac.elapsed = 60
        timer.pause()
        let again = mac.relaunch(after: 86_400)
        #expect(again.isPaused && isClose(again.remaining(), 9 * 60))
        again.addMinute()
        #expect(isClose(mac.relaunch().remaining(), 10 * 60))
        again.resume()
        #expect(!mac.relaunch().isPaused)
        again.cancel()
    }

    @Test func aPomodoroKeepsItsRound() {
        let mac = Mac()
        let timer = mac.launch()
        timer.startPomodoro()
        timer.skip()
        timer.skip()
        let again = mac.relaunch(after: 60)
        #expect(again.pomodoro == timer.pomodoro && again.pomodoro?.round == 2)
        #expect(isClose(again.remaining(), 24 * 60))
        timer.cancel()
        again.cancel()
    }

    /// Just missed is still news; hours later it isn't.
    @Test func oneThatEndedWhileClosedIsSaidOnlyWhenRecent() {
        let mac = Mac()
        mac.launch().start(minutes: 1)
        let soon = mac.relaunch(after: 180)
        #expect(!soon.isActive && mac.finishes == 1 && mac.sounds == 1 && mac.saved == nil)

        soon.start(minutes: 1)
        let later = mac.relaunch(after: 3600)
        #expect(!later.isActive && mac.finishes == 1 && mac.saved == nil)

        // A Pomodoro goes on to its break, as after sleep.
        later.startPomodoro()
        let pomodoro = mac.relaunch(after: 26 * 60)
        #expect(pomodoro.pomodoro?.stage == .shortBreak && pomodoro.remaining() == 5 * 60)
        pomodoro.cancel()
        later.startPomodoro()
        #expect(!mac.relaunch(after: 5 * 3600).isActive)
        later.cancel()
    }

    @Test func followsTheClockWhenItIsSet() {
        let mac = Mac()
        let timer = mac.launch()
        timer.start(minutes: 30)
        // Set an hour ahead while running: told, so the end moves along.
        mac.set = 3600
        timer.resync()
        #expect(isClose(mac.relaunch(after: 60).remaining(), 29 * 60))
        // Set back while closed: never longer than it was.
        mac.set = 0
        #expect(isClose(mac.relaunch().remaining(), 30 * 60))
        timer.cancel()
    }

    @Test(arguments: [
        [:], ["end": 2_000_000], ["total": 60], ["total": -5, "end": 1_000_030], ["total": 1e9, "end": 1_000_030],
        ["total": .nan, "end": 1_000_030], ["total": 60, "end": .nan], ["total": 60, "remaining": -1],
    ] as [[String: Double]])
    func nonsenseStartsNothing(saved: [String: Double]) {
        let mac = Mac()
        mac.saved = saved
        #expect(!mac.relaunch().isActive && mac.saved == nil && mac.finishes == 0)
    }

    /// Every stage there is, in the order they come, and nothing else.
    @Test func aPomodoroThatCannotBeStartsNothing() throws {
        var stage = Pomodoro(), real: [Pomodoro] = []
        repeat { real.append(stage); stage = stage.next } while stage != Pomodoro()
        #expect(real.count == 8)
        for number in -1...3 { for round in -1...6 {
            let found = Pomodoro(stage: number, round: round)
            #expect((found != nil) == real.contains { $0.stage.rawValue == number && $0.round == round }, "\(number), \(round)")
            let mac = Mac()
            mac.saved = ["total": 300, "remaining": 200, "stage": Double(number), "round": Double(round)]
            let timer = mac.relaunch()
            #expect(timer.isActive == (found != nil) && timer.pomodoro == found && (mac.saved != nil) == timer.isActive)
        } }
        for odd in [["stage": 1], ["round": 2], ["stage": 0.5, "round": 1], ["stage": .nan, "round": 1], ["stage": 0, "round": .infinity]] as [[String: Double]] {
            let mac = Mac()
            mac.saved = odd.merging(["total": 300, "remaining": 200]) { $1 }
            #expect(!mac.relaunch().isActive && mac.saved == nil, "\(odd)")
        }
    }
}

/// "Done" is for someone who's there.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TimerDoneWaitsTests {
    private final class NoEvents: EventStore {
        func reset() {}
        func calendars(for entityType: EKEntityType) -> [EKCalendar] { [] }
        func predicateForEvents(withStart startDate: Date, end endDate: Date, calendars: [EKCalendar]?) -> NSPredicate {
            NSPredicate(value: false)
        }
        func events(matching predicate: NSPredicate) -> [EKEvent] { [] }
        func requestFullAccessToEvents(completion: @escaping @Sendable (Bool, (any Error)?) -> Void) {}
    }

    @Test func itsMinuteStartsOnceTheUserIsBack() async throws {
        let model = NotchViewModel(
            settings: .shared, nowPlaying: NowPlayingService(),
            calendar: CalendarService(store: NoEvents(), status: { .denied }), timer: TimerService(),
            convert: ConvertService(settings: .shared), agents: AgentService())
        // Away for an hour, looked at every five seconds.
        var idle: TimeInterval = 100
        var waits: [Double] = []
        model.showTimerDone(idle: { idle }) { seconds in
            waits.append(seconds)
            if waits.count == 720 { idle = 0 }
            await Task.yield()
        }
        #expect(model.activity == .timerDone)
        #expect(try await eventually { model.activity != .timerDone })
        #expect(waits.count == 721 && waits.last == 60 && waits.dropLast().allSatisfy { $0 == 5 })
        // Gone just as the timer ended: that minute doesn't count, the one after they're back does.
        idle = 2
        waits = []
        model.showTimerDone(idle: { idle }) { seconds in
            waits.append(seconds)
            idle = waits.count < 4 ? idle + seconds : 0
            await Task.yield()
        }
        #expect(try await eventually { model.activity != .timerDone })
        #expect(waits == [60, 5, 5, 5, 60])
        // Opening the notch ends it, wherever that has got to.
        model.showTimerDone(idle: { 100 }) { _ in try? await Task.sleep(for: .milliseconds(5)) }
        model.acknowledgeTimerDone()
        #expect(model.activity != .timerDone)
    }

    /// Nothing is being counted, so it gives way to what's going on.
    @Test func aPausedTimerHidesNothing() {
        func pick(playing: Bool = false, event: LiveActivity? = nil, holding: Int = 0) -> LiveActivity? {
            NotchViewModel.prioritise(transient: nil, timerRunning: false, timerPaused: true, hasTrack: true,
                                      isPlaying: playing, recentlyPlayed: true, event: event, holding: holding)
        }
        let event = LiveActivity.event(id: "e", title: "Standup", start: .distantFuture, color: .blue)
        #expect(pick(playing: true) == .music)
        #expect(pick(event: event) == event)
        #expect(pick() == .timer && pick(holding: 2) == .timer)
    }
}

struct BatteryTextTests {
    @Test func saysHowLongIsLeft() {
        func say(_ state: PowerState, input: Double? = nil, charger: Int? = nil, left: Int? = nil, low: Bool = false) -> String {
            BatteryService.description(state, input: input, charger: charger, minutesLeft: left, lowPower: low)
        }
        #expect(say(.battery) == "On battery")
        #expect(say(.battery, left: 251) == "On battery, about 4 h 10 min left")
        #expect(say(.battery, left: 48, low: true) == "On battery, about 50 min left. Low Power Mode is on")
        #expect(say(.charging, input: 41.7, charger: 65, left: 118) == "Charging at 42 W from a 65 W charger, full in about 2 h")
        #expect(say(.charging) == "Charging")
        #expect(say(.charged, charger: 96) == "Fully charged, on a 96 W charger")
        #expect(say(.pluggedIn) == "Plugged in, not charging")
        #expect(BatteryService.durationText(minutes: 7) == "7 min" && BatteryService.durationText(minutes: 58) == "1 h")
    }

    /// macOS gives -1 while it's working it out, 0 for the one that doesn't apply, and 65535
    /// on some Macs for no idea.
    @Test func saysNothingWhenMacOSDoesNotKnow() {
        func left(_ pluggedIn: Bool, _ charging: Bool, _ empty: Int?, _ full: Int?) -> Int? {
            BatteryService.minutesLeft(pluggedIn: pluggedIn, charging: charging, toEmpty: empty, toFull: full)
        }
        #expect(left(false, false, 200, 0) == 200 && left(true, true, 0, 45) == 45)
        #expect(left(false, false, -1, 30) == nil && left(true, true, 90, -1) == nil)
        #expect(left(true, false, 90, 90) == nil && left(false, false, nil, nil) == nil && left(false, false, 65_535, 0) == nil)
    }
}

@MainActor
struct NextEventTests {
    private let days = (0..<4).map { Date(timeIntervalSince1970: Double($0) * 86_400) }

    private func item(_ id: String, day: Int, hour: Double, hours: Double = 1, allDay: Bool = false) -> CalendarItem {
        let start = days[day].addingTimeInterval(hour * 3600)
        return CalendarItem(id: id, calendarURL: nil, title: id, start: start, end: start.addingTimeInterval(hours * 3600),
                            isAllDay: allDay, location: nil, color: .red, meeting: nil)
    }

    private func next(at hour: Double, _ byDay: [Int: [CalendarItem]]) -> String? {
        CalendarService.nextAfterToday(days: days, now: days[0].addingTimeInterval(hour * 3600)) { day in
            byDay[days.firstIndex(of: day)!] ?? []
        }.map { "\(days.firstIndex(of: $0.day)!) \($0.item.id)" }
    }

    @Test func onlyOnceTodayIsOver() {
        let week = [0: [item("standup", day: 0, hour: 9)], 2: [item("review", day: 2, hour: 14)]]
        #expect(next(at: 8, week) == nil && next(at: 9.5, week) == nil)
        #expect(next(at: 10, week) == "2 review")
        #expect(next(at: 10, [0: week[0]!]) == nil && next(at: 10, [:]) == nil)
    }

    @Test func leavesOutWhatHasNoTimeOrOnlyCarriesOn() {
        let late = item("night train", day: 0, hour: 23, hours: 8)
        #expect(next(at: 12, [0: [item("holiday", day: 0, hour: 0, hours: 24, allDay: true)],
                              1: [item("birthday", day: 1, hour: 0, hours: 24, allDay: true), item("dentist", day: 1, hour: 9)]])
            == "1 dentist")
        // Still to come today, and tomorrow it isn't new.
        #expect(next(at: 12, [0: [late], 1: [late, item("lunch", day: 1, hour: 12)]]) == nil)
    }
}

struct UpdateDueTests {
    @Test func looksAgainAfterARestartWhenSomethingWasFound() {
        let now = Date(timeIntervalSince1970: 1_000_000), current = AppVersion("1.16.0")
        func due(hoursAgo: Double, launched: Bool = true, found: String? = nil) -> Bool {
            UpdateService.isDue(now: now, last: now.addingTimeInterval(-hoursAgo * 3600), justLaunched: launched,
                                found: found, current: current)
        }
        #expect(due(hoursAgo: 24) && due(hoursAgo: 25, launched: false))
        #expect(!due(hoursAgo: 1))
        // From when the clock was wrong: not waited for.
        #expect(due(hoursAgo: -1, launched: false) && due(hoursAgo: -90_000, launched: false))
        #expect(due(hoursAgo: 0.1, found: "1.17.0"))
        // Only once a launch, and not after it was installed.
        #expect(!due(hoursAgo: 1, launched: false, found: "1.17.0"))
        #expect(!due(hoursAgo: 1, found: "1.16.0") && !due(hoursAgo: 1, found: "nonsense"))
    }
}

struct MoreMeetingLinkTests {
    @Test(arguments: [
        ("https://whereby.com/yihao-room", MeetingLink.Provider.whereby, "https://whereby.com/yihao-room"),
        ("https://acme.whereby.com/standup?x=1", .whereby, "https://acme.whereby.com/standup?x=1"),
        ("http://meet.jit.si/OurStandup", .jitsi, "https://meet.jit.si/OurStandup"),
        ("https://facetime.apple.com/join#v=1&p=abc&k=def", .faceTime, "https://facetime.apple.com/join#v=1&p=abc&k=def"),
    ])
    func findsTheRoom(text: String, provider: MeetingLink.Provider, url: String) throws {
        let link = try #require(MeetingLink.find(in: "Join: \(text)"))
        #expect(link.provider == provider && link.url.absoluteString == url)
    }

    @Test(arguments: [
        "https://whereby.com", "https://whereby.com/information/tos", "https://whereby.com/pricing", "https://www.whereby.com/x",
        "https://evilwhereby.com/room", "https://meet.jit.si/", "https://meet.jit.si.evil.com/room", "https://jitsi.org/meet",
        "https://facetime.apple.com/join", "https://facetime.apple.com.evil.com/join#k=1", "https://facetime.apple.com/#k=1",
    ])
    func ignoresWhatIsNotARoom(text: String) {
        #expect(MeetingLink.find(in: text) == nil)
    }

    /// Only FaceTime needs what's after the #.
    @Test func othersStillLoseTheirFragment() throws {
        #expect(try #require(MeetingLink.find(in: "https://zoom.us/j/1#x")).url.absoluteString == "https://zoom.us/j/1")
    }
}

@MainActor
struct BlockedPlayersTests {
    @Test func looksOnceAtATimeAndAgainLater() async {
        let looks = Mutex(0), answers = DispatchSemaphore(value: 0)
        let blocked = BlockedPlayers {
            answers.wait()
            return looks.withLock { $0 += 1; return $0 == 1 ? [.spotify] : [] }
        }
        // macOS hasn't answered, and Settings comes to the front twice more.
        let first = blocked.look()
        blocked.look()
        blocked.look()
        #expect(blocked.players.isEmpty)
        answers.signal()
        await first.value
        #expect(blocked.players == [.spotify] && looks.withLock { $0 } == 1)
        // Allowed since.
        answers.signal()
        await blocked.look().value
        #expect(blocked.players.isEmpty && looks.withLock { $0 } == 2)
    }
}
