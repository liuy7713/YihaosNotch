import Foundation
import Observation

/// Players macOS was told this app may not control, for Settings to say so.
@MainActor
@Observable
final class BlockedPlayers {
    typealias Lookup = @Sendable () -> [MusicSource]

    private(set) var players: [MusicSource] = []
    @ObservationIgnored private let lookup: Lookup
    /// A look that hasn't come back.
    @ObservationIgnored private var looking: Task<Void, Never>?

    /// No default for `lookup`: the live one puts the question to macOS, which a test mustn't.
    init(lookup: @escaping Lookup) {
        self.lookup = lookup
    }

    /// Only looks: it never asks the user, and a player that isn't open can't be told.
    nonisolated static let live: Lookup = {
        MusicSource.allCases.filter { Automation.state(of: $0.bundleID, ask: false) == .denied }
    }

    /// Looks again, unless the last look isn't over.
    @discardableResult
    func look() -> Task<Void, Never> {
        if let looking { return looking }
        let task = Task { [lookup] in
            // macOS answers when it likes. Not on a thread Swift's tasks share: it could need
            // one of those itself, and would then be waited for forever.
            players = await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: lookup()) }
            }
            looking = nil
        }
        looking = task
        return task
    }
}
