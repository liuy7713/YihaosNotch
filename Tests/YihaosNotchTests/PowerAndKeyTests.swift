import AppKit
import Testing
@testable import YihaosNotch

/// What a new battery reading shows in the notch.
struct PowerEventTests {
    private func event(_ old: (Int, Bool), _ new: (Int, Bool), sinceUnplugged: Double = 3600) -> LiveActivity? {
        BatteryService.event(from: (old.0, old.1), to: (new.0, new.1), sinceUnplugged: sinceUnplugged)
    }

    @Test(arguments: [(21, 20), (25, 19), (11, 10), (30, 5)])
    func crossingALowLevelShows(_ from: Int, _ to: Int) {
        #expect(event((from, false), (to, false)) == .lowBattery(level: to))
    }

    /// Already under it, between the two, or going up.
    @Test(arguments: [(20, 19), (19, 11), (10, 9), (50, 21), (19, 20), (20, 20)])
    func otherwiseItDoesnt(_ from: Int, _ to: Int) {
        #expect(event((from, false), (to, false)) == nil)
    }

    @Test func notWhilePluggedIn() {
        #expect(event((21, true), (20, true)) == nil)
        // Unplugged as it crossed.
        #expect(event((21, true), (20, false)) == .lowBattery(level: 20))
    }

    @Test func pluggingInShowsAndUnpluggingDoesnt() {
        #expect(event((50, false), (50, true)) == .charging(level: 50))
        #expect(event((50, true), (50, false)) == nil)
        #expect(event((50, true), (51, true)) == nil)
    }

    /// A loose cable drops out and comes back every few seconds.
    @Test func comingBackWithinFiveSecondsDoesnt() {
        #expect(event((50, false), (50, true), sinceUnplugged: 4.9) == nil)
        #expect(event((21, false), (20, true), sinceUnplugged: 1) == nil)
        #expect(event((50, false), (50, true), sinceUnplugged: 5) == .charging(level: 50))
    }
}

/// Which volume and brightness keys are kept from macOS. The keys are made up and handed
/// over directly: no event is posted, nothing listens for any, and no volume changes.
@MainActor
struct SwallowedKeyTests {
    @MainActor
    private final class World {
        var canShow = true
        /// The output's volume, or the screen's brightness, can be set.
        var works = true
        var steps: [Float] = []
        lazy var keys = MediaKeyController(adjust: { [unowned self] _, step in
            if works { steps.append(step) }
            return works
        })

        init() { keys.canShowHUD = { [unowned self] in canShow } }

        func press(_ code: MediaKey.Code, again: Bool = false, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            keys.handle(MediaKey(code: code, isDown: true, isRepeat: again, modifiers: flags.rawValue))
        }
        func release(_ code: MediaKey.Code) -> Bool {
            keys.handle(MediaKey(code: code, isDown: false, isRepeat: false, modifiers: 0))
        }
    }

    @Test func aHandledKeyIsKeptWithItsRelease() {
        let world = World()
        #expect(world.press(.soundUp))
        #expect(world.release(.soundUp))
        // Its press was macOS's, or there was none.
        #expect(!world.release(.soundUp))
    }

    /// macOS never sees half a key press, whatever changes while it's down.
    @Test func aReleaseFollowsItsPress() {
        let world = World()
        #expect(world.press(.soundUp))
        world.canShow = false
        #expect(world.release(.soundUp))
        #expect(!world.press(.soundUp))
        world.canShow = true
        #expect(!world.release(.soundUp))
    }

    @Test func keysAreMacOSsWhenTheNotchCantShowOrDoIt() {
        let world = World()
        world.canShow = false
        #expect(!world.press(.brightnessUp))
        #expect(world.steps.isEmpty)
        world.canShow = true
        world.works = false
        #expect(!world.press(.mute))
        #expect(!world.release(.mute))
    }

    @Test func repeatsFollowTheFirstPress() {
        let world = World()
        #expect(world.press(.soundDown))
        world.canShow = false
        #expect(world.press(.soundDown, again: true))
        #expect(world.steps.count == 2)
        // Another key's repeats, whose press went to macOS.
        #expect(!world.press(.soundUp, again: true))
        #expect(world.steps.count == 2)
    }

    /// Held down, mute would flicker.
    @Test func muteTakesNoRepeats() {
        let world = World()
        #expect(world.press(.mute))
        #expect(world.press(.mute, again: true))
        #expect(world.steps.count == 1)
    }

    @Test func optionAloneIsMacOSsAndWithShiftIsAQuarterStep() {
        let world = World()
        #expect(!world.press(.soundUp, .option))
        #expect(world.press(.soundUp, [.option, .shift]))
        #expect(world.press(.soundUp, .shift))
        #expect(world.steps == [Float(1) / 64, Float(1) / 16])
    }
    /// Mirroring the screen, dimming an external one, or another app's shortcut.
    @Test(arguments: [NSEvent.ModifierFlags.command, .control, [.control, .option, .shift], [.command, .shift]])
    func withCommandOrControlTheyAreMacOSs(_ flags: NSEvent.ModifierFlags) {
        let world = World()
        #expect(!world.press(.brightnessDown, flags))
        #expect(!world.release(.brightnessDown))
        #expect(!world.press(.soundDown, flags))
        #expect(world.steps.isEmpty)
        // What macOS adds to these keys by itself changes nothing.
        #expect(world.press(.brightnessDown, [.function, .capsLock]))
    }

    private nonisolated static let macOSs: [NSEvent.ModifierFlags] = [.command, .control, .option]

    /// Kept from the press to the release, but with a modifier it changes nothing meanwhile.
    @Test(arguments: [MediaKey.Code.soundUp, .soundDown, .brightnessUp, .brightnessDown, .mute], macOSs)
    func aModifierAddedToAHeldKeyLeavesItTheApps(_ code: MediaKey.Code, _ flags: NSEvent.ModifierFlags) {
        let world = World()
        #expect(world.press(code))
        #expect(world.press(code, again: true, flags))
        #expect(world.steps.count == 1)
        // Let go of again.
        #expect(world.press(code, again: true))
        let steps = code == .mute ? 1 : 2
        #expect(world.steps.count == steps)
        #expect(world.release(code))
        #expect(!world.release(code))
    }

    @Test(arguments: [MediaKey.Code.soundUp, .soundDown, .brightnessUp, .brightnessDown, .mute], macOSs)
    func aModifierLetGoOfDuringMacOSsKeyLeavesItMacOSs(_ code: MediaKey.Code, _ flags: NSEvent.ModifierFlags) {
        let world = World()
        #expect(!world.press(code, flags))
        #expect(!world.press(code, again: true))
        #expect(!world.release(code))
        #expect(world.steps.isEmpty)
    }

    @Test func aHeldKeyCanChangeToQuarterStepsAndBack() {
        let world = World()
        #expect(world.press(.soundUp))
        #expect(world.press(.soundUp, again: true, [.option, .shift]))
        #expect(world.press(.soundUp, again: true))
        let steps: [Float] = [1 / 16, 1 / 64, 1 / 16]
        #expect(world.steps == steps)
        #expect(world.release(.soundUp))
    }

    /// The pointer moved to another screen, say, or the headphones were unplugged.
    @Test func aHeldKeyThatStopsWorkingStaysTheApps() {
        let world = World()
        #expect(world.press(.brightnessUp))
        world.works = false
        #expect(world.press(.brightnessUp, again: true))
        #expect(world.release(.brightnessUp))
    }

    /// Its press is macOS's, so its release is too.
    @Test func aMissedReleaseDoesntHoldTheNextPress() {
        let world = World()
        #expect(world.press(.soundUp))
        #expect(!world.press(.soundUp, .command))
        #expect(!world.release(.soundUp))
    }
}

struct ControlPermissionTests {
    @Test(arguments: [(15, 7, "Accessibility"), (26, 6, "Accessibility"), (27, 0, "Device Control and Data Access"),
                      (27, 2, "Device Control and Data Access"), (27, 3, "System & App Protection Override"),
                      (28, 0, "System & App Protection Override")])
    func isCalledWhatSystemSettingsCallsIt(_ major: Int, _ minor: Int, _ name: String) {
        #expect(ControlPermission.name(on: .init(majorVersion: major, minorVersion: minor, patchVersion: 0)) == name)
    }
}
