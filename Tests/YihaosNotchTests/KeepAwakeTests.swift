import EventKit
import Foundation
import Testing
@testable import YihaosNotch

/// Keep Awake's rules, with a made-up clock and nothing asked of macOS.
@MainActor
struct KeepAwakeTests {
    private final class World {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var isHeld = false
        var refuses = false
        var saved: [String: Double]?
        var starts = 0, ends = 0
    }

    private func service(_ world: World) -> KeepAwakeService {
        let service = KeepAwakeService(now: { world.now }, hold: { on in
            if on, world.refuses { return false }
            world.isHeld = on
            return true
        }, save: { world.saved = $0 })
        service.onStart = { world.starts += 1 }
        service.onEnd = { world.ends += 1 }
        return service
    }

    @Test func aClickTurnsItOnUntilTheNext() {
        let world = World(), awake = service(world)
        awake.toggle()
        #expect(awake.phase == .on(hours: nil, until: nil) && world.isHeld && world.starts == 1)
        world.now += 24 * 3600
        awake.resync()
        #expect(awake.isOn)
        awake.toggle()
        // Turned off by hand, which needs no telling.
        #expect(!awake.isOn && !world.isHeld && world.saved == nil && world.ends == 0)
    }

    @Test(arguments: KeepAwakeService.choices)
    func aTimeRunsOut(_ hours: Int) {
        let world = World(), awake = service(world)
        awake.turnOn(hours: hours)
        world.now += Double(hours) * 3600 - 1
        awake.resync()
        #expect(awake.isOn && world.isHeld)
        world.now += 1
        awake.resync()
        #expect(!awake.isOn && !world.isHeld && world.saved == nil && world.ends == 1)
    }

    @Test func anotherChoiceReplacesTheFirst() {
        let world = World(), awake = service(world)
        awake.turnOn(hours: 1)
        awake.turnOn(hours: nil)
        world.now += 2 * 3600
        awake.resync()
        #expect(awake.phase == .on(hours: nil, until: nil) && world.isHeld && world.ends == 0)
    }

    @Test func itCarriesOnAfterARestart() {
        let world = World()
        service(world).turnOn(hours: 2)
        let end = world.now + 2 * 3600
        world.now += 3600
        let again = service(world)
        again.restore(world.saved)
        #expect(again.phase == .on(hours: 2, until: end) && world.isHeld)

        service(world).turnOn()
        let untilOff = service(world)
        untilOff.restore(world.saved)
        #expect(untilOff.phase == .on(hours: nil, until: nil))
    }

    @Test func itStaysOffAfterARestartIfItWasOffOrItsTimeIsUp() {
        let world = World(), awake = service(world)
        awake.restore(nil)
        #expect(!awake.isOn)
        service(world).turnOn(hours: 1)
        world.now += 3600
        world.isHeld = false
        awake.restore(world.saved)
        #expect(!awake.isOn && !world.isHeld && world.saved == nil && world.ends == 0)
    }

    @Test func aLowBatteryEndsIt() {
        let world = World(), awake = service(world)
        awake.turnOn()
        awake.batteryChanged(onBattery: true, level: 21)
        awake.batteryChanged(onBattery: false, level: 5)
        #expect(awake.isOn)
        awake.batteryChanged(onBattery: true, level: 20)
        #expect(!awake.isOn && !world.isHeld && world.ends == 1)
        // Turned on again knowing that, it stays on as the battery goes down further.
        awake.turnOn()
        awake.batteryChanged(onBattery: true, level: 12)
        #expect(awake.isOn && world.ends == 1)
        // Charged and unplugged low again.
        awake.batteryChanged(onBattery: false, level: 14)
        awake.batteryChanged(onBattery: true, level: 14)
        #expect(!awake.isOn && world.ends == 2)
    }

    /// Turned back on below the floor: the user's own choice, which a restart keeps.
    @Test func turningItOnWithALowBatterySurvivesARestart() {
        let world = World(), awake = service(world)
        awake.batteryChanged(onBattery: true, level: 15)
        awake.turnOn(hours: 5)
        let again = service(world)
        again.restore(world.saved)
        again.batteryChanged(onBattery: true, level: 14)
        #expect(again.isOn && world.ends == 0)
        // Charged since, so the next time it gets low ends it, after a restart too.
        again.batteryChanged(onBattery: false, level: 80)
        let charged = service(world)
        charged.restore(world.saved)
        charged.batteryChanged(onBattery: true, level: 20)
        #expect(!charged.isOn && world.saved == nil && world.ends == 1)
    }

    /// On since before the battery got low, and it's low at the next launch: that's news.
    @Test func aBatteryThatGotLowMeanwhileEndsItAtLaunch() {
        let world = World(), awake = service(world)
        awake.batteryChanged(onBattery: true, level: 25)
        awake.turnOn()
        let again = service(world)
        again.restore(world.saved)
        again.batteryChanged(onBattery: true, level: 15)
        #expect(!again.isOn && world.saved == nil && world.ends == 1)
    }

    @Test func aLowBatteryIsNoNewsWhileItsOff() {
        let world = World(), awake = service(world)
        awake.batteryChanged(onBattery: true, level: 10)
        #expect(world.ends == 0)
    }

    @Test func itSaysOffIfMacOSRefuses() {
        let world = World(), awake = service(world)
        world.refuses = true
        awake.turnOn()
        #expect(!awake.isOn && world.saved == nil)
    }
}

/// "Off" in the closed notch, on a view model with nothing real behind it. Nothing here goes
/// by the clock: each test looks once the work it's about has ended.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct KeepAwakeEndedTests {
    private final class NoEvents: EventStore {
        func reset() {}
        func calendars(for entityType: EKEntityType) -> [EKCalendar] { [] }
        func predicateForEvents(withStart startDate: Date, end endDate: Date, calendars: [EKCalendar]?) -> NSPredicate {
            NSPredicate(value: false)
        }
        func events(matching predicate: NSPredicate) -> [EKEvent] { [] }
        func requestFullAccessToEvents(completion: @escaping @Sendable (Bool, (any Error)?) -> Void) {}
    }

    private let model = NotchViewModel(
        settings: .shared, nowPlaying: NowPlayingService(),
        calendar: CalendarService(store: NoEvents(), status: { .denied }), timer: TimerService(),
        convert: ConvertService(settings: .shared), agents: AgentService())

    /// The low battery's moment, which lasts until the test ends it.
    private struct LowBattery {
        private let begun = AsyncStream.makeStream(of: Void.self), over = AsyncStream.makeStream(of: Void.self)

        func wait() async {
            begun.continuation.yield()
            for await _ in over.stream { break }
        }
        func hasBegun() async { for await _ in begun.stream { break } }
        func end() { over.continuation.yield() }
    }

    /// Keep Awake ends because of a low battery, whose message stays until something replaces it.
    private func endOnLowBattery() async -> LowBattery {
        let moment = LowBattery()
        model.flash(.lowBattery(level: 20), seconds: 3600)
        model.awakeEnded(afterLowBattery: { await moment.wait() })
        await moment.hasBegun()
        return moment
    }

    @Test func itShowsOnceClosed() async {
        model.awakeEnded()
        await model.awakeEndedTask?.value
        #expect(model.transient == .awakeEnded)
    }

    @Test func theOpenPanelNeedsNoTelling() async {
        model.state = .open
        model.awakeEnded()
        await model.awakeEndedTask?.value
        #expect(model.transient == nil)
    }

    @Test func itWaitsForTheLowBattery() async {
        let moment = await endOnLowBattery()
        #expect(model.transient == .lowBattery(level: 20))
        moment.end()
        await model.awakeEndedTask?.value
        #expect(model.transient == .awakeEnded)
    }

    /// Turned back on in the panel, which has closed again by the time "Off" was due.
    @Test func turnedBackOnMeanwhileItSaysNothing() async {
        let moment = await endOnLowBattery()
        model.awakeStarted()
        moment.end()
        await model.awakeEndedTask?.value
        // Still the low battery's: "Off", however briefly, would have replaced it for good.
        #expect(model.transient == .lowBattery(level: 20))
    }

    @Test func turnedBackOnWhileShowingItGoes() async {
        model.awakeEnded()
        await model.awakeEndedTask?.value
        #expect(model.transient == .awakeEnded)
        model.awakeStarted()
        #expect(model.transient == nil)
        // Only its own message: a volume change stays.
        model.flash(.volume(level: 0.5, muted: false))
        model.awakeStarted()
        #expect(model.transient == .volume(level: 0.5, muted: false))
    }
}
