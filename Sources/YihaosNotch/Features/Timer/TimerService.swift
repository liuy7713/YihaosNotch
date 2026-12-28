import AppKit

/// A single countdown timer, or a Pomodoro's stages one after the other. While it runs,
/// the closed notch shows it in the wings.
///
/// The deadline is on the continuous clock, which keeps counting through sleep and
/// isn't moved when the system clock is set, so a 25-minute timer lasts 25 minutes.
/// Wall time is only for the "Ends at" label, and for carrying on after the app restarts.
@MainActor
@Observable
final class TimerService {
    enum Phase: Equatable {
        case idle
        case running(end: ContinuousClock.Instant)
        case paused(remaining: TimeInterval)
    }

    private(set) var phase: Phase = .idle {
        didSet { remember() }
    }
    /// The full length, for the progress bar.
    private(set) var total: TimeInterval = 0
    /// The stage being counted down; nil for a plain timer.
    private(set) var pomodoro: Pomodoro?

    @ObservationIgnored var onFinish: (() -> Void)?
    /// The sound and haptic at the end; replaceable so tests stay quiet. The sound
    /// always plays; the haptic follows Settings' Haptic feedback.
    @ObservationIgnored var sound: () -> Void = { NSSound(named: "Glass")?.play() }
    @ObservationIgnored var haptic: () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
    @ObservationIgnored var hapticsEnabled: () -> Bool = { true }
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let date: () -> Date
    @ObservationIgnored private let save: ([String: Double]?) -> Void
    @ObservationIgnored private var fireTimer: Timer?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(now: @escaping () -> ContinuousClock.Instant = { .now }, date: @escaping () -> Date = { .now },
         save: @escaping ([String: Double]?) -> Void = { _ in }) {
        self.now = now
        self.date = date
        self.save = save
        // Run-loop timers don't count time spent asleep, so a timer that should have
        // ended during sleep would fire late. Re-check on wake and on clock changes.
        let resync: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { self.resync() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: resync)))
        observers.append((NotificationCenter.default, NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main, using: resync)))
    }

    /// Longest timer: three hours, the custom tile's last stop. Past an hour the wings
    /// show "1h 30" (see `compactCountdownText`), as narrow as "mm:ss".
    nonisolated static let maxMinutes = 180

    var isActive: Bool { phase != .idle }

    var isPaused: Bool {
        if case .paused = phase { true } else { false }
    }

    func remaining() -> TimeInterval {
        switch phase {
        case .idle: 0
        case .running(let end): max(Self.seconds(end - now()), 0)
        case .paused(let remaining): remaining
        }
    }

    func start(minutes: Int) {
        pomodoro = nil
        begin(minutes: minutes)
    }

    func startPomodoro() { begin(Pomodoro()) }

    /// On to the next stage now, without the sound: the user is right there.
    func skip() {
        if let pomodoro { begin(pomodoro.next) }
    }

    private func begin(_ stage: Pomodoro) {
        pomodoro = stage
        begin(minutes: stage.minutes)
    }

    private func begin(minutes: Int) {
        total = TimeInterval(min(max(minutes, 1), Self.maxMinutes) * 60)
        run(for: total)
    }

    func pause() {
        guard case .running = phase else { return }
        phase = .paused(remaining: remaining())
        fireTimer?.invalidate()
    }

    func resume() {
        guard case .paused(let remaining) = phase else { return }
        run(for: remaining)
    }

    func addMinute() {
        let cap = TimeInterval(Self.maxMinutes * 60)
        let added = min(remaining() + 60, cap)
        total = max(total, added)
        switch phase {
        case .running: run(for: added)
        case .paused: phase = .paused(remaining: added)
        case .idle: break
        }
    }

    func cancel() {
        fireTimer?.invalidate()
        phase = .idle
        pomodoro = nil
    }

    /// Finishes a timer whose end has passed, or re-arms the one-shot for the time left.
    func resync() {
        guard case .running(let end) = phase else { return }
        let left = Self.seconds(end - now())
        if left <= 0 { finish() } else { arm(in: left) }
        // The clock may have been set, which moves the time of day it ends at.
        if isActive { remember() }
    }

    // MARK: Across a restart

    /// One that ended this long ago or less, while the app was closed, is still news.
    nonisolated static let stillNews: TimeInterval = 5 * 60

    /// Carries on from before the app quit or crashed. Nothing starts again long after its
    /// time was up.
    func restore(_ saved: [String: Double]?) {
        guard !isActive, let saved else { return }
        let longest = TimeInterval(Self.maxMinutes * 60)
        guard let length = saved[Key.total], length > 0, length <= longest else { return save(nil) }
        var pomodoro: Pomodoro?
        if saved[Key.stage] != nil || saved[Key.round] != nil {
            guard let stage = saved[Key.stage].flatMap(Int.init(exactly:)), let round = saved[Key.round].flatMap(Int.init(exactly:)),
                  let place = Pomodoro(stage: stage, round: round) else { return save(nil) }
            pomodoro = place
        }
        if let remaining = saved[Key.remaining], remaining > 0 {
            (total, self.pomodoro) = (length, pomodoro)
            phase = .paused(remaining: min(remaining, length))
        } else if let end = saved[Key.end] {
            let left = end - date().timeIntervalSince1970
            guard left > -Self.stillNews else { return save(nil) }
            (total, self.pomodoro) = (length, pomodoro)
            // (Never longer than it was, should the clock have been set back.)
            run(for: min(max(left, 0), length))
            if left <= 0 { finish() }
        } else {
            save(nil)
        }
    }

    private func remember() {
        var saved = [Key.total: total]
        switch phase {
        case .idle: return save(nil)
        case .running: saved[Key.end] = date().timeIntervalSince1970 + remaining()
        case .paused(let remaining): saved[Key.remaining] = remaining
        }
        saved[Key.stage] = pomodoro.map { Double($0.stage.rawValue) }
        saved[Key.round] = pomodoro.map { Double($0.round) }
        save(saved)
    }

    private enum Key {
        static let end = "end", remaining = "remaining", total = "total", stage = "stage", round = "round"
    }

    private func run(for seconds: TimeInterval) {
        phase = .running(end: now() + .milliseconds(Int64((seconds * 1000).rounded())))
        arm(in: seconds)
    }

    private func arm(in seconds: TimeInterval) {
        fireTimer?.invalidate()
        // A one-shot timer at the end: nothing ticks while the countdown runs; the views
        // that show it schedule their own once-a-second redraw while visible.
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { self.finish() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        fireTimer = timer
    }

    private func finish() {
        guard isActive else { return }
        fireTimer?.invalidate()
        phase = .idle
        sound()
        if hapticsEnabled() { haptic() }
        // A Pomodoro carries on: the wings change to the next stage, so no "Done". One
        // that ended while the Mac slept starts the next stage on waking, in full.
        if let pomodoro {
            begin(pomodoro.next)
        } else {
            onFinish?()
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

extension TimeInterval {
    /// 754 → "12:34", 5400 → "1:30:00". Rounds up, so a timer shows 0:00 only when
    /// it's done. An hour exactly is still "60:00", as the 60-minute preset starts.
    var countdownText: String {
        let total = Int(self.rounded(.up))
        guard total > 3600 else { return String(format: "%d:%02d", total / 60, total % 60) }
        return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
    }

    /// For the wings and the header, which have room for "mm:ss" only: past an hour,
    /// "1h 30", with the minutes rounded up so it never reads less than what's left.
    var compactCountdownText: String {
        let total = Int(self.rounded(.up))
        guard total > 3600 else { return countdownText }
        let minutes = (total + 59) / 60
        return String(format: "%dh %02d", minutes / 60, minutes % 60)
    }
}
