import Foundation

/// Runs another program for a limited time, so that one that hangs can't hold up the app.
enum Command {
    enum Failure: Error, Equatable {
        /// It couldn't be started.
        case launch
        /// It hadn't finished in time, or something it started still had its output open.
        case timedOut
        /// The task that asked for it was cancelled.
        case cancelled
        /// It ended by itself, but not well: its exit status, or the signal that ended it.
        case status(Int32)
    }

    /// How long a program has to go after SIGTERM before it's killed, and then to be gone.
    static let killGrace: Double = 2

    /// What `executable` wrote to its standard output, which may be nothing. All of it takes
    /// `deadline` seconds at most, and a moment more to end a program that won't go. Once it's
    /// told to stop, whatever it still writes doesn't make it a success.
    ///
    /// It returns only once the program has ended, so nothing it was doing is still under way
    /// when the caller decides what to do next. One that ignores SIGTERM is killed.
    static func run(_ executable: URL, _ arguments: [String], deadline: Double) async throws(Failure) -> Data {
        if Task.isCancelled { throw .cancelled }
        let run = Run(executable, arguments)
        // Nothing else keeps it: once there's a result, its output and its end of the pipe go,
        // rather than when the deadline would have been.
        defer { withExtendedLifetime(run) {} }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { run.start($0, deadline: deadline) }
        } onCancel: {
            run.stop(.cancelled)
        }
        return try result.get()
    }

    /// One program, from its start to its result, which is given exactly once.
    private final class Run: @unchecked Sendable {
        typealias Outcome = Result<Data, Failure>

        private let process = Process()
        private let reader: FileHandle
        private let lock = NSLock()
        private var output = Data()
        private var endOfFile = false
        private var status: Int32?
        /// Why it was told to stop. From then on, that's the result.
        private var stopped: Failure?
        private var continuation: CheckedContinuation<Outcome, Never>?

        init(_ executable: URL, _ arguments: [String]) {
            let pipe = Pipe()
            reader = pipe.fileHandleForReading
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
        }

        func start(_ continuation: CheckedContinuation<Outcome, Never>, deadline: Double) {
            lock.withLock { self.continuation = continuation }
            // The pipe is emptied as data arrives: a program that filled it would otherwise
            // wait for ever. The result waits for both the end of the output and the end of
            // the program, so nothing between the two is lost.
            // (Nothing here keeps this alive: `Command.run` does, until the result.)
            reader.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil }
                guard let self else { return }
                lock.withLock {
                    if chunk.isEmpty { endOfFile = true } else { output.append(chunk) }
                }
                finishIfDone()
            }
            process.terminationHandler = { [weak self] process in
                guard let self else { return }
                let status = process.terminationStatus
                // A signal is never a success, whatever its number.
                lock.withLock { self.status = process.terminationReason == .exit ? status : max(status, 1) }
                finishIfDone()
            }
            // Cancelled while this was set up.
            if let stopped = lock.withLock({ stopped }) { return finish(.failure(stopped)) }
            do {
                try process.run()
            } catch {
                return finish(.failure(.launch))
            }
            // Cancelled between the check above and the start.
            if lock.withLock({ stopped }) != nil { end() }
            DispatchQueue.global().asyncAfter(deadline: .now() + deadline) { [weak self] in self?.stop(.timedOut) }
        }

        func stop(_ reason: Failure) {
            let isFirst = lock.withLock {
                guard stopped == nil else { return false }
                stopped = reason
                return true
            }
            guard isFirst else { return }
            end()
            // It may have ended already, with its output still held open by something else.
            finishIfDone()
        }

        /// SIGTERM, then SIGKILL if it's still there `killGrace` seconds later.
        private func end() {
            guard process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) { [weak self] in
                // Still running means not yet reaped, so the pid is still this program's.
                guard let self, process.isRunning else { return }
                kill(pid, SIGKILL)
                // One stuck inside macOS goes only when that lets go of it, and does nothing
                // more of its own: not worth waiting for.
                DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) { [weak self] in
                    guard let self else { return }
                    if let stopped = lock.withLock({ stopped }) { finish(.failure(stopped)) }
                }
            }
        }

        private func finishIfDone() {
            let outcome: Outcome? = lock.withLock {
                guard let status else { return nil }
                if let stopped { return .failure(stopped) }
                guard endOfFile else { return nil }
                return status == 0 ? .success(output) : .failure(.status(status))
            }
            if let outcome { finish(outcome) }
        }

        private func finish(_ outcome: Outcome) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            guard let waiting else { return }
            reader.readabilityHandler = nil
            waiting.resume(returning: outcome)
        }
    }
}
