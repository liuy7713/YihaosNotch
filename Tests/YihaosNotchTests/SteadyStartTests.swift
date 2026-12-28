import Foundation
import os
import Testing
@testable import YihaosNotch

/// Stop, and the moment something starts: one after the other, never at once.
struct SteadyStartTests {
    private enum Moment: Equatable { case starting, started, stopped }

    /// A start that takes its time hears nothing of a stop until it's over, as macOS's export,
    /// which asks whether it was stopped and then begins, can't be stopped in between.
    @Test func aStopWaitsForTheStart() async throws {
        let moments = OSAllocatedUnfairLock(initialState: [Moment]())
        let task = Task {
            try await SteadyStart.run { _ in
                try await withTaskCancellationHandler {
                    moments.withLock { $0.append(.starting) }
                    // On the actor all along, as whatever is done before an `await` is.
                    usleep(100_000)
                    moments.withLock { $0.append(.started) }
                    try await Task.sleep(for: .seconds(60))
                } onCancel: { moments.withLock { $0.append(.stopped) } }
            }
        }
        try #require(try await eventually { moments.withLock { $0 } == [.starting] })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(moments.withLock { $0 } == [.starting, .started, .stopped])
    }

    @Test func stoppedBeforeItNeverStarts() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await SteadyStart.run { _ in Issue.record("It started") }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func whatGoesWrongComesThrough() async throws {
        try await SteadyStart.run { _ in }
        await #expect(throws: ConvertError.noText("a")) { try await SteadyStart.run { _ in throw ConvertError.noText("a") } }
    }
}
