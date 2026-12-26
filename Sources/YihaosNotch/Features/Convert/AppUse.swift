import Foundation
import Synchronization

/// Which apps conversions are using. One at a time each: a second would find the first's
/// documents in it, or have it quit under it.
///
/// A conversion asks for its turn right before it needs the app, whichever file that is for,
/// and has it until everything it opened there is closed again. After a Stop or a timeout
/// that's a while longer than the conversion itself: the app may be busy with what was cut off.
final class AppUse: Sendable {
    /// The one everything shares; tests have their own.
    @TaskLocal static var current = AppUse()

    private struct Waiter {
        let id: UUID
        let start: CheckedContinuation<Void, any Error>
    }
    /// The apps in use, each with who's waiting for it.
    private let waiting = Mutex<[ConvertApp: [Waiter]]>([:])

    /// Something is still being done in an app, also after the conversion it was for.
    var isBusy: Bool { waiting.withLock { !$0.isEmpty } }

    /// Waits until nothing else uses `app`. Whoever gets a turn has to `end()` it. Throws when
    /// it's cancelled first.
    func turn(for app: ConvertApp) async throws -> Turn {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (start: CheckedContinuation<Void, any Error>) in
                let now: Result<Void, any Error>? = waiting.withLock { waiting in
                    // Before this, `onCancel` found nothing to take out.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    guard waiting[app] != nil else {
                        waiting[app] = []
                        return .success(())
                    }
                    waiting[app]?.append(Waiter(id: id, start: start))
                    return nil
                }
                if let now { start.resume(with: now) }
            }
        } onCancel: {
            let waiter: Waiter? = waiting.withLock { waiting in
                guard let index = waiting[app]?.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting[app]?.remove(at: index)
            }
            waiter?.start.resume(throwing: CancellationError())
        }
        return Turn(app: app, use: self)
    }

    private func next(_ app: ConvertApp) {
        let next: Waiter? = waiting.withLock { waiting in
            guard waiting[app]?.isEmpty == false else {
                waiting[app] = nil
                return nil
            }
            return waiting[app]?.removeFirst()
        }
        next?.start.resume()
    }

    /// The use of one app, until it has ended and so has all the cleaning up after it.
    final class Turn: Sendable {
        let app: ConvertApp
        private let use: AppUse
        private let left = Mutex(1)

        fileprivate init(app: ConvertApp, use: AppUse) {
            self.app = app
            self.use = use
        }

        func end() {
            let isOver = left.withLock { left in
                left -= 1
                return left == 0
            }
            if isOver { use.next(app) }
        }

        /// Does `work` in the app without anyone waiting for it but the next to use the app. It
        /// has a task of its own, as the conversion's may be cancelled and could do nothing more.
        func cleanUp(_ work: @escaping @Sendable () async -> Void) {
            left.withLock { $0 += 1 }
            Task {
                await work()
                self.end()
            }
        }
    }
}
