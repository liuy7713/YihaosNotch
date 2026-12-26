import Foundation
import Synchronization
import Testing
@testable import YihaosNotch

/// What a job costs, measured with the app's own code on made-up input. Off in an ordinary
/// run, as the figures only mean something when nothing else is running:
///
///     MEASURE=1 swift test -c release -Xswiftc -enable-testing --no-parallel --filter MeasureTests
///
/// Each suite is an extension of `MeasureTests`. A figure is printed as a line that begins
/// with "MEASURE", with tabs between its name, value and unit. Memory has limits set loosely
/// enough for any Mac; time is only printed.
@Suite(.serialized, .enabled(if: Measure.isOn))
enum MeasureTests {}

enum Measure {
    static let isOn = ProcessInfo.processInfo.environment["MEASURE"] != nil

    static func report(_ name: String, _ value: Double, _ unit: String) {
        print("MEASURE\t\(name)\t\(String(format: "%.1f", value))\t\(unit)")
    }

    /// What Activity Monitor calls Memory, in MB.
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_000_000 : 0
    }

    /// How far memory rose above where it began, at its highest and once the work was done, in MB.
    static func memory(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Void) async rethrows
        -> (peak: Double, kept: Double) {
        let start = footprint()
        let sampler = MemorySampler(start)
        defer { sampler.stop() }
        try await work()
        let after = footprint()
        return (max(sampler.highest, after) - start, after - start)
    }

    /// The middle of `runs` times, in milliseconds, and the slowest.
    static func time(runs: Int = 7, isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Void) async rethrows
        -> (median: Double, slowest: Double) {
        var times: [Double] = []
        for _ in 0..<runs {
            let took = try await ContinuousClock().measure { try await work() }
            times.append(took / .milliseconds(1))
        }
        times.sort()
        return (times[runs / 2], times[runs - 1])
    }

    /// The longest the main thread was held up while `work` ran, in milliseconds: how long a
    /// hover or a click could have waited.
    static func longestHoldUp(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Void) async rethrows -> Double {
        let watch = MainThreadWatch()
        do { try await work() } catch {
            _ = await watch.end()
            throw error
        }
        return await watch.end()
    }
}

/// Looks at the memory used every millisecond, on a thread of its own, so that work that
/// never gives way is still followed.
private final class MemorySampler: Sendable {
    private let state: Mutex<(highest: Double, isDone: Bool)>
    var highest: Double { state.withLock(\.highest) }

    init(_ start: Double) {
        state = Mutex((start, false))
        Thread.detachNewThread { [self] in
            while !state.withLock(\.isDone) {
                let now = Measure.footprint()
                state.withLock { $0.highest = max($0.highest, now) }
                usleep(1_000)
            }
        }
    }

    func stop() { state.withLock { $0.isDone = true } }
}

/// Asks the main thread to answer, again and again, and keeps the longest it took.
private final class MainThreadWatch: Sendable {
    private let state = Mutex((longest: 0.0, isDone: false, hasEnded: false))

    init() {
        Thread.detachNewThread { [self] in
            while !state.withLock(\.isDone) {
                let answered = DispatchSemaphore(value: 0)
                let asked = ContinuousClock.now
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let waited = (ContinuousClock.now - asked) / .milliseconds(1)
                state.withLock { $0.longest = max($0.longest, waited) }
                usleep(1_000)
            }
            state.withLock { $0.hasEnded = true }
        }
    }

    /// The answer it's waiting for as the work ends counts too: work that finishes on the main
    /// thread can be over before it comes.
    func end() async -> Double {
        state.withLock { $0.isDone = true }
        while !state.withLock(\.hasEnded) { await Self.moment() }
        return state.withLock(\.longest)
    }

    /// A millisecond, also in a task that was cancelled.
    private static func moment() async {
        await withCheckedContinuation { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) { done.resume() }
        }
    }
}

extension MeasureTests {
    /// The measuring itself: 64 MB written to is seen, and a main thread held up for 50 ms too.
    @Suite(.serialized) struct MeasuringTests {
        @Test func seesMemory() async {
            let (peak, _) = await Measure.memory {
                let bytes = [UInt8](repeating: 1, count: 64_000_000)
                usleep(20_000)
                #expect(bytes[bytes.count / 2] == 1)
            }
            #expect(peak > 55 && peak < 100)
        }

        @Test func seesAHeldUpMainThread() async {
            let longest = await Measure.longestHoldUp {
                await MainActor.run { _ = usleep(50_000) }
            }
            #expect(longest > 30)
        }
    }
}
