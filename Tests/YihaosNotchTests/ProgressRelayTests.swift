import Foundation
import os
import Testing
@testable import YihaosNotch

/// How often the panel hears how far a conversion has got, by a clock the test moves.
@MainActor
@Suite struct ProgressRelayTests {
    /// Stands still until it's moved on, which lets go of whoever waited that long.
    private final class Clock: Sendable {
        private struct State {
            var now = ContinuousClock.now
            var waiting: [(until: ContinuousClock.Instant, go: CheckedContinuation<Void, Never>)] = []
        }
        private let state = OSAllocatedUnfairLock(uncheckedState: State())
        var now: ContinuousClock.Instant { state.withLock(\.now) }
        var waiters: Int { state.withLock(\.waiting.count) }

        func pause(_ time: Duration) async {
            await withCheckedContinuation { go in
                state.withLock { $0.waiting.append(($0.now + time, go)) }
            }
        }

        func move(_ time: Duration) {
            let due = state.withLock { state in
                state.now += time
                let due = state.waiting.filter { $0.until <= state.now }.map(\.go)
                state.waiting.removeAll { $0.until <= state.now }
                return due
            }
            for go in due { go.resume() }
        }
    }

    private final class Heard {
        var values: [Double] = []
    }

    private let clock = Clock()
    private let heard = Heard()

    private func relay() -> ProgressRelay {
        ProgressRelay(now: { [clock] in clock.now }, pause: { [clock] in await clock.pause($0) }) { [heard] done, fraction in
            heard.values.append(Double(done) + fraction)
        }
    }

    /// 10,000 at once, off the main thread as converters are: the first gets through, and
    /// the last one once it's time.
    @Test func aBurstBecomesAFewAndTheLastArrives() async throws {
        let relay = relay()
        relay.report(0, 0.00001)
        #expect(try await eventually { heard.values.count == 1 })
        await Task.detached { for step in 2...10_000 { relay.report(0, Double(step) / 10_001) } }.value
        #expect(try await eventually { clock.waiters == 1 })
        #expect(heard.values.count == 1)
        clock.move(.milliseconds(99))
        #expect(clock.waiters == 1)
        clock.move(.milliseconds(1))
        #expect(try await eventually { heard.values.count == 2 })
        #expect(heard.values.last == 10_000.0 / 10_001)
        #expect(clock.waiters == 0)
    }

    @Test func tenASecondAtMost() async throws {
        let relay = relay()
        relay.report(0, 0.0001)
        #expect(try await eventually { heard.values.count == 1 })
        for tenth in 1...10 {
            for step in 1...100 { relay.report(0, (Double(tenth) - 1 + Double(step) / 100) / 10) }
            #expect(try await eventually { clock.waiters == 1 })
            #expect(heard.values.count == tenth)
            clock.move(.milliseconds(100))
            #expect(try await eventually { heard.values.count == tenth + 1 })
        }
        #expect(heard.values.last == 1)
        #expect(heard.values == heard.values.sorted())
    }

    /// Each file finishing is said at once, however soon after the last word.
    @Test func aFileFinishingDoesntWait() async throws {
        let relay = relay()
        for file in 1...5 {
            relay.report(file - 1, 0.5)
            relay.report(file, 0)
            #expect(try await eventually { heard.values.last == Double(file) })
        }
        #expect(clock.waiters <= 1)
        let count = heard.values.count
        // What was held back has been overtaken: nothing more to say.
        clock.move(.seconds(1))
        try await Task.sleep(for: .milliseconds(20))
        #expect(heard.values.count == count)
    }

    @Test func neverGoesBackwards() async throws {
        let relay = relay()
        relay.report(1, 0.5)
        #expect(try await eventually { heard.values == [1.5] })
        clock.move(.seconds(1))
        for (done, fraction) in [(1, 0.2), (0, 0.9), (1, 0.5), (1, .nan), (1, -1)] { relay.report(done, fraction) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(heard.values == [1.5])
        relay.report(1, 7)
        #expect(try await eventually { heard.values == [1.5, 2] })
    }
}

/// What the panel animates, and what makes way for a conversion, goes by the step it's at.
@Test func progressIsNoNewStep() {
    func converting(_ target: ConvertTarget, _ done: Int, _ fraction: Double) -> ConvertService.Phase {
        .converting(target: target, done: done, total: 3, fraction: fraction)
    }
    #expect(converting(.pdf, 0, 0).step == converting(.pdf, 2, 0.7).step)
    #expect(converting(.pdf, 0, 0).step != converting(.jpeg, 0, 0).step)
    #expect(converting(.pdf, 0, 0).step != ConvertService.Phase.finished.step)
    #expect(ConvertService.Phase.failed("a").step != ConvertService.Phase.failed("b").step)
    #expect(ConvertService.Phase.choosing.step == .choosing)
}
