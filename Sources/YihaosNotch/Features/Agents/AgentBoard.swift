import Foundation

/// Which waiting sessions to show, kept apart from the files and apps it hears about so it
/// can be tested.
///
/// The hooks say when a session starts waiting and when it carries on. They can't say that
/// a prompt was just answered: an approved command that runs for ten minutes reports back
/// only when it ends. So a wait is also over once the user has been to the app it's in,
/// which shows its own prompts, and an app that's already in front gets a short reminder
/// rather than a lasting one.
struct AgentBoard: Equatable {
    /// How long a wait shows when its app is already in front.
    static let reminder: TimeInterval = 30
    /// A wait older than this is left over from a session that ended without saying so.
    static let stale: TimeInterval = 12 * 60 * 60

    /// By file name, one per session.
    private(set) var waits: [String: AgentWait] = [:]
    /// The app in front.
    private(set) var front: String?
    /// When a wait was first up while its app was in front.
    private var remindedFrom: [String: TimeInterval] = [:]

    init(front: String? = nil) { self.front = front }

    /// The folder's contents now. Returns the files that are over, to be deleted.
    mutating func update(_ found: [String: AgentWait], now: TimeInterval) -> [String] {
        waits = found
        remindedFrom = remindedFrom.filter { found[$0.key] != nil }
        return tick(now: now)
    }

    /// Time passed. Returns the files that are over.
    mutating func tick(now: TimeInterval) -> [String] {
        for (name, wait) in waits where wait.host == front && isUp(wait, now: now) && remindedFrom[name] == nil {
            remindedFrom[name] = now
        }
        let reminded = remindedFrom
        return end { name, wait in
            now - wait.at > Self.stale || (reminded[name].map { now - $0 >= Self.reminder } ?? false)
        }
    }

    /// An app came to the front: whatever waits in it has been seen.
    mutating func activated(_ app: String?) -> [String] {
        front = app
        return end { _, wait in wait.host == app }
    }

    /// The app quit.
    mutating func finished(with app: String) -> [String] {
        end { _, wait in wait.host == app }
    }

    /// Its alert was clicked: over once the app is in front, not before.
    mutating func opened(_ app: String, succeeded: Bool) -> [String] {
        succeeded ? end { _, wait in wait.host == app } : []
    }

    /// What to show, newest first.
    func showing(now: TimeInterval) -> [AgentWait] {
        waits.values.filter { isUp($0, now: now) }.sorted { $0.at > $1.at }
    }

    /// Which of an agent's sessions are showing. Files are named by agent, session and
    /// subagent: "codex-<session>-main.json".
    func sessions(of agent: CodingAgent, now: TimeInterval) -> Set<String> {
        Set(waits.filter { $0.value.agent == agent && isUp($0.value, now: now) }.compactMap { name, _ in
            let parts = name.dropFirst(agent.rawValue.count + 1).split(separator: "-")
            return parts.count > 1 ? parts.dropLast().joined(separator: "-") : nil
        })
    }

    /// When `tick` next has something to do; nil while nothing is waiting.
    func nextChange(after now: TimeInterval) -> TimeInterval? {
        // Spelled out: as one chained expression it's too much for Xcode 26's compiler.
        var times: [TimeInterval] = []
        for (name, wait) in waits {
            times.append(wait.at + wait.agent.settling)
            times.append(wait.at + Self.stale + 1)
            if let from = remindedFrom[name] { times.append(from + Self.reminder) }
        }
        return times.filter { $0 > now }.min()
    }

    private func isUp(_ wait: AgentWait, now: TimeInterval) -> Bool { now >= wait.at + wait.agent.settling }

    private mutating func end(_ over: (String, AgentWait) -> Bool) -> [String] {
        let names = waits.filter { over($0.key, $0.value) }.map(\.key)
        for name in names {
            waits[name] = nil
            remindedFrom[name] = nil
        }
        return names.sorted()
    }
}
