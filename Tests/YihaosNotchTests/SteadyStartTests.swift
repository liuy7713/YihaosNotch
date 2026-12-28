import Foundation
import os
import Testing
@testable import YihaosNotch

/// Stop, and the moment something starts: one after the other, never at once.
struct SteadyStartTests {
    private enum Moment: Equatable { case starting, started, stopped }

    /// Work that ends only once it's stopped, and notes what happens to it.
    private final class Work: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (moments: [Moment](), ended: (@Sendable () -> Void)?.none))
        var moments: [Moment] { state.withLock { $0.moments } }

        func start(taking time: Duration = .zero, _ ended: @escaping @Sendable () -> Void) {
            state.withLock { $0.moments.append(.starting) }
            usleep(UInt32(time / .microseconds(1)))
            state.withLock { $0.moments.append(.started); $0.ended = ended }
        }

        func stop() {
            let ended = state.withLock { state in
                state.moments.append(.stopped)
                defer { state.ended = nil }
                return state.ended
            }
            ended?()
        }
    }

    /// A start that takes its time hears nothing of a stop until it's over, as macOS's export,
    /// which asks whether it was stopped and then begins, can't be stopped in between.
    @Test func aStopWaitsForTheStart() async throws {
        let work = Work()
        let task = Task { try await SteadyStart.run({ work.start(taking: .milliseconds(200), $0) }, stop: work.stop) }
        try #require(try await eventually { !work.moments.isEmpty })
        task.cancel()
        try await task.value
        #expect(work.moments == [.starting, .started, .stopped])
    }

    @Test func aStopAfterTheStartComesThrough() async throws {
        let work = Work()
        let task = Task { try await SteadyStart.run({ work.start($0) }, stop: work.stop) }
        try #require(try await eventually { work.moments == [.starting, .started] })
        task.cancel()
        try await task.value
        #expect(work.moments == [.starting, .started, .stopped])
    }

    @Test func stoppedBeforeItNeverStarts() async {
        let work = Work()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await SteadyStart.run({ work.start($0) }, stop: work.stop)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(work.moments.isEmpty)
    }

    /// As when macOS can't even prepare an export.
    @Test func whatEndsAtOnceHasEnded() async throws {
        try await SteadyStart.run({ $0() }, stop: { Issue.record("Nothing stopped it") })
    }
}
