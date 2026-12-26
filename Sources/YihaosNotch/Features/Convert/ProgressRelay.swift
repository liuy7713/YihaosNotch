import Foundation
import os

/// Hands how far a conversion has got to the main actor, ten times a second at most: a
/// converter can say so hundreds of times. Whatever comes in between is replaced by what
/// comes after it, and the last word always gets through. A file finishing goes at once.
/// Never goes backwards.
final class ProgressRelay: Sendable {
    /// Between ordinary updates.
    static let interval: Duration = .milliseconds(100)

    /// How many files are done, and how much of the next one.
    private struct Progress {
        var done = 0
        var fraction = 0.0

        func isBehind(_ other: Progress) -> Bool { (done, fraction) < (other.done, other.fraction) }
    }

    private struct State {
        var latest = Progress()
        /// What the main actor was last given, and when.
        var given = Progress()
        var givenAt: ContinuousClock.Instant?
        /// On its way to the main actor, where it picks up the latest.
        var isSending = false
        /// Held back until it's time.
        var isWaiting = false
    }

    private enum Step {
        case send, wait(Duration)
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> ContinuousClock.Instant
    private let pause: @Sendable (Duration) async -> Void
    private let give: @MainActor (Int, Double) -> Void

    /// `now` and `pause` are for tests.
    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         give: @escaping @MainActor (Int, Double) -> Void) {
        self.now = now
        self.pause = pause
        self.give = give
    }

    /// Called from wherever the work is.
    func report(_ done: Int, _ fraction: Double) {
        let new = Progress(done: done, fraction: fraction.isFinite ? min(max(fraction, 0), 1) : 0)
        let now = now()
        take(state.withLock { state in
            guard state.latest.isBehind(new) else { return nil }
            let finishedOne = new.done > state.latest.done
            state.latest = new
            return Self.next(&state, at: now, urgent: finishedOne)
        })
    }

    private static func next(_ state: inout State, at now: ContinuousClock.Instant, urgent: Bool = false) -> Step? {
        guard !state.isSending, state.given.isBehind(state.latest) else { return nil }
        let left = state.givenAt.map { interval - (now - $0) } ?? .zero
        if urgent || left <= .zero {
            state.isSending = true
            return .send
        }
        guard !state.isWaiting else { return nil }
        state.isWaiting = true
        return .wait(left)
    }

    private func take(_ step: Step?) {
        switch step {
        case .send:
            Task { @MainActor in send() }
        case .wait(let left):
            Task {
                await pause(left)
                let now = now()
                take(state.withLock { state in
                    state.isWaiting = false
                    return Self.next(&state, at: now)
                })
            }
        case nil: break
        }
    }

    @MainActor private func send() {
        let now = now()
        let latest = state.withLock { state in
            state.isSending = false
            state.given = state.latest
            state.givenAt = now
            return state.latest
        }
        give(latest.done, latest.fraction)
    }
}
