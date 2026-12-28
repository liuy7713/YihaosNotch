import AVFoundation
import os

/// For work that mustn't be told to stop in the very moment it starts. macOS's own `export(to:as:)`
/// asks whether it was stopped and only then begins: stopped in between, it ends the app or never
/// ends itself (both seen on macOS 27.3, once in a few thousand stops). Here Stop comes before the
/// start or after it, whatever thread it comes from, and never waits for the start.
enum SteadyStart {
    private enum Moment { case before, starting, started, stopped }

    /// `start` begins the work and calls what it's given once, when the work has ended, stopped or
    /// not. `stop` is only called once `start` has returned.
    static func run(_ start: (@escaping @Sendable () -> Void) -> Void, stop: @escaping @Sendable () -> Void) async throws {
        let moment = OSAllocatedUnfairLock(initialState: Moment.before)
        let ran = await withTaskCancellationHandler {
            await withCheckedContinuation { (ended: CheckedContinuation<Bool, Never>) in
                let goes = moment.withLock {
                    guard $0 != .stopped else { return false }
                    $0 = .starting
                    return true
                }
                guard goes else { return ended.resume(returning: false) }
                start { ended.resume(returning: true) }
                let stoppedMeanwhile = moment.withLock {
                    guard $0 != .stopped else { return true }
                    $0 = .started
                    return false
                }
                if stoppedMeanwhile { stop() }
            }
        } onCancel: {
            let hasStarted = moment.withLock { moment in
                defer { moment = .stopped }
                return moment == .started
            }
            if hasStarted { stop() }
        }
        guard ran else { throw CancellationError() }
    }
}

/// An export, started and stopped by `SteadyStart`. What macOS has for this since macOS 15 does
/// both by itself, in the way described there, so these are the calls from before, which macOS
/// still has. Reached through a protocol, as the compiler would warn of each.
protocol SteadyExport: AnyObject {
    func begin(_ ended: @escaping @Sendable () -> Void)
    /// Throws what went wrong, or `CancellationError` if it was stopped.
    func checkOutcome() throws
}

extension AVAssetExportSession: SteadyExport {
    @available(macOS, deprecated: 15)
    func begin(_ ended: @escaping @Sendable () -> Void) { exportAsynchronously(completionHandler: ended) }

    @available(macOS, deprecated: 15)
    func checkOutcome() throws {
        switch status {
        case .completed: break
        case .cancelled: throw CancellationError()
        default: throw error ?? CocoaError(.fileWriteUnknown)
        }
    }
}
