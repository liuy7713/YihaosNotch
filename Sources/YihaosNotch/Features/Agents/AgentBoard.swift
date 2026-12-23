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
    /// Codex's waits whose alert is over because the user has been to the app. Whether they
    /// were answered isn't known, so the list of sessions still has them, until the hooks or
    /// the session's own file say the agent carried on.
    private(set) var seen: [String: AgentWait] = [:]
    /// The app in front.
    private(set) var front: String?
    /// When a wait was first up while its app was in front.
    private var remindedFrom: [String: TimeInterval] = [:]

    init(front: String? = nil) { self.front = front }

    /// The folder's contents now. Returns the files that are over: to be renamed if they're
    /// in `seen`, or else deleted.
    mutating func update(_ found: [String: AgentWait], seen: [String: AgentWait] = [:], now: TimeInterval) -> [String] {
        waits = found
        // Asked again since: only the new one counts.
        self.seen = seen.filter { found[$0.key] == nil }
        remindedFrom = remindedFrom.filter { found[$0.key] != nil }
        return tick(now: now)
    }

    /// Time passed. Returns the files that are over.
    mutating func tick(now: TimeInterval) -> [String] {
        for (name, wait) in waits where wait.host == front && isUp(wait, now: now) && remindedFrom[name] == nil {
            remindedFrom[name] = now
        }
        let reminded = remindedFrom
        return end { _, wait in now - wait.at > Self.stale }
            + end(seen: true) { name, _ in reminded[name].map { now - $0 >= Self.reminder } ?? false }
    }

    /// An app came to the front: whatever waits in it has been seen.
    mutating func activated(_ app: String?) -> [String] {
        front = app
        return end(seen: true) { _, wait in wait.host == app }
    }

    /// The app quit.
    mutating func finished(with app: String) -> [String] {
        end { _, wait in wait.host == app }
    }

    /// Its alert was clicked: over once the app is in front, not before.
    mutating func opened(_ app: String, succeeded: Bool) -> [String] {
        succeeded ? end(seen: true) { _, wait in wait.host == app } : []
    }

    /// What to show, newest first.
    func showing(now: TimeInterval) -> [AgentWait] {
        waits.values.filter { isUp($0, now: now) }.sorted { $0.at > $1.at }
    }

    /// What an agent's sessions have asked for and not been seen to carry on from.
    func asks(of agent: CodingAgent, now: TimeInterval) -> [String: [AgentAsk]] {
        var asks: [String: [AgentAsk]] = [:]
        func add(_ name: String, _ wait: AgentWait, isSeen: Bool) {
            guard wait.agent == agent, let (session, isMain) = Self.parts(of: name, agent) else { return }
            asks[session, default: []].append(.init(at: Date(timeIntervalSince1970: wait.at), isMain: isMain, isSeen: isSeen))
        }
        for (name, wait) in waits where isUp(wait, now: now) { add(name, wait, isSeen: false) }
        for (name, wait) in seen { add(name, wait, isSeen: true) }
        return asks
    }

    /// Files are named by agent, session and subagent: "codex-<session>-main.json". Codex
    /// has UUIDs for both, with the same dashes in them.
    private static func parts(of file: String, _ agent: CodingAgent) -> (session: String, isMain: Bool)? {
        let name = (file as NSString).deletingPathExtension.dropFirst(agent.rawValue.count + 1)
        if UUID(uuidString: String(name.prefix(36))) != nil {
            return (String(name.prefix(36)), name.dropFirst(37) == "main")
        }
        return name.lastIndex(of: "-").map { (String(name[..<$0]), name[$0...] == "-main") }
    }

    /// When `tick` next has something to do; nil while there's nothing waiting or seen.
    func nextChange(after now: TimeInterval) -> TimeInterval? {
        // Spelled out: as one chained expression it's too much for Xcode 26's compiler.
        var times: [TimeInterval] = []
        for (name, wait) in waits {
            times.append(wait.at + wait.agent.settling)
            times.append(wait.at + Self.stale + 1)
            if let from = remindedFrom[name] { times.append(from + Self.reminder) }
        }
        for wait in seen.values { times.append(wait.at + Self.stale + 1) }
        return times.filter { $0 > now }.min()
    }

    private func isUp(_ wait: AgentWait, now: TimeInterval) -> Bool { now >= wait.at + wait.agent.settling }

    private mutating func end(seen isSeen: Bool = false, _ over: (String, AgentWait) -> Bool) -> [String] {
        var names = Set<String>()
        // Seen ones go too when it's for good.
        if !isSeen {
            names.formUnion(seen.filter { over($0.key, $0.value) }.map(\.key))
            names.forEach { seen[$0] = nil }
        }
        for (name, wait) in waits where over(name, wait) {
            names.insert(name)
            waits[name] = nil
            remindedFrom[name] = nil
            seen[name] = isSeen && wait.agent == .codex ? wait : nil
        }
        return names.sorted()
    }
}

/// An approval one of a session's agents asked for.
struct AgentAsk: Equatable {
    let at: Date
    /// By the session itself rather than a subagent.
    var isMain = true
    /// The user has been to the app since, so it may have been answered.
    var isSeen = false
}
