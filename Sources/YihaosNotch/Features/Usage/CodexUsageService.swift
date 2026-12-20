import Foundation
import Observation

/// Codex's limits for the open panel. Off until turned on in Settings, and then read only
/// as the panel opens, so it costs nothing in between.
@MainActor
@Observable
final class CodexUsageService {
    private(set) var usage: CodexUsage?
    @ObservationIgnored private var reading: Task<Void, Never>?

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            if isOn { refresh() } else { usage = nil }
        }
    }

    func refresh() {
        guard isOn, reading == nil else { return }
        reading = Task {
            let found = await Task.detached(priority: .userInitiated) { CodexSessions.usage() }.value
            reading = nil
            if isOn { usage = found }
        }
    }

    /// Development aid: made-up limits for `--demo`, read from nowhere.
    func showDemo(now: Date = .now) {
        usage = CodexUsage(short: .init(percent: 41, resets: now.addingTimeInterval(2 * 60 * 60)),
                           weekly: .init(percent: 12, resets: now.addingTimeInterval(4 * 24 * 60 * 60)), noted: now)
    }
}

extension CodexUsage {
    init(short: Window?, weekly: Window?, noted: Date) {
        self.short = short
        self.weekly = weekly
        self.noted = noted
    }
}
