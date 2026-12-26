import Foundation

/// A Claude Code or Codex session on this Mac, as the open panel lists it.
struct AgentSession: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        /// Can't go on without the user. `need` is what the row says.
        case waiting(need: String)
        case working
        case finished
    }

    let agent: CodingAgent
    let session: String
    /// What its app calls it, or the project's name until it has one.
    var title: String
    /// The folder it's in; nil for a chat without one, or when that's the title already.
    var project: String?
    var state: State
    /// When it got into that state.
    var since: Date
    /// What it has used since it began, which can be many turns ago. nil when it isn't known.
    var tokens: TokenUse?
    var place: Place
    /// When its agent last got on with something, where that's known: an approval asked for
    /// before then has been answered.
    var stepped: Date?

    /// Where it runs, for bringing that forward.
    enum Place: Equatable, Sendable {
        /// The agent's own desktop app.
        case desktop
        /// Whichever app this process was started from: a terminal or an editor.
        case process(pid_t)
        case unknown
    }

    var id: String { "\(agent.rawValue)-\(session)" }

    /// Finished sessions stay this long, unless they're clicked first.
    static let keep: TimeInterval = 60 * 60

    var isWaiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    /// Waiting first, then working, then finished; the latest first in each.
    static func ordered(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.sorted {
            $0.rank != $1.rank ? $0.rank < $1.rank
                : $0.since != $1.since ? $0.since > $1.since
                : $0.id < $1.id
        }
    }

    private var rank: Int {
        switch state {
        case .waiting: 0
        case .working: 1
        case .finished: 2
        }
    }

    // MARK: Words

    /// "Needs approval", "12m" or "Done 8m ago".
    func status(at now: Date) -> String {
        let time = Self.time(now.timeIntervalSince(since))
        switch state {
        case .waiting(let need): return need
        case .working: return time ?? "Just started"
        case .finished: return time.map { "Done \($0) ago" } ?? "Done just now"
        }
    }

    /// How long it has been waiting for the user: "4m".
    func waited(at now: Date) -> String? {
        guard case .waiting = state else { return nil }
        return Self.time(now.timeIntervalSince(since))
    }

    /// "4m" or "1h 12m"; nil under a minute.
    static func time(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 60 else { return nil }
        let minutes = Int(min(seconds, 1e8) / 60)
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// "850", "96k", "114.9M" or "1.2B".
    static func count(_ tokens: Int) -> String {
        switch tokens {
        case ..<1000: "\(max(tokens, 0))"
        case ..<999_500: "\(Int((Double(tokens) / 1000).rounded()))k"
        case ..<999_950_000: String(format: "%.1fM", Double(tokens) / 1_000_000)
        default: String(format: "%.1fB", Double(tokens) / 1_000_000_000)
        }
    }

    /// "9.6M tokens in all": the time above it is only how long this turn has taken. Waiting
    /// takes no tokens, so beside that time there's nothing to mix up, and little room.
    var used: String? {
        tokens.map { "\(Self.count($0.total)) tokens" + (isWaiting ? "" : " in all") }
    }

    /// For when the pointer rests on it: the whole title, and what its tokens went on.
    var details: String {
        guard let tokens else { return title }
        // Codex notes nothing as saved to the cache, and its subagents have files of their own.
        let parts = [("Input", tokens.input), ("Output", tokens.output)]
            + (agent == .claude ? [("Cache write", tokens.cacheWrite)] : []) + [("Cache read", tokens.cacheRead)]
        return ([title, "", "\(Self.count(tokens.total)) tokens since the session began, "
                 + (agent == .claude ? "with its subagents" : "without its subagents")]
            + parts.map { "\($0): \(Self.count($1))" }).joined(separator: "\n")
    }

    /// The project a folder belongs to: its name, or for one of Claude Code's worktrees the
    /// repository's.
    static func project(_ folder: String) -> String {
        let repository = folder.range(of: "/.claude/worktrees/").map { String(folder[..<$0.lowerBound]) } ?? folder
        return (repository as NSString).lastPathComponent
    }
}

/// What Claude Code notes about a running session, in `~/.claude/sessions/<pid>.json`.
/// (`claude agents --json` is the documented way to the same facts, but it leaves out which
/// of the desktop app's sessions it is, which has the title.)
struct ClaudeSessionFile: Decodable {
    let pid: pid_t
    let sessionId: String
    let cwd: String
    /// "busy", "waiting" or "idle".
    let status: String?
    let waitingFor: String?
    /// Milliseconds since 1970, like the next.
    let startedAt: Double
    let statusUpdatedAt: Double?
    let entrypoint: String?
    let name: String?
    /// "derived" for a name made from the folder's.
    let nameSource: String?
    /// The desktop app's own name for it.
    let hostSessionId: String?

    var started: Date { Date(timeIntervalSince1970: startedAt / 1000) }

    /// Run by a script or another program rather than by the user.
    var isScripted: Bool { entrypoint?.hasPrefix("sdk") == true }

    /// nil when there's nothing to list: it hasn't been asked for anything since it was
    /// opened, or finished a while ago.
    func state(at now: Date) -> (state: AgentSession.State, since: Date)? {
        let since = Date(timeIntervalSince1970: (statusUpdatedAt ?? startedAt) / 1000)
        switch status {
        case "busy": return (.working, since)
        case "waiting": return (.waiting(need: waitingFor == "permission prompt" ? "Needs approval" : "Needs input"), since)
        case "idle":
            // An old session reopened goes idle as it starts.
            guard since.timeIntervalSince(started) > 2, now.timeIntervalSince(since) < AgentSession.keep else { return nil }
            return (.finished, since)
        default: return nil
        }
    }
}

/// Tokens by what they went on, in the words Claude's own usage panel has. None is in two.
struct TokenUse: Equatable, Sendable {
    var input = 0
    var output = 0
    var cacheWrite = 0
    /// The conversation so far, read again at every step: most of the total in a long one.
    var cacheRead = 0

    var total: Int { [output, cacheWrite, cacheRead].reduce(input, AgentTokens.plus) }

    static func + (a: TokenUse, b: TokenUse) -> TokenUse {
        TokenUse(input: AgentTokens.plus(a.input, b.input), output: AgentTokens.plus(a.output, b.output),
                 cacheWrite: AgentTokens.plus(a.cacheWrite, b.cacheWrite), cacheRead: AgentTokens.plus(a.cacheRead, b.cacheRead))
    }
}

/// Adds up what a session has used, a line of its file at a time.
enum AgentTokens {
    /// The most one count can be and still be believed. The files are the agents' own, and a
    /// wrong number in one mustn't stop the app.
    private static let most = 1_000_000_000_000

    static func areRight(_ counts: Int?...) -> Bool { counts.allSatisfy { (0...most).contains($0 ?? 0) } }

    /// Stops at the largest number there is, where `+` would stop the app.
    static func plus(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }

    /// Claude Code notes a reply's usage on each of its parts, so the last one counts.
    struct Claude: Equatable, Sendable {
        private var replies: [String: TokenUse] = [:]

        mutating func add(line: Data) {
            guard let line = try? JSONDecoder().decode(Line.self, from: line), let message = line.message,
                  let id = message.id, let usage = message.usage,
                  areRight(usage.input_tokens, usage.output_tokens, usage.cache_creation_input_tokens, usage.cache_read_input_tokens)
            else { return }
            replies[id] = TokenUse(input: usage.input_tokens ?? 0, output: usage.output_tokens ?? 0,
                                   cacheWrite: usage.cache_creation_input_tokens ?? 0, cacheRead: usage.cache_read_input_tokens ?? 0)
        }

        /// What a session's files come to together: a reply that's in two of them counts once.
        static func total(_ files: [Claude]) -> TokenUse {
            guard var all = files.first?.replies else { return TokenUse() }
            for file in files.dropFirst() { all.merge(file.replies) { $0.total < $1.total ? $1 : $0 } }
            return all.values.reduce(TokenUse(), +)
        }

        private struct Line: Decodable { let message: Message? }
        private struct Message: Decodable { let id: String?; let usage: Usage? }
        private struct Usage: Decodable {
            let input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens: Int?
        }
    }
}

/// What a Codex session's file says about it so far.
struct CodexSessionLog: Equatable, Sendable {
    private(set) var session: String?
    private(set) var cwd = ""
    /// In the desktop app rather than a terminal.
    private(set) var isDesktop = false
    /// Started by another session, to help it.
    private(set) var isSubagent = false
    private(set) var tokens: TokenUse?
    /// The last turn: when it began, and how it ended if it has.
    private(set) var began: Date?
    private(set) var finished: Date?
    /// The last count of tokens. It comes with each step, once every tool the step ran is
    /// done, also those that ran side by side.
    private(set) var stepped: Date?

    /// Only lines with one of these are worth reading.
    static let needles = ["\"session_meta\"", "\"task_started\"", "\"task_complete\"", "\"turn_aborted\"", "\"token_count\""]

    mutating func add(line: Data) {
        guard let line = try? JSONDecoder().decode(Line.self, from: line) else {
            // A damaged one is as good as passed over.
            if line.range(of: Data(#""token_count""#.utf8)) != nil { missedLine() }
            return
        }
        let payload = line.payload
        if line.type == "session_meta" {
            // A forked session's file has the first one's after its own.
            guard session == nil else { return }
            session = payload?.id
            cwd = payload?.cwd ?? ""
            isDesktop = payload?.originator?.localizedCaseInsensitiveContains("desktop") == true
            isSubagent = payload?.source?.isSubagent == true || payload?.thread_source == "subagent"
            return
        }
        guard line.type == "event_msg" else { return }
        let at = line.timestamp.flatMap(Self.date)
        switch payload?.type {
        case "task_started": (began, finished) = (at, nil)
        case "task_complete": (began, finished) = (nil, at)
        // Stopped by the user, so it isn't news.
        case "turn_aborted": (began, finished) = (nil, nil)
        case "token_count":
            // One without a count only has the plan's limits, which can come at any time.
            guard let used = payload?.info?.total_token_usage else { return }
            stepped = at ?? stepped
            // Nor the last one if it can't be used: that's out of date by now.
            tokens = used.checked
        default: return
        }
    }

    /// One was too long to read. If it was a count, the last one is out of date: there's none
    /// until the next, which has the whole of it.
    mutating func missedLine() { tokens = nil }

    /// nil when there's nothing to list. `isRunning`: a Codex has the session open.
    func state(isRunning: Bool, at now: Date) -> (state: AgentSession.State, since: Date)? {
        // Left without an end by a Codex that quit.
        if let began { return isRunning ? (.working, began) : nil }
        guard let finished, now.timeIntervalSince(finished) < AgentSession.keep else { return nil }
        return (.finished, finished)
    }

    private static func date(_ stamp: String) -> Date? {
        try? Date(stamp, strategy: .iso8601.year().month().day()
            .time(includingFractionalSeconds: stamp.contains(".")))
    }

    private struct Line: Decodable { let type: String; let timestamp: String?; let payload: Payload? }
    private struct Payload: Decodable {
        let type, id, cwd, originator, thread_source: String?
        let source: Source?
        let info: Info?
    }
    private struct Info: Decodable { let total_token_usage: Usage? }
    private struct Usage: Decodable {
        let input_tokens, cached_input_tokens, output_tokens, total_tokens: Int?

        /// nil unless it's all there and adds up, as Codex always has it: but for a session that
        /// has outgrown its context window, where it puts the window's size in place of the total
        /// and starts from nothing with the rest.
        var checked: TokenUse? {
            guard let input = input_tokens, let output = output_tokens, AgentTokens.areRight(input, output) else { return nil }
            // Older versions could leave out what came from the cache, which is part of the input.
            let cached = cached_input_tokens ?? 0
            guard (0...input).contains(cached), total_tokens ?? (input + output) == input + output else { return nil }
            return TokenUse(input: input - cached, output: output, cacheRead: cached)
        }
    }
    /// A word ("vscode"), or an object for a subagent.
    private struct Source: Decodable {
        let isSubagent: Bool
        init(from decoder: Decoder) throws {
            isSubagent = (try? decoder.singleValueContainer().decode(String.self)) == nil
        }
    }
}
