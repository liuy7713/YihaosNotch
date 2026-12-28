import Foundation

/// For work that mustn't be told to stop in the very moment it starts. macOS's own export asks
/// whether it was stopped and only then begins: stopped in between, it ends the app or never ends
/// itself (both seen on macOS 27.3, once in a few thousand stops). Here both take place on one
/// actor, so that Stop comes before the start or after it.
actor SteadyStart {
    /// `work` has to stay on the actor it's given until it has started.
    static func run(_ work: @escaping @Sendable (isolated SteadyStart) async throws -> Void) async throws {
        try Task.checkCancellation()
        let actor = SteadyStart()
        let task = Task { try await actor.start(work) }
        try await withTaskCancellationHandler { try await task.value } onCancel: {
            Task { await actor.stop(task) }
        }
    }

    private func start(_ work: @Sendable (isolated SteadyStart) async throws -> Void) async throws {
        // Stopped since, before it was its turn.
        try Task.checkCancellation()
        try await work(self)
    }

    private func stop(_ task: Task<Void, any Error>) { task.cancel() }
}
