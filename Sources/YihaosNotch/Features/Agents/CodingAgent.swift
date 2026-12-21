import Foundation

/// A coding agent the notch can speak up for.
enum CodingAgent: String, CaseIterable, Identifiable, Codable {
    case claude, codex

    var id: String { rawValue }

    /// In the notch, where there's little room.
    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }

    /// In Settings.
    var fullName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// Codex only reports approvals; Claude Code reports questions too.
    var need: String {
        switch self {
        case .claude: "Needs input"
        case .codex: "Needs approval"
        }
    }

    /// Its desktop app, for a session that doesn't say where it's running.
    var desktopApp: String {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .codex: "com.openai.codex"
        }
    }

    /// How long a wait lasts before it's worth showing, so a prompt answered on the spot
    /// never flashes up. Claude Code already holds its notification back for six seconds;
    /// Codex reports the prompt as it appears.
    var settling: TimeInterval {
        switch self {
        case .claude: 0
        case .codex: 5
        }
    }
}

/// One session waiting for the user, as `AgentHookScript` writes it: where it is and since
/// when. Never what was asked.
struct AgentWait: Equatable, Codable {
    var agent: CodingAgent
    /// The session's folder.
    var cwd: String
    /// Seconds since 1970.
    var at: TimeInterval
    /// The bundle identifier of the app the agent runs in: its desktop app, a terminal or
    /// an editor. Empty when unknown.
    var app: String

    /// The app to bring forward.
    var host: String { app.isEmpty ? agent.desktopApp : app }

    /// The project folder's name.
    var project: String { (cwd as NSString).lastPathComponent }

    /// nil for anything that isn't a wait, such as a half-written or foreign file.
    init?(json: Data) {
        guard let wait = try? JSONDecoder().decode(AgentWait.self, from: json), wait.at.isFinite else { return nil }
        self = wait
    }

    init(agent: CodingAgent, cwd: String, at: TimeInterval, app: String = "") {
        self.agent = agent
        self.cwd = cwd
        self.at = at
        self.app = app
    }
}

/// What the notch says about the sessions waiting.
struct AgentAlert: Equatable {
    /// "Claude", or "Claude, Codex" when both are waiting.
    let who: String
    /// "Needs input", or "2 waiting".
    let what: String
    /// The project the newest one is in, with how many others: "my-app", "my-app +1".
    let place: String

    /// nil with nothing waiting. `waits` in any order.
    init?(_ waits: [AgentWait]) {
        guard let newest = waits.max(by: { $0.at < $1.at }) else { return nil }
        who = CodingAgent.allCases.filter { agent in waits.contains { $0.agent == agent } }
            .map(\.name).joined(separator: ", ")
        what = waits.count == 1 ? newest.agent.need : "\(waits.count) waiting"
        place = waits.count == 1 ? newest.project : "\(newest.project) +\(waits.count - 1)"
    }
}
