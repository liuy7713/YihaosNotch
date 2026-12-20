import Foundation
import Testing
@testable import YihaosNotch

/// What the notch says about the sessions waiting.
struct AgentAlertTests {
    private func wait(_ agent: CodingAgent, _ folder: String, at: TimeInterval) -> AgentWait {
        AgentWait(agent: agent, cwd: "/work/\(folder)", at: at)
    }

    @Test func oneSession() throws {
        let claude = try #require(AgentAlert([wait(.claude, "site", at: 1)]))
        #expect(claude.who == "Claude" && claude.what == "Needs input" && claude.place == "site")
        let codex = try #require(AgentAlert([wait(.codex, "api", at: 1)]))
        #expect(codex.who == "Codex" && codex.what == "Needs approval")
    }

    @Test func severalSessionsAreCounted() throws {
        let same = try #require(AgentAlert([wait(.claude, "site", at: 1), wait(.claude, "api", at: 2)]))
        #expect(same.who == "Claude" && same.what == "2 waiting" && same.place == "api +1")
        let both = try #require(AgentAlert([wait(.codex, "site", at: 3), wait(.claude, "api", at: 2)]))
        #expect(both.who == "Claude, Codex" && both.what == "2 waiting" && both.place == "site +1")
    }

    @Test func nothingWaiting() {
        #expect(AgentAlert([]) == nil)
    }

    @Test(arguments: ["", "{", "[]", #"{"agent":"other","cwd":"/a","at":1,"app":""}"#, #"{"agent":"claude","cwd":"/a"}"#])
    func filesThatArentWaitsAreIgnored(_ json: String) {
        #expect(AgentWait(json: Data(json.utf8)) == nil)
    }

    @Test func aSessionThatDoesntSayWhereItRunsIsInTheDesktopApp() {
        #expect(AgentWait(agent: .codex, cwd: "/a", at: 0).host == "com.openai.codex")
        #expect(AgentWait(agent: .codex, cwd: "/a", at: 0, app: "com.apple.Terminal").host == "com.apple.Terminal")
    }
}

/// When a wait shows and when it's over.
struct AgentBoardTests {
    private let claude = AgentWait(agent: .claude, cwd: "/work/site", at: 100)
    private let codex = AgentWait(agent: .codex, cwd: "/work/api", at: 100)
    private let desktop = "com.anthropic.claudefordesktop"

    @Test func showsUntilTheSessionCarriesOn() {
        var board = AgentBoard(front: "com.apple.Safari")
        #expect(board.update(["a": claude], now: 100).isEmpty)
        #expect(board.showing(now: 100) == [claude])
        // Hours later, with the user elsewhere, it still is.
        #expect(board.tick(now: 10_000).isEmpty)
        #expect(board.showing(now: 10_000) == [claude])
        #expect(board.update([:], now: 10_001).isEmpty)
        #expect(board.showing(now: 10_001).isEmpty)
        #expect(board.nextChange(after: 10_001) == nil)
    }

    @Test func aPromptAnsweredOnTheSpotNeverShows() {
        var board = AgentBoard()
        _ = board.update(["a": codex], now: 100)
        #expect(board.showing(now: 104).isEmpty)
        #expect(board.nextChange(after: 100) == 105)
        #expect(board.showing(now: 105) == [codex])
    }

    @Test func goingToItsAppEndsIt() {
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update(["a": claude, "b": codex], now: 110)
        #expect(board.activated("com.apple.Terminal").isEmpty)
        #expect(board.activated(desktop) == ["a"])
        #expect(board.showing(now: 110) == [codex])
        #expect(board.finished(with: "com.openai.codex") == ["b"])
    }

    @Test func anAppAlreadyInFrontGetsAShortReminder() {
        var board = AgentBoard(front: desktop)
        #expect(board.update(["a": claude], now: 106).isEmpty)
        #expect(board.showing(now: 106) == [claude])
        #expect(board.nextChange(after: 106) == 136)
        #expect(board.tick(now: 135).isEmpty)
        #expect(board.tick(now: 136) == ["a"])
        #expect(board.showing(now: 136).isEmpty)
    }

    @Test func oneLeftBehindByASessionThatDiedGoesInTheEnd() {
        var board = AgentBoard()
        #expect(board.update(["a": claude], now: 101 + AgentBoard.stale) == ["a"])
    }

    @Test func newestFirst() {
        var board = AgentBoard()
        let later = AgentWait(agent: .claude, cwd: "/work/later", at: 200)
        _ = board.update(["a": claude, "b": later], now: 300)
        #expect(board.showing(now: 300) == [later, claude])
    }
}

/// The hook script, run as the agents run it, on a folder of its own.
struct AgentHookScriptTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "Agents-\(UUID().uuidString)")
    private var waiting: URL { folder.appending(path: "waiting") }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: waiting, withIntermediateDirectories: true)
        try Data(AgentHookScript.text.utf8).write(to: folder.appending(path: "hook.sh"))
    }

    /// Sends one event; the script must succeed and say nothing, or it could answer for
    /// the user.
    private func send(_ agent: CodingAgent, _ event: String, session: String = "s1", sub: String? = nil,
                      clears: Bool = false, app: String? = "com.apple.Terminal") throws {
        var payload: [String: Any] = ["hook_event_name": event, "session_id": session, "cwd": "/work/my \"site\"",
                                      "prompt": "SECRET", "tool_input": ["command": "SECRET\nline"]]
        payload["agent_id"] = sub
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [folder.appending(path: "hook.sh").path, agent.rawValue] + (clears ? ["clear"] : [])
        process.environment = ["YIHAOS_NOTCH_WAITING": waiting.path, "PATH": "/usr/bin:/bin"]
        process.environment?["__CFBundleIdentifier"] = app
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
        try input.fileHandleForWriting.close()
        let said = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(said.isEmpty, "\(String(decoding: said, as: UTF8.self))")
    }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: waiting.path)) ?? []).sorted()
    }

    @Test func codexWaitsFromTheRequestUntilItCarriesOn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.codex, "PermissionRequest")
        #expect(files() == ["codex-s1.json"])
        let data = try Data(contentsOf: waiting.appending(path: "codex-s1.json"))
        let wait = try #require(AgentWait(json: data))
        #expect(wait.agent == .codex && wait.cwd == "/work/my \"site\"" && wait.app == "com.apple.Terminal")
        #expect(abs(wait.at - Date.now.timeIntervalSince1970) < 60)
        // Nothing of what was said or asked is kept.
        #expect(!String(decoding: data, as: UTF8.self).contains("SECRET"))
        try send(.codex, "PostToolUse", session: "s2", clears: true)
        #expect(files() == ["codex-s1.json"])
        try send(.codex, "PostToolUse", clears: true)
        #expect(files().isEmpty)
    }

    @Test func claudeWaitsOnceItsPromptHasGoneUnanswered() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.claude, "PermissionRequest")
        #expect(!files().contains { $0.hasSuffix(".json") })
        try send(.claude, "Notification")
        #expect(files() == ["claude-s1.json"])
        try send(.claude, "Stop", clears: true)
        #expect(files().isEmpty)
        // Answered straight away: never a wait.
        try send(.claude, "PermissionRequest")
        try send(.claude, "PostToolUse", clears: true)
        #expect(files().isEmpty)
        // A question that isn't a permission has no request before it.
        try send(.claude, "Notification")
        #expect(files() == ["claude-s1.json"])
    }

    /// The main agent carries on, and even finishes, while its subagent waits.
    @Test func aSubagentsWaitIsItsOwn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.claude, "PermissionRequest", sub: "helper")
        try send(.claude, "PostToolUse", clears: true)
        try send(.claude, "Notification")
        try send(.claude, "Stop", clears: true)
        try send(.claude, "PostToolUse", sub: "other", clears: true)
        #expect(files() == ["claude-s1.json"])
        try send(.claude, "PostToolUse", sub: "helper", clears: true)
        #expect(files().isEmpty)
        try send(.claude, "PermissionRequest", sub: "helper")
        try send(.claude, "Notification")
        try send(.claude, "SessionEnd", clears: true)
        #expect(files().isEmpty)
    }

    @Test func aSessionNameCantLeaveTheFolder() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.codex, "PermissionRequest", session: "../../x")
        #expect(files() == ["codex-x.json"])
        try send(.codex, "PermissionRequest", session: "../..")
        #expect(files() == ["codex-x.json"])
    }

    @Test func withoutItsFolderItDoesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try FileManager.default.removeItem(at: waiting)
        try send(.codex, "PermissionRequest")
        #expect(!FileManager.default.fileExists(atPath: waiting.path))
    }
}

/// Connecting and disconnecting, on settings files in a home folder of its own.
struct AgentHooksTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: "Home-\(UUID().uuidString)")

    private func file(_ agent: CodingAgent, _ text: String?) throws -> URL {
        let file = AgentHooks.settingsFile(agent, home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let text { try Data(text.utf8).write(to: file) }
        return file
    }

    private func read(_ file: URL) throws -> String { try String(contentsOf: file, encoding: .utf8) }

    private func hooks(_ file: URL) throws -> [String: [[String: Any]]] {
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(root["hooks"] as? [String: [[String: Any]]])
    }

    private static let users = """
        {
          "zeta": true,
          "permissions": {
            "allow": [
              "Bash(ls:*)"
            ]
          },
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "say done"
                  }
                ]
              }
            ],
            "PreToolUse": []
          },
          "alpha": 12345678901234567890
        }

        """

    @Test(arguments: CodingAgent.allCases)
    func connectingKeepsTheRestAndDisconnectingPutsItBack(_ agent: CodingAgent) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try file(agent, Self.users)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        try await AgentHooks.connect(agent, home: home)
        #expect(AgentHooks.isConnected(agent, home: home))
        let connected = try hooks(file)
        #expect(Set(connected.keys) == Set(AgentHooks.events(agent).map(\.name) + ["PreToolUse"]))
        // The user's own comes first, where it was.
        #expect(connected["Stop"]?.count == 2)
        #expect((connected["Stop"]?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String == "say done")
        #expect(try read(AgentHooks.backup(of: file)) == Self.users)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o640)

        // Again changes nothing, the backup included.
        let once = try read(file)
        try await AgentHooks.connect(agent, home: home)
        #expect(try read(file) == once)
        #expect(try read(AgentHooks.backup(of: file)) == Self.users)

        try await AgentHooks.disconnect(agent, home: home)
        #expect(try read(file) == Self.users)
        #expect(!AgentHooks.isConnected(agent, home: home))
    }

    @Test(arguments: [nil, "", "{}", "\n"])
    func startsFromNothing(_ text: String?) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try file(.codex, text)
        try await AgentHooks.connect(.codex, home: home)
        #expect(try hooks(file).count == AgentHooks.events(.codex).count)
        try await AgentHooks.disconnect(.codex, home: home)
        #expect(try read(file) == "{}\n")
    }

    @Test(arguments: ["{", "[]", "// mine\n{}", #"{"hooks": []}"#, #"{"hooks": {"Stop": {}}}"#, "{} {}"])
    func aFileItDoesntUnderstandIsLeftAlone(_ text: String) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try file(.claude, text)
        await #expect(throws: AgentHooks.Problem.unreadable) { try await AgentHooks.connect(.claude, home: home) }
        #expect(try read(file) == text)
        #expect(!FileManager.default.fileExists(atPath: AgentHooks.backup(of: file).path))
    }

    @Test func aLinkedSettingsFileStaysALink() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let link = try file(.claude, nil)
        let real = home.appending(path: "dotfiles.json")
        try Data("{}".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try await AgentHooks.connect(.claude, home: home)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(AgentHooks.isConnected(try Data(contentsOf: real)))
    }

    /// Once the app and its script are gone, the entries left in the settings are silent.
    @Test func theCommandIsHarmlessWithoutTheScript() throws {
        for clears in [true, false] {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", AgentHooks.command(.claude, clears: clears)]
            process.environment = ["HOME": home.path]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
    }

    @Test func notPresentUntilTheAgentHasAFolder() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(!AgentHooks.isPresent(.codex, home: home))
        _ = try file(.codex, nil)
        #expect(AgentHooks.isPresent(.codex, home: home))
    }
}
