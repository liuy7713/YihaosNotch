import AppKit
import IOKit.pwr_mgt

/// Keeps the Mac and its screen from going to sleep by themselves: until it's turned off,
/// or for a few hours. It's remembered, so a restart or an update doesn't end it early.
///
/// The end is a time of day rather than a stretch of the continuous clock (compare
/// `TimerService`), as it has to mean the same after a restart.
@MainActor
@Observable
final class KeepAwakeService {
    enum Phase: Equatable {
        case off
        /// `hours` is what was chosen, for the menu's tick; nil is until it's turned off.
        case on(hours: Int?, until: Date?)
    }

    private(set) var phase: Phase = .off

    var isOn: Bool { phase != .off }
    var until: Date? {
        if case .on(_, let until) = phase { until } else { nil }
    }

    /// The times the menu offers.
    nonisolated static let choices = [1, 2, 5]
    /// On battery, it turns itself off here, so one that's forgotten can't drain it.
    nonisolated static let batteryFloor = 20

    /// It was turned on, or on for a new time.
    @ObservationIgnored var onStart: (() -> Void)?
    /// It turned itself off: the time ran out, or the battery got low.
    @ObservationIgnored var onEnd: (() -> Void)?

    @ObservationIgnored private let now: () -> Date
    /// Holds the screen awake, or lets it go; false if macOS wouldn't.
    @ObservationIgnored private let hold: (Bool) -> Bool
    @ObservationIgnored private let save: ([String: Double]?) -> Void
    @ObservationIgnored private var endTimer: Timer?
    /// On battery at the floor or under it, where being on is the user's own choice.
    @ObservationIgnored private var isBatteryLow = false
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(now: @escaping () -> Date = { .now },
         hold: ((Bool) -> Bool)? = nil,
         save: @escaping ([String: Double]?) -> Void) {
        self.now = now
        let assertion = ScreenAwakeAssertion()
        self.hold = hold ?? { assertion.hold($0) }
        self.save = save
        // Run-loop timers don't count time spent asleep (a closed lid still sleeps), and
        // the clock can be set.
        let resync: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.resync() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: resync)))
        observers.append((NotificationCenter.default, NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main, using: resync)))
    }

    isolated deinit {
        for observer in observers { observer.center.removeObserver(observer.token) }
        endTimer?.invalidate()
    }

    /// Carries on from before the app last quit, if it was on and its time isn't up.
    func restore(_ saved: [String: Double]?) {
        guard let saved else { return }
        // Turned on with the battery already low: still low, that isn't news now.
        isBatteryLow = saved[Key.low] != nil
        guard let end = saved[Key.until] else { return turnOn() }
        let until = Date(timeIntervalSince1970: end)
        guard until > now() else { return save(nil) }
        turnOn(hours: saved[Key.hours].flatMap(Int.init(exactly:)), until: until)
    }

    func toggle() { isOn ? turnOff() : turnOn() }

    /// For so many hours from now, or until it's turned off.
    func turnOn(hours: Int? = nil) {
        turnOn(hours: hours, until: hours.map { now().addingTimeInterval(Double($0) * 3600) })
    }

    /// For a moment only, to see it end (`--preview-awake SECONDS`).
    func turnOn(seconds: Double) { turnOn(hours: nil, until: now().addingTimeInterval(seconds)) }

    private func turnOn(hours: Int?, until: Date?) {
        guard hold(true) else { return turnOff() }
        phase = .on(hours: hours, until: until)
        remember()
        onStart?()
        resync()
    }

    private func remember() {
        guard case .on(let hours, let until) = phase else { return save(nil) }
        var saved: [String: Double] = [:]
        saved[Key.until] = until?.timeIntervalSince1970
        saved[Key.hours] = hours.map(Double.init)
        saved[Key.low] = isBatteryLow ? 1 : nil
        save(saved)
    }

    func turnOff() {
        endTimer?.invalidate()
        endTimer = nil
        _ = hold(false)
        phase = .off
        remember()
    }

    /// The battery's state, whenever it changes. Only getting low ends it: turned on again
    /// after that, it's on because the user wants it on, after a restart too, until the
    /// battery has been charged and gets low again.
    func batteryChanged(onBattery: Bool, level: Int) {
        let isLow = onBattery && level <= Self.batteryFloor
        guard isLow != isBatteryLow else { return }
        isBatteryLow = isLow
        if isLow { end() } else if isOn { remember() }
    }

    /// Ends it if its time has passed, or re-arms the one-shot for the time left.
    func resync() {
        endTimer?.invalidate()
        endTimer = nil
        guard let until else { return }
        let left = until.timeIntervalSince(now())
        guard left > 0 else { return end() }
        let timer = Timer(timeInterval: left, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resync() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
    }

    private func end() {
        guard isOn else { return }
        turnOff()
        onEnd?()
    }

    private enum Key {
        static let until = "until", hours = "hours", low = "low"
    }
}

/// The request to macOS itself. It covers the Mac too: while the screen may not turn off,
/// the Mac doesn't go to sleep by itself. macOS drops it if the app quits or crashes.
/// Closing a MacBook's lid, choosing Sleep and locking the screen work as ever.
@MainActor
private final class ScreenAwakeAssertion {
    private var id: IOPMAssertionID?

    func hold(_ on: Bool) -> Bool {
        if on, id == nil {
            var new = IOPMAssertionID(0)
            guard IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                              IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                              "Keep Awake is on" as CFString, &new) == kIOReturnSuccess
            else { return false }
            id = new
        } else if !on, let held = id {
            IOPMAssertionRelease(held)
            id = nil
        }
        return true
    }
}
