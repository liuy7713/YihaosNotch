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
        var ends = 0
    }

    private func service(_ world: World) -> KeepAwakeService {
        let service = KeepAwakeService(now: { world.now }, hold: { on in
            if on, world.refuses { return false }
            world.isHeld = on
            return true
        }, save: { world.saved = $0 })
        service.onEnd = { world.ends += 1 }
        return service
    }

    @Test func aClickTurnsItOnUntilTheNext() {
        let world = World(), awake = service(world)
        awake.toggle()
        #expect(awake.phase == .on(hours: nil, until: nil) && world.isHeld)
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
