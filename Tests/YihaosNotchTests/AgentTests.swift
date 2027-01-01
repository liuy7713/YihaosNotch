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
        #expect(AgentAlert([]) == nil && AgentAlert([], areDone: true) == nil)
    }

    @Test func finishedOnesSayDone() throws {
        let one = try #require(AgentAlert([wait(.codex, "api", at: 1)], areDone: true))
        #expect(one.isDone && one.who == "Codex" && one.what == "Done" && one.place == "api")
        let both = try #require(AgentAlert([wait(.codex, "site", at: 3), wait(.claude, "api", at: 2)], areDone: true))
        #expect(both.who == "Claude, Codex" && both.what == "2 done" && both.place == "site +1")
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

    /// A click that doesn't bring the app forward leaves the alert up.
    @Test func clickingEndsItOnlyOnceTheAppIsInFront() {
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update(["a": claude, "b": codex], now: 110)
        let failed = board.choose(["a"])
        #expect(board.opened(desktop, failed, succeeded: false).isEmpty)
        #expect(board.showing(now: 110).count == 2)
        let click = board.choose(["a"])
        #expect(board.opened(desktop, click, succeeded: true) == ["a"])
        #expect(board.showing(now: 110) == [codex])
    }

    @Test func oneLeftBehindByASessionThatDiedGoesInTheEnd() {
        var board = AgentBoard()
        #expect(board.update(["a": claude], now: 101 + AgentBoard.stale) == ["a"])
    }

    /// Going to Codex ends the alert, but doesn't mean the approval was given.
    @Test func whatWasSeenIsStillAskedForUntilTheAgentCarriesOn() {
        let name = "codex-s1-main.json", other = "claude-s2-main.json"
        func asks(_ board: AgentBoard) -> [AgentAsk]? { board.asks(of: .codex, now: 200)["s1"] }
        let up = AgentAsk(at: Date(timeIntervalSince1970: 100)), seen = AgentAsk(at: up.at, isSeen: true)
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update([name: codex, other: claude], now: 110)
        #expect(asks(board) == [up])

        var visited = board
        #expect(visited.activated("com.openai.codex") == [name])
        #expect(visited.showing(now: 200) == [claude] && asks(visited) == [seen])
        // The folder says the same once its file is renamed, and so after a restart.
        #expect(visited.update([other: claude], seen: [name: codex], now: 110).isEmpty)
        #expect(asks(visited) == [seen])
        // Its hooks cleared it.
        #expect(visited.update([:], now: 120).isEmpty && asks(visited) == nil)

        var clicked = board
        let click = clicked.choose([name])
        #expect(clicked.opened("com.openai.codex", click, succeeded: true) == [name] && asks(clicked) == [seen])
        var inFront = AgentBoard(front: "com.openai.codex")
        _ = inFront.update([name: codex], now: 106)
        #expect(inFront.tick(now: 136) == [name] && asks(inFront) == [seen])

        // Asked again long after: the old one going mustn't take the new one with it.
        let again = AgentWait(agent: .codex, cwd: "/work/api", at: 200 + AgentBoard.stale)
        var later = AgentBoard()
        #expect(later.update([name: again], seen: [name: codex], now: again.at + 10).isEmpty)
        #expect(later.showing(now: again.at + 10) == [again] && later.seen.isEmpty)

        // Something wakes it to clear a seen one away, also when that's all there is at launch.
        #expect(visited.seen.isEmpty && visited.nextChange(after: 200) == nil)
        #expect(clicked.nextChange(after: 200) == 101 + AgentBoard.stale)
        var restored = AgentBoard()
        #expect(restored.update([:], seen: [name: codex], now: 200).isEmpty)
        #expect(restored.nextChange(after: 200) == 101 + AgentBoard.stale)
        #expect(restored.tick(now: 101 + AgentBoard.stale) == [name] && restored.nextChange(after: 200) == nil)

        // Gone for good: Codex quit, or it's far too old.
        #expect(clicked.finished(with: "com.openai.codex") == [name] && asks(clicked) == nil)
        #expect(inFront.tick(now: 101 + AgentBoard.stale) == [name] && asks(inFront) == nil)
        // Claude Code says itself whether it's waiting.
        #expect(board.activated(desktop) == [other] && board.seen.isEmpty)
    }

    @Test func doneShowsForAMinuteOfTheUserBeingThere() {
        var board = AgentBoard(front: "com.apple.Safari")
        #expect(board.update([:], done: ["a.done": claude], now: 100).isEmpty)
        // It may be sent straight on.
        #expect(board.showingDone(now: 102).isEmpty && board.nextChange(after: 100) == 103)
        #expect(board.tick(now: 103).isEmpty && board.showingDone(now: 103) == [claude])
        #expect(board.nextChange(after: 103) == 163)
        #expect(board.tick(now: 162, idle: 50).isEmpty)
        #expect(board.tick(now: 163) == ["a.done"])
        #expect(board.showingDone(now: 163).isEmpty && board.nextChange(after: 163) == nil)
    }

    @Test func doneWaitsForSomeoneWhoWentAway() {
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update([:], done: ["a.done": claude], now: 100, idle: 300)
        for now in stride(from: 103.0, to: 2000, by: 5) { #expect(board.tick(now: now, idle: now).isEmpty) }
        #expect(board.showingDone(now: 2000) == [claude])
        #expect(board.nextChange(after: 2000) == 2005)
        // Back: the minute starts now.
        #expect(board.tick(now: 2005, idle: 1).isEmpty && board.nextChange(after: 2005) == 2065)
        #expect(board.tick(now: 2065) == ["a.done"])
        // Never back.
        _ = board.update([:], done: ["a.done": claude], now: 100, idle: 300)
        #expect(board.tick(now: 101 + AgentBoard.stale, idle: 9999) == ["a.done"])
    }

    /// The user may be reading another of the sessions in there.
    @Test func doneShowsBrieflyInItsOwnApp() {
        var board = AgentBoard(front: desktop)
        #expect(board.update([:], done: ["a.done": claude], now: 100).isEmpty)
        #expect(board.showingDone(now: 102).isEmpty && board.nextChange(after: 100) == 103)
        #expect(board.tick(now: 103).isEmpty && board.showingDone(now: 103) == [claude])
        #expect(board.nextChange(after: 103) == 111)
        #expect(board.tick(now: 110).isEmpty && board.showingDone(now: 110) == [claude])
        #expect(board.tick(now: 111) == ["a.done"])
        #expect(board.showingDone(now: 111).isEmpty && board.nextChange(after: 111) == nil)

        // Away with the app left in front: it's there when they're back.
        _ = board.update([:], done: ["a.done": claude], now: 100, idle: 300)
        #expect(board.tick(now: 900, idle: 900).isEmpty && board.showingDone(now: 900) == [claude])
        #expect(!board.areNoticed(board.requests(now: 900)))
        #expect(board.tick(now: 905, idle: 1).isEmpty && board.nextChange(after: 905) == 913)
        #expect(board.areNoticed(board.requests(now: 905)))
        #expect(board.tick(now: 913) == ["a.done"])

        // Off to another app meanwhile: the usual minute, from when it first showed.
        _ = board.update([:], done: ["a.done": claude], now: 103)
        #expect(board.activated("com.apple.Safari").isEmpty && board.nextChange(after: 105) == 163)
        #expect(board.tick(now: 111).isEmpty && board.tick(now: 163) == ["a.done"])
    }

    /// Several that wait in the app in front go quiet there; they mustn't keep another's finish
    /// from being said.
    @Test func doneShowsOnceWhatWaitsHasGoneQuiet() {
        var board = AgentBoard(front: desktop)
        let other = AgentWait(agent: .claude, cwd: "/work/other", at: 100)
        let waiting = ["a": claude, "b": other]
        _ = board.update(waiting, now: 110)
        #expect(board.update(waiting, done: ["c.done": claude], now: 120).isEmpty)
        #expect(board.showingDone(now: 120).isEmpty && board.nextChange(after: 120) == 140)
        #expect(board.tick(now: 140).isEmpty && board.showing(now: 140).isEmpty)
        #expect(board.showingDone(now: 140) == [claude] && board.nextChange(after: 140) == 148)
        #expect(board.tick(now: 148) == ["c.done"] && board.waits == waiting)
    }

    /// Touched just before it came up, and not since: they had left. A touch while it's up counts,
    /// also if something covered it later, and another finish has a time of its own.
    @Test func doneStartsAgainWhenAllWasTouchedBefore() {
        var board = AgentBoard(front: desktop)
        func finish(at: TimeInterval = 100) { _ = board.update([:], done: ["a.done": AgentWait(agent: .claude, cwd: "/a", at: at)], now: at, idle: 1) }
        finish()
        #expect(board.tick(now: 103, idle: 4).isEmpty && board.nextChange(after: 103) == 111)
        #expect(board.tick(now: 111, idle: 12).isEmpty && board.showingDone(now: 111).count == 1)
        #expect(!board.areNoticed(board.requests(now: 111)) && board.nextChange(after: 111) == 116)
        #expect(board.tick(now: 200, idle: 1).isEmpty && board.nextChange(after: 200) == 208)
        // Only once: they read on.
        #expect(board.tick(now: 208, idle: 9) == ["a.done"])

        finish()
        _ = board.tick(now: 103, idle: 4)
        board.cover(true, now: 107, idle: 1)
        #expect(board.tick(now: 150, idle: 44).isEmpty && board.nextChange(after: 150) == 101 + AgentBoard.stale)
        board.cover(false, now: 160, idle: 3)
        #expect(board.nextChange(after: 160) == 164 && board.tick(now: 164, idle: 7) == ["a.done"])

        finish()
        _ = board.tick(now: 103, idle: 0)
        // They had left as it came up, and another began to wait: all of it is still to come.
        finish()
        _ = board.tick(now: 103, idle: 4)
        let done = board.done, other = AgentWait(agent: .claude, cwd: "/b", at: 105, app: "com.apple.Terminal")
        _ = board.update(["b": other], done: done, now: 110, idle: 11)
        #expect(board.showingDone(now: 110).isEmpty)
        #expect(board.update([:], done: done, now: 120, idle: 21).isEmpty && board.showingDone(now: 120).count == 1)
        #expect(board.tick(now: 130, idle: 1).isEmpty && board.nextChange(after: 130) == 138)

        finish()
        _ = board.tick(now: 103, idle: 0)
        // Overdue, as its wake-up was put off: at once.
        #expect(board.nextChange(after: 111) == 111 && board.nextChange(after: 111.25) == 111.25)
        finish(at: 108)
        #expect(board.tick(now: 111).isEmpty && board.nextChange(after: 111) == 119)
        #expect(board.tick(now: 119) == ["a.done"])
    }

    @Test func doneGoesOnceItsAppIsVisited() {
        var board = AgentBoard(front: "com.apple.Safari")
        #expect(board.update([:], done: ["a.done": claude, "b.done": codex], now: 110).isEmpty)
        let failed = board.choose(["a.done"])
        #expect(board.opened(desktop, failed, succeeded: false).isEmpty)
        #expect(board.activated(desktop) == ["a.done"])
        var clicked = board
        let click = clicked.choose(["b.done"])
        #expect(clicked.opened("com.openai.codex", click, succeeded: true) == ["b.done"])
        #expect(board.finished(with: "com.openai.codex") == ["b.done"])
    }

    /// One that can't go on comes first, and the other's minute doesn't run meanwhile.
    @Test func waitingComesBeforeDone() {
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update(["b": codex], done: ["a.done": claude], now: 106)
        #expect(board.showing(now: 106) == [codex] && board.showingDone(now: 106).isEmpty)
        #expect(board.tick(now: 500).isEmpty && board.looked(at: board.requests(now: 500)).isEmpty)
        #expect(board.update([:], done: ["a.done": claude], now: 501).isEmpty)
        #expect(board.showingDone(now: 501) == [claude] && board.nextChange(after: 501) == 561)
        // The panel said so.
        let said = board.requests(now: 502)
        #expect(board.looked(at: said) == ["a.done"])
        // Finished again since: that hasn't been said.
        let again = AgentWait(agent: .claude, cwd: "/work/site", at: 510)
        _ = board.update([:], done: ["a.done": again], now: 512)
        #expect(board.looked(at: said).isEmpty && board.showingDone(now: 520) == [again])
    }

    /// It finished something more while its app was on its way.
    @Test func openingAFinishedOneLeavesALaterFinish() {
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update([:], done: ["a.done": claude], now: 110)
        let click = board.choose(["a.done"])
        let again = AgentWait(agent: .claude, cwd: "/work/site", at: 120)
        _ = board.update([:], done: ["a.done": again], now: 121)
        #expect(board.opened(desktop, click, succeeded: true).isEmpty)
        #expect(board.showingDone(now: 130) == [again])
    }

    @Test func finishingAgainStartsItsMinuteAfresh() {
        var board = AgentBoard(front: "com.apple.Safari")
        _ = board.update([:], done: ["a.done": claude], now: 103)
        let again = AgentWait(agent: .claude, cwd: "/work/site", at: 150)
        _ = board.update([:], done: ["a.done": again], now: 153)
        #expect(board.tick(now: 163).isEmpty && board.showingDone(now: 163) == [again])
        #expect(board.tick(now: 213) == ["a.done"])
    }

    @Test func newestFirst() {
        var board = AgentBoard()
        let later = AgentWait(agent: .claude, cwd: "/work/later", at: 200)
        _ = board.update(["a": claude, "b": later], now: 300)
        #expect(board.showing(now: 300) == [later, claude])
    }
}

/// The hook script, run as the agents run it, on a folder of its own. One test at a time:
/// some start many short processes, and others time a wait.
@Suite(.serialized)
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
                      clears: Bool = false, app: String? = "com.apple.Terminal",
                      type: String? = nil, turn: String? = nil, tool: String? = nil, input: Any? = nil) throws {
        var payload: [String: Any] = ["hook_event_name": event, "session_id": session, "cwd": "/work/my \"site\"",
                                      "prompt": "SECRET", "tool_input": ["command": "SECRET\nline"]]
        payload["agent_id"] = sub
        payload["turn_id"] = turn
        payload["tool_name"] = tool
        if let input { payload["tool_input"] = input }
        payload["notification_type"] = type ?? (event == "Notification" ? "permission_prompt" : nil)
        let run = try start(agent, payload: payload, clears: clears, app: app)
        let said = try run.output.fileHandleForReading.readToEnd() ?? Data()
        run.process.waitUntilExit()
        #expect(run.process.terminationStatus == 0)
        #expect(said.isEmpty, "\(String(decoding: said, as: UTF8.self))")
    }

    /// Starts the script on one event without waiting for it.
    private func start(_ agent: CodingAgent, payload: [String: Any], clears: Bool = false,
                       app: String? = "com.apple.Terminal") throws -> (process: Process, output: Pipe) {
        try start(agent, json: JSONSerialization.data(withJSONObject: payload), clears: clears, app: app)
    }

    private func start(_ agent: CodingAgent, json: Data, clears: Bool,
                       app: String? = "com.apple.Terminal") throws -> (process: Process, output: Pipe) {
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
        try input.fileHandleForWriting.write(contentsOf: json)
        try input.fileHandleForWriting.close()
        return (process, output)
    }

    private static var permissionNotice: [String: Any] {
        ["hook_event_name": "Notification", "session_id": "s1", "cwd": "/work", "notification_type": "permission_prompt"]
    }

    /// What the app shows: the `.json` files.
    private func waits() -> [String] { files().filter { $0.hasSuffix(".json") } }

    /// Without the script's own hidden marks.
    private func files() -> [String] { allFiles().filter { !$0.hasPrefix(".") } }

    private func allFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: waiting.path)) ?? []).sorted()
    }

    @Test func codexWaitsFromTheRequestUntilItCarriesOn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.codex, "PermissionRequest")
        #expect(files() == ["codex-s1-main.json"])
        let data = try Data(contentsOf: waiting.appending(path: "codex-s1-main.json"))
        let wait = try #require(AgentWait(json: data))
        #expect(wait.agent == .codex && wait.cwd == "/work/my \"site\"" && wait.app == "com.apple.Terminal")
        #expect(abs(wait.at - Date.now.timeIntervalSince1970) < 60)
        // Nothing of what was said or asked is kept.
        #expect(!String(decoding: data, as: UTF8.self).contains("SECRET"))
        try send(.codex, "PostToolUse", session: "s2", clears: true)
        #expect(files() == ["codex-s1-main.json"])
        try send(.codex, "PostToolUse", clears: true)
        #expect(files().isEmpty)
    }

    /// Codex runs other tools while an approval is up: only the tool that asked ends its wait.
    @Test(arguments: [false, true]) func onlyTheToolThatAskedEndsItsWait(_ isSeen: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let name = "codex-s1-main.json"
        func ask(_ command: String, turn: String = "t1") throws {
            // Codex adds these to what it asks, and not to what it reports.
            try send(.codex, "PermissionRequest", turn: turn, tool: "Bash",
                     input: ["command": command, "description": "why", "sandbox_permissions": "require_escalated"])
            if isSeen { endAsRead(name, isSeen: true, in: waiting) }
        }
        func done(_ command: String, turn: String = "t1", tool: String = "Bash") throws {
            try send(.codex, "PostToolUse", clears: true, turn: turn, tool: tool, input: ["command": command])
        }
        let up = [isSeen ? "codex-s1-main.seen" : name]

        try ask("SECRET one")
        #expect(files() == up)
        let before = try Data(contentsOf: waiting.appending(path: up[0]))
        #expect(!String(decoding: before, as: UTF8.self).contains("SECRET"))
        // Another tool, another command, another session, a helper, and a turn that was stopped.
        try send(.codex, "PostToolUse", clears: true, turn: "t1", tool: "mcp__fs__read", input: ["path": "/a"])
        try done("SECRET two")
        try done("SECRET one", tool: "apply_patch")
        try send(.codex, "PostToolUse", session: "s2", clears: true, turn: "t1", tool: "Bash", input: ["command": "SECRET one"])
        try send(.codex, "PostToolUse", sub: "helper", clears: true, turn: "t1", tool: "Bash", input: ["command": "SECRET one"])
        try done("SECRET one", turn: "t0")
        try send(.codex, "Stop", clears: true, turn: "t0")
        // The user added to the turn that's asking.
        try send(.codex, "UserPromptSubmit", clears: true, turn: "t1")
        #expect(files() == up)
        #expect(try Data(contentsOf: waiting.appending(path: up[0])) == before)
        try done("SECRET one")
        #expect(files().isEmpty)

        // Two at once, one of them twice: over with the last.
        try ask("a")
        try ask("b")
        try ask("a")
        #expect(files() == up)
        for command in ["a", "b"] {
            try done(command)
            #expect(files() == up)
            #expect(AgentWait(json: try Data(contentsOf: waiting.appending(path: up[0]))) != nil)
        }
        try done("a")
        #expect(files().isEmpty)

        // The end of its turn, the start of another, and the end of the session.
        for (event, turn) in [("Stop", "t1"), ("UserPromptSubmit", "t2"), ("SessionEnd", nil)] {
            try ask("a")
            try send(.codex, event, clears: true, turn: turn)
            #expect(files().isEmpty, "\(event)")
        }
        // What was asked in an earlier turn isn't waited for with what's asked in this one.
        try ask("a")
        try ask("b", turn: "t2")
        try done("b", turn: "t2")
        #expect(files().isEmpty)
    }

    @Test func otherToolsAreKnownByAllTheirInput() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let input: [String: Any] = ["path": "/a", "description": "SECRET", "deep": ["x": 1, "é": [true, NSNull()]]]
        func done(_ input: [String: Any]) throws {
            try send(.codex, "PostToolUse", clears: true, turn: "t1", tool: "mcp__fs__write", input: input)
        }
        try send(.codex, "PermissionRequest", turn: "t1", tool: "mcp__fs__write", input: input)
        let note = try String(contentsOf: waiting.appending(path: "codex-s1-main.json"), encoding: .utf8)
        #expect(!note.contains("SECRET") && !note.contains("path"))
        try done(["path": "/b"])
        // The tool's own argument, not a reason Codex added.
        try done(input.merging(["description": "other"]) { $1 })
        #expect(files().count == 1)
        try done(input)
        #expect(files().isEmpty)
    }

    /// Codex can report on a turn after the next has begun: what the next waits for stays.
    @Test(arguments: [false, true]) func anEarlierTurnLeavesTheApprovalsOfThisOne(_ isSeen: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let name = "codex-s1-main.json"
        let up = isSeen ? "codex-s1-main.seen" : name
        func ask(_ command: String, _ turn: String) throws {
            try send(.codex, "PermissionRequest", turn: turn, tool: "Bash", input: ["command": command])
        }
        func see() { if isSeen { endAsRead(name, isSeen: true, in: waiting) } }
        func done(_ command: String, _ turn: String) throws {
            try send(.codex, "PostToolUse", clears: true, turn: turn, tool: "Bash", input: ["command": command])
        }
        func note() throws -> Data { try Data(contentsOf: waiting.appending(path: up)) }

        try send(.codex, "UserPromptSubmit", clears: true, turn: "t1")
        try send(.codex, "UserPromptSubmit", clears: true, turn: "t2")
        try ask("a", "t2")
        try ask("b", "t2")
        see()
        let before = try note()
        try ask("a", "t1")
        try send(.codex, "UserPromptSubmit", clears: true, turn: "t1")
        try done("a", "t1")
        try send(.codex, "Stop", clears: true, turn: "t1")
        #expect(files() == [up])
        #expect(try note() == before)
        // Each of its own goes with its tool, and the rest with its turn.
        try done("a", "t2")
        #expect(files() == [up] && open(up) == 1)
        try send(.codex, "Stop", clears: true, turn: "t2")
        #expect(files().isEmpty)

        // A turn that wasn't seen to begin is a new one: only what it asks for counts.
        try ask("a", "t2")
        try ask("b", "t3")
        see()
        #expect(open(up) == 1)
        let unseen = try note()
        try ask("a", "t2")
        try send(.codex, "UserPromptSubmit", clears: true, turn: "t2")
        try send(.codex, "Stop", clears: true, turn: "t2")
        #expect(files() == [up])
        #expect(try note() == unseen)
        try done("b", "t3")
        #expect(files().isEmpty)
    }

    /// A note with something from two turns, whichever way that came about.
    @Test(arguments: ["json", "seen"]) func aLateEndClearsOnlyItsOwnApproval(_ kind: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let name = "codex-s1-main.\(kind)"
        for turn in ["t1", "t2"] { try send(.codex, "UserPromptSubmit", clears: true, turn: turn) }
        try Data(#"{"agent":"codex","cwd":"/a","at":1,"app":"","asks":["t1.5","t2.6"]}"#.utf8)
            .write(to: waiting.appending(path: name))
        try send(.codex, "Stop", clears: true, turn: "t1")
        #expect(files() == [name] && open(name) == 1)
        try send(.codex, "Stop", clears: true, turn: "t2")
        #expect(files().isEmpty)
    }

    /// The checksums of what a note says is still waited for.
    private func open(_ name: String) -> Int {
        struct Note: Decodable { let asks: [String] }
        let data = (try? Data(contentsOf: waiting.appending(path: name))) ?? Data()
        return (try? JSONDecoder().decode(Note.self, from: data))?.asks.count ?? 0
    }

    /// Many tools take a command as one argument of several.
    @Test(arguments: [false, true]) func theSameCommandElsewhereIsAnotherRequest(_ isSeen: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let name = "codex-s1-main.json"
        var up: Int { open(isSeen ? "codex-s1-main.seen" : name) }
        func ask(_ project: String) throws {
            try send(.codex, "PermissionRequest", turn: "t1", tool: "mcp__jobs__run", input: ["command": "build", "project": project])
            if isSeen { endAsRead(name, isSeen: true, in: waiting) }
        }
        func done(_ project: String) throws {
            try send(.codex, "PostToolUse", clears: true, turn: "t1", tool: "mcp__jobs__run",
                     input: ["command": "build", "project": project])
        }
        try ask("A")
        #expect(up == 1)
        try done("B")
        #expect(up == 1)
        try ask("B")
        #expect(up == 2)
        try done("C")
        #expect(up == 2)
        try done("A")
        #expect(up == 1)
        try done("A")
        #expect(up == 1)
        try done("B")
        #expect(files().isEmpty)
    }

    /// The order of keys means nothing, at any depth; the order of a list does.
    @Test(arguments: [false, true]) func keysInAnotherOrderAreTheSameRequest(_ isSeen: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let name = "codex-s1-main.json"
        // As text, to choose the order.
        func event(_ event: String, _ input: String) throws {
            let json = #"{"hook_event_name":"\#(event)","session_id":"s1","cwd":"/a","turn_id":"t1","tool_name":"mcp__jobs__run","tool_input":\#(input)}"#
            let run = try start(.codex, json: Data(json.utf8), clears: event == "PostToolUse")
            _ = try run.output.fileHandleForReading.readToEnd()
            run.process.waitUntilExit()
            #expect(run.process.terminationStatus == 0)
        }
        for (asked, other, same) in [
            (#"{"target":{"x":1,"y":2}}"#, #"{"target":{"x":2,"y":1}}"#, #"{"target":{"y":2,"x":1}}"#),
            (#"{"a":[{"x":1,"y":[1,2]}],"b":0}"#, #"{"b":0,"a":[{"y":[2,1],"x":1}]}"#, #"{"b":0,"a":[{"y":[1,2],"x":1}]}"#),
            // Nothing in it, but not the same nothing.
            (#"{"a":{},"b":1}"#, #"{"b":1,"a":[]}"#, #"{"b":1,"a":{}}"#),
            (#"{"a":[],"b":1}"#, #"{"b":1,"a":{}}"#, #"{"b":1,"a":[]}"#),
            (#"{"a":null,"b":false}"#, #"{"b":false}"#, #"{"b":false,"a":null}"#),
            (#"{"a":null,"b":false}"#, #"{"b":null,"a":null}"#, #"{"b":false,"a":null}"#),
        ] {
            try event("PermissionRequest", asked)
            if isSeen { endAsRead(name, isSeen: true, in: waiting) }
            try event("PostToolUse", other)
            #expect(files() == [isSeen ? "codex-s1-main.seen" : name])
            try event("PostToolUse", same)
            #expect(files().isEmpty, "\(asked)")
        }
    }

    /// Written by the script before it noted what asked.
    @Test func anOlderNoteEndsAsItUsedTo() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        for event in ["PostToolUse", "UserPromptSubmit", "Stop"] {
            try Data(#"{"agent":"codex","cwd":"/a","at":1,"app":""}"#.utf8).write(to: waiting.appending(path: "codex-s1-main.json"))
            try send(.codex, event, clears: true, turn: "t1", tool: "Bash", input: ["command": "a"])
            #expect(files().isEmpty, "\(event)")
        }
    }

    @Test func oneThatWasSeenStaysUntilItsAgentCarriesOn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.codex, "PermissionRequest")
        try send(.codex, "PermissionRequest", sub: "helper")
        let main = "codex-s1-main.json", helper = "codex-s1-helper.json"
        #expect(Set(AgentService.waits(in: waiting).found.keys) == [main, helper])
        endAsRead(main, isSeen: true, in: waiting)
        endAsRead(helper, isSeen: true, in: waiting)
        #expect(files() == ["codex-s1-helper.seen", "codex-s1-main.seen"])
        #expect(AgentService.waits(in: waiting).found.isEmpty)
        #expect(Set(AgentService.waits(in: waiting).seen.keys) == [main, helper])
        // Asked for again, and seen again.
        try send(.codex, "PermissionRequest")
        #expect(files() == ["codex-s1-helper.seen", main])
        endAsRead(main, isSeen: true, in: waiting)
        #expect(files().count == 2)

        try send(.codex, "PostToolUse", clears: true)
        #expect(files() == ["codex-s1-helper.seen"])
        // Cleared just before the app got to it.
        endAsRead(main, isSeen: true, in: waiting)
        #expect(files() == ["codex-s1-helper.seen"])
        try send(.codex, "SessionEnd", clears: true)
        #expect(files().isEmpty)
        try send(.codex, "PermissionRequest")
        endAsRead(main, isSeen: false, in: waiting)
        #expect(files().isEmpty)
    }

    @Test func claudeWaitsOnceItsPromptHasGoneUnanswered() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.claude, "PermissionRequest")
        #expect(!files().contains { $0.hasSuffix(".json") })
        try send(.claude, "Notification")
        #expect(files() == ["claude-s1-main.json"])
        try send(.claude, "Stop", clears: true)
        #expect(files().isEmpty)
        // Answered straight away: never a wait.
        try send(.claude, "PermissionRequest")
        try send(.claude, "PostToolUse", clears: true)
        #expect(files().isEmpty)
        // A question that isn't a permission has no request before it.
        try send(.claude, "Notification", type: "elicitation_dialog")
        #expect(files() == ["claude-s1-main.json"])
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
        #expect(files() == ["claude-s1-helper.json"])
        try send(.claude, "PostToolUse", sub: "helper", clears: true)
        #expect(files().isEmpty)
        try send(.claude, "PermissionRequest", sub: "helper")
        try send(.claude, "Notification")
        try send(.claude, "SessionEnd", clears: true)
        #expect(files().isEmpty)
    }

    /// Two subagents asking at once: the alert stays until both have carried on.
    @Test func eachWaitingSubagentCounts() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.claude, "PermissionRequest", sub: "a")
        try send(.claude, "PermissionRequest", sub: "b")
        try send(.claude, "Notification")
        #expect(files() == ["claude-s1-a.json", "claude-s1-b.json"])
        try send(.claude, "PostToolUse", sub: "b", clears: true)
        #expect(files() == ["claude-s1-a.json"])
        try send(.claude, "PostToolUse", sub: "a", clears: true)
        #expect(files().isEmpty)
        // A second prompt in a session already waiting is its own wait too.
        try send(.codex, "PermissionRequest", sub: "a")
        try send(.codex, "PermissionRequest")
        #expect(files() == ["codex-s1-a.json", "codex-s1-main.json"])
        try send(.codex, "Stop", clears: true)
        #expect(files() == ["codex-s1-a.json"])
    }

    /// The permission notification can come twice for the same asks: the second adds
    /// nothing, so nothing is left once both have carried on.
    @Test func aRepeatedNotificationAddsNoWait() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.claude, "PermissionRequest", sub: "a")
        try send(.claude, "PermissionRequest", sub: "b")
        try send(.claude, "Notification")
        #expect(waits() == ["claude-s1-a.json", "claude-s1-b.json"])
        try send(.claude, "Notification")
        #expect(waits() == ["claude-s1-a.json", "claude-s1-b.json"])
        try send(.claude, "PostToolUse", sub: "a", clears: true)
        try send(.claude, "PostToolUse", sub: "b", clears: true)
        #expect(waits().isEmpty)
        // Still nothing, until the main agent carries on.
        try send(.claude, "Notification")
        #expect(waits().isEmpty)
        #expect(allFiles() == [".claude-s1.shown"])
        try send(.claude, "Stop", clears: true)
        #expect(allFiles().isEmpty)
    }

    /// The same notification twice at the same moment, as agents run hooks side by side:
    /// still no wait of its own, trial after trial. (Before the session lock and the mark
    /// coming first, about one in ten added one.)
    @Test func repeatedNotificationsAtOnceAddNoWait() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let ask = Data(#"{"agent":"claude","cwd":"/work","at":1,"app":""}"#.utf8)
        var phantoms = 0
        for _ in 0..<(everyCase ? 100 : 40) {
            for name in try FileManager.default.contentsOfDirectory(atPath: waiting.path) {
                try FileManager.default.removeItem(at: waiting.appending(path: name))
            }
            for sub in ["a", "b"] { try ask.write(to: waiting.appending(path: "claude-s1-\(sub).asked")) }
            let runs = try (0..<2).map { _ in try start(.claude, payload: Self.permissionNotice) }
            for run in runs {
                _ = try run.output.fileHandleForReading.readToEnd()
                run.process.waitUntilExit()
                #expect(run.process.terminationStatus == 0)
            }
            if waits() != ["claude-s1-a.json", "claude-s1-b.json"] { phantoms += 1 }
        }
        #expect(phantoms == 0)
        #expect(!allFiles().contains(".claude-s1.lock"))
    }

    /// A lock that's held is waited for briefly, then gone past: the agent is never held up.
    @Test func aHeldLockIsWaitedForBriefly() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let lock = waiting.appending(path: ".claude-s1.lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        // Never too old, however long a busy machine takes to get round to it.
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(3600)], ofItemAtPath: lock.path)
        let began = Date.now
        try send(.claude, "Notification", session: "s1")
        // It did wait, about a second, and then went ahead rather than for ever: this only
        // comes back once it has. (How long at most would be a test of the machine.)
        #expect(Date.now.timeIntervalSince(began) > 0.5)
        #expect(waits() == ["claude-s1-main.json"])
        // Someone else's: left alone.
        #expect(FileManager.default.fileExists(atPath: lock.path))
    }

    /// Where it can't write (a full disk, a folder that's locked) it still succeeds, or the
    /// agent would show its user that a hook failed. Nor does it wait for a lock nobody has.
    @Test func whereItCantWriteItStillSucceeds() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: waiting.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try prepare()
        try send(.claude, "UserPromptSubmit", clears: true)
        try send(.claude, "PermissionRequest")
        // Began long ago, so its end is news.
        try Data("100 - \n".utf8).write(to: waiting.appending(path: ".claude-s1.began"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: waiting.path)
        for type in ["permission_prompt", "idle_prompt", "agent_needs_input"] { try send(.claude, "Notification", type: type) }
        for event in ["PostToolUse", "Stop", "UserPromptSubmit", "SessionEnd"] { try send(.claude, event, clears: true) }
    }

    /// One left behind by a run that was stopped is cleared and taken. (A run that only went
    /// past it, as for a held one, would leave it there.)
    @Test func aStaleLockIsCleared() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let lock = waiting.appending(path: ".claude-s1.lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-60)], ofItemAtPath: lock.path)
        try send(.claude, "Notification")
        #expect(waits() == ["claude-s1-main.json"])
        #expect(!FileManager.default.fileExists(atPath: lock.path))
    }

    /// A permission prompt whose request wasn't seen (connected while it was up) still shows,
    /// as the main agent's, and goes when the main agent carries on.
    @Test func anUnseenPromptIsTheMainAgentsAndClears() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.claude, "Notification")
        #expect(waits() == ["claude-s1-main.json"])
        try send(.claude, "Stop", clears: true)
        #expect(files().isEmpty)
        // A question, idle or a background agent: the main agent's, whatever else waits.
        try send(.claude, "PermissionRequest", sub: "a")
        try send(.claude, "Notification")
        for type in ["idle_prompt", "agent_needs_input", "elicitation_dialog"] {
            try send(.claude, "Notification", type: type)
        }
        #expect(waits() == ["claude-s1-a.json", "claude-s1-main.json"])
        try send(.claude, "UserPromptSubmit", clears: true)
        #expect(waits() == ["claude-s1-a.json"])
        try send(.claude, "SessionEnd", clears: true)
        #expect(allFiles().isEmpty)
    }

    /// It works inside its folder: files beside it, even named as its own, are left alone.
    @Test func filesOutsideItsFolderAreLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let beside = folder.appending(path: "claude-s1-main.json")
        try Data("mine".utf8).write(to: beside)
        try send(.claude, "Notification")
        try send(.claude, "SessionEnd", clears: true)
        try send(.claude, "Stop", session: "", clears: true)
        #expect(try String(contentsOf: beside, encoding: .utf8) == "mine")
        #expect(files().isEmpty)
    }

    @Test func aSessionNameCantLeaveTheFolder() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try send(.codex, "PermissionRequest", session: "../../x")
        #expect(files() == ["codex-x-main.json"])
        try send(.codex, "PermissionRequest", session: "../..")
        #expect(files() == ["codex-x-main.json"])
    }

    @Test func withoutItsFolderItDoesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try FileManager.default.removeItem(at: waiting)
        try send(.codex, "PermissionRequest")
        #expect(!FileManager.default.fileExists(atPath: waiting.path))
    }
}

/// When the hook script says something long is done. On a folder of its own, like the rest.
struct AgentDoneScriptTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "Agents-\(UUID().uuidString)")
    private var waiting: URL { folder.appending(path: "waiting") }

    private static let report = "<task-notification>\n<task-id>x</task-id>"

    private func prepare() throws {
        try FileManager.default.createDirectory(at: waiting, withIntermediateDirectories: true)
        try Data(AgentHookScript.text.utf8).write(to: folder.appending(path: "hook.sh"))
    }

    private func send(_ agent: CodingAgent, _ event: String, sub: String? = nil, turn: String? = nil,
                      background: [String] = [], again: Bool = false, prompt: String = "SECRET",
                      type: String? = nil, entrypoint: String? = nil) throws {
        var payload: [String: Any] = ["hook_event_name": event, "session_id": "s1", "cwd": "/work/site"]
        payload["agent_id"] = sub
        payload["turn_id"] = turn
        payload["notification_type"] = type
        switch event {
        case "UserPromptSubmit": payload["prompt"] = prompt
        case "Stop":
            payload["stop_hook_active"] = again
            payload["last_assistant_message"] = "SECRET"
            payload["background_tasks"] = background.map { ["type": $0, "status": "running", "description": "SECRET"] }
        default: break
        }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [folder.appending(path: "hook.sh").path, agent.rawValue]
            + (["PermissionRequest", "Notification"].contains(event) ? [] : ["clear"])
        process.environment = ["YIHAOS_NOTCH_WAITING": waiting.path, "PATH": "/usr/bin:/bin",
                               "__CFBundleIdentifier": "com.apple.Terminal"]
        process.environment?["CLAUDE_CODE_ENTRYPOINT"] = entrypoint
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

    /// The user's prompt, sent `ago` seconds earlier.
    private func prompt(_ agent: CodingAgent, ago: Int, turn: String? = nil, entrypoint: String? = nil) throws {
        try send(agent, "UserPromptSubmit", turn: turn, entrypoint: entrypoint)
        if entrypoint?.hasPrefix("sdk") != true { try backdate(agent, by: ago) }
    }

    private func backdate(_ agent: CodingAgent, by ago: Int) throws {
        let file = waiting.appending(path: ".\(agent.rawValue)-s1.began")
        let text = try String(contentsOf: file, encoding: .utf8)
        let end = try #require(text.firstIndex(of: " "))
        let at = try #require(Int(text[..<end]))
        try "\(at - ago)\(text[end...])".write(to: file, atomically: true, encoding: .utf8)
    }

    private func files() -> [String] { allFiles().filter { !$0.hasPrefix(".") } }

    private func allFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: waiting.path)) ?? []).sorted()
    }

    @Test(arguments: CodingAgent.allCases) func somethingLongIsDoneUntilItCarriesOn(_ agent: CodingAgent) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let done = "\(agent.rawValue)-s1-main.done"
        // Too short to say.
        try prompt(agent, ago: 30, turn: "t1")
        try send(agent, "Stop", turn: "t1")
        #expect(files().isEmpty)

        for (event, sub) in [("UserPromptSubmit", nil), ("PostToolUse", nil), ("PermissionRequest", nil),
                             ("PostToolUse", "helper")] as [(String, String?)] {
            try prompt(agent, ago: 90, turn: "t2")
            try send(agent, "PostToolUse", turn: "t2")
            try send(agent, "Stop", turn: "t2")
            #expect(files() == [done])
            let data = try Data(contentsOf: waiting.appending(path: done))
            #expect(!String(decoding: data, as: UTF8.self).contains("SECRET"))
            let notes = AgentService.waits(in: waiting)
            #expect(notes.done[done]?.agent == agent && notes.done[done]?.app == "com.apple.Terminal")
            #expect(notes.found.isEmpty && notes.seen.isEmpty)
            try send(agent, event, sub: sub, turn: "t3")
            // A helper still at it says nothing about the main agent.
            #expect(files().contains(done) == (sub != nil), "\(event)")
            try send(agent, "SessionEnd")
        }
        // It outlasts its session, which may be closed long before the user is back.
        #expect(allFiles() == [done])
        endAsRead(done, isSeen: false, in: waiting)
        #expect(allFiles().isEmpty)
    }

    /// Codex says so when the user adds to the turn it's on; the work began before that.
    @Test func addingToATurnDoesntStartItAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try prompt(.codex, ago: 90, turn: "t1")
        try send(.codex, "UserPromptSubmit", turn: "t1")
        try send(.codex, "Stop", turn: "t1")
        #expect(files() == ["codex-s1-main.done"])
        // Stopped by the user, which nothing says; the next turn is its own.
        try prompt(.codex, ago: 90, turn: "t2")
        try send(.codex, "UserPromptSubmit", turn: "t3")
        try send(.codex, "Stop", turn: "t3")
        #expect(files().isEmpty)
    }

    private func began(_ agent: CodingAgent) throws -> String {
        try String(contentsOf: waiting.appending(path: ".\(agent.rawValue)-s1.began"), encoding: .utf8)
    }

    /// Codex can report on a turn after the next has begun.
    @Test func whatAnEarlierTurnReportsLateChangesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let done = "codex-s1-main.done"
        for turn in ["t0", "t1"] {
            try prompt(.codex, ago: 0, turn: turn)
            try send(.codex, "Stop", turn: turn)
        }
        try prompt(.codex, ago: 90, turn: "t2")
        let before = try began(.codex)
        for turn in ["t1", "t0"] {
            for event in ["Stop", "PostToolUse", "UserPromptSubmit"] { try send(.codex, event, turn: turn) }
            try send(.codex, "Stop", turn: turn, again: true)
        }
        #expect(files().isEmpty)
        #expect(try began(.codex) == before)
        // Its own end still counts from its own beginning.
        try send(.codex, "Stop", turn: "t2")
        #expect(files() == [done])
        let note = try Data(contentsOf: waiting.appending(path: done))
        for turn in ["t1", "t0"] {
            for event in ["PostToolUse", "Stop", "UserPromptSubmit"] { try send(.codex, event, turn: turn) }
        }
        #expect(files() == [done])
        #expect(try Data(contentsOf: waiting.appending(path: done)) == note)
        // Sent on by a hook, it works on and is done again.
        try send(.codex, "PostToolUse", turn: "t2")
        #expect(files().isEmpty)
        try send(.codex, "Stop", turn: "t2", again: true)
        #expect(files() == [done])
        // Without a name it's taken as the turn it's on.
        try send(.codex, "PostToolUse")
        #expect(files().isEmpty)
        try send(.codex, "Stop", again: true)
        #expect(files() == [done])
        #expect(try began(.codex).contains(" t2 t1 t0"))
    }

    /// One whose start was never seen carries on all the same, but how long it took isn't known.
    @Test func aTurnThatWasntSeenToBeginIsntTimed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try prompt(.codex, ago: 90, turn: "t1")
        try send(.codex, "Stop", turn: "t1")
        #expect(files() == ["codex-s1-main.done"])
        try send(.codex, "PostToolUse", turn: "t2")
        #expect(files().isEmpty)
        try backdate(.codex, by: 90)
        try send(.codex, "Stop", turn: "t2")
        #expect(files().isEmpty)
    }

    /// However late it is.
    @Test func aVeryLateReportChangesNothingEither() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        for turn in 1...12 { try prompt(.codex, ago: 90, turn: "t\(turn)") }
        try send(.codex, "Stop", turn: "t12")
        for turn in 1...11 { try send(.codex, "PostToolUse", turn: "t\(turn)") }
        #expect(files() == ["codex-s1-main.done"])
        try send(.codex, "PostToolUse", turn: "t13")
        #expect(files().isEmpty)
    }

    /// Claude Code stops while its subagents work, and goes on when they report back.
    @Test(arguments: ["subagent", "workflow"]) func itIsntDoneWhileItsSubagentsWork(_ kind: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try prompt(.claude, ago: 90)
        try send(.claude, "Stop", background: ["shell", kind])
        #expect(files().isEmpty)
        try send(.claude, "UserPromptSubmit", prompt: Self.report)
        try send(.claude, "Stop")
        #expect(files() == ["claude-s1-main.done"])
    }

    /// A command left running may be a server, so what's done is said; if it was a long test
    /// instead, that ends later and is said again.
    @Test func aCommandInTheBackgroundDoesntHoldItUp() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let done = "claude-s1-main.done"
        try prompt(.claude, ago: 90)
        try send(.claude, "Stop", background: ["shell"])
        #expect(files() == [done])
        // Soon after: nothing new.
        try send(.claude, "UserPromptSubmit", prompt: Self.report)
        try send(.claude, "Stop", background: ["shell"])
        #expect(files().isEmpty)
        try backdate(.claude, by: 90)
        try send(.claude, "UserPromptSubmit", prompt: Self.report)
        try send(.claude, "Stop")
        #expect(files() == [done])
        // A question long after isn't a long task.
        try backdate(.claude, by: 900)
        try send(.claude, "UserPromptSubmit")
        try send(.claude, "Stop")
        #expect(files().isEmpty)
    }

    /// Another hook can send it back to work; what counts is when it's done after that.
    @Test func aStopThatWasTurnedDownIsntTheEnd() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        try prompt(.claude, ago: 90)
        try send(.claude, "Stop")
        try send(.claude, "PostToolUse")
        #expect(files().isEmpty)
        try send(.claude, "Stop", again: true)
        #expect(files() == ["claude-s1-main.done"])
        // Too short to say, turned down or not.
        try prompt(.claude, ago: 10)
        try send(.claude, "Stop", again: true)
        #expect(files().isEmpty)
    }

    /// Idle for a minute is done, not waiting; and it's said once.
    @Test func sittingIdleIsDone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        let done = "claude-s1-main.done"
        for ago in [5, 90] {
            try prompt(.claude, ago: ago)
            try send(.claude, "Stop")
            #expect(files() == (ago == 5 ? [] : [done]))
            if ago == 5 { try send(.claude, "Notification", type: "idle_prompt") }
            #expect(files() == [done])
            // The user has seen it.
            endAsRead(done, isSeen: false, in: waiting)
            try send(.claude, "Notification", type: "idle_prompt")
            #expect(files().isEmpty)
        }
    }

    @Test func aScriptsSessionIsntNews() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        for (entrypoint, expected) in [("sdk-cli", 0), ("claude-desktop", 1), ("cli", 1)] {
            try prompt(.claude, ago: 90, entrypoint: entrypoint)
            try send(.claude, "Stop", entrypoint: entrypoint)
            #expect(files().count == expected, "\(entrypoint)")
            try send(.claude, "UserPromptSubmit", entrypoint: entrypoint)
            try send(.claude, "SessionEnd")
            #expect(allFiles().isEmpty)
        }
    }

    @Test func whatFinishedWhileTheAppWasClosedIsCleared() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try prepare()
        for name in ["claude-a-main.done", "claude-a-main.json", "codex-a-main.seen", ".claude-a.began", ".claude-b.told"] {
            try Data("1".utf8).write(to: waiting.appending(path: name))
        }
        AgentService.clearLeftovers(in: waiting, now: .now)
        #expect(allFiles() == [".claude-a.began", ".claude-b.told", "claude-a-main.json", "codex-a-main.seen"])
        AgentService.clearLeftovers(in: waiting, now: .now.addingTimeInterval(8 * 24 * 60 * 60))
        #expect(allFiles() == ["claude-a-main.json", "codex-a-main.seen"])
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

    /// Otherwise its script would be taken away, and once the slip is put right nothing would
    /// come of being connected.
    @Test(arguments: CodingAgent.allCases) func aSlipInItsSettingsDoesntCountAsDisconnected(_ agent: CodingAgent) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(!AgentHooks.mayBeConnected(agent, home: home))
        let file = try file(agent, "{\"model\": \"x\"}")
        #expect(!AgentHooks.mayBeConnected(agent, home: home))
        try await AgentHooks.connect(agent, home: home)
        #expect(AgentHooks.mayBeConnected(agent, home: home))
        let connected = try read(file)
        try Data((connected + ",").utf8).write(to: file)
        #expect(!AgentHooks.isConnected(agent, home: home))
        #expect(AgentHooks.mayBeConnected(agent, home: home))
        try Data(connected.utf8).write(to: file)
        try await AgentHooks.disconnect(agent, home: home)
        #expect(!AgentHooks.mayBeConnected(agent, home: home))
    }

    @Test func aMissingScriptIsPutBackOnlyForAConnectedAgent() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let script = home.appending(path: "hook.sh")
        AgentHookScript.refresh(isWanted: false, in: home)
        #expect(!FileManager.default.fileExists(atPath: script.path))
        AgentHookScript.refresh(isWanted: true, in: home)
        #expect(try read(script) == AgentHookScript.text)
        #expect(FileManager.default.isExecutableFile(atPath: script.path))
        // An older one is brought up to date either way.
        try Data("old".utf8).write(to: script)
        AgentHookScript.refresh(isWanted: false, in: home)
        #expect(try read(script) == AgentHookScript.text)
    }

    /// Settings kept elsewhere, on a disk that isn't connected, say.
    @Test func aLinkToNothingIsLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let link = try file(.claude, nil), kept = home.appending(path: "kept.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: kept)
        await #expect(throws: AgentHooks.Problem.missingTarget) { try await AgentHooks.connect(.claude, home: home) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == kept.path)
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        // Once it's there, it's the one that's changed.
        try Data("{}".utf8).write(to: kept)
        try await AgentHooks.connect(.claude, home: home)
        #expect(try read(kept).contains(AgentHooks.marker))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == kept.path)
    }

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

    @Test(arguments: ["{", "// mine\n{}", "{} {}"])
    func aFileThatIsntJSONIsLeftAlone(_ text: String) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try file(.claude, text)
        await #expect(throws: AgentHooks.Problem.unreadable) { try await AgentHooks.connect(.claude, home: home) }
        #expect(try read(file) == text)
        #expect(!FileManager.default.fileExists(atPath: AgentHooks.backup(of: file).path))
    }

    /// Hooks laid out in a way the agent doesn't document are refused, not rewritten.
    @Test(arguments: ["[]", #"{"hooks": []}"#, #"{"hooks": {"Stop": {}}}"#, #"{"hooks": {"Stop": ["say"]}}"#,
                      #"{"hooks": {"Stop": [{"matcher": "", "hooks": {"type": "command", "command": "say"}}]}}"#,
                      #"{"hooks": {"Stop": [{"matcher": 5, "hooks": []}]}}"#,
                      #"{"hooks": {"Stop": [{"hooks": ["say done"]}]}}"#,
                      #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": 5}]}]}}"#,
                      #"{"hooks": {"Stop": [{"matcher": "x"}]}}"#])
    func anUnexpectedLayoutIsLeftAlone(_ text: String) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        for agent in CodingAgent.allCases {
            let file = try file(agent, text)
            await #expect(throws: AgentHooks.Problem.unexpectedLayout) { try await AgentHooks.connect(agent, home: home) }
            // Nothing of ours is in it, so there's nothing to take out.
            try await AgentHooks.disconnect(agent, home: home)
            #expect(try read(file) == text)
            #expect(!FileManager.default.fileExists(atPath: AgentHooks.backup(of: file).path))
        }
    }

    /// A hook of the user's that mentions our script isn't ours: it's never taken out, and
    /// doesn't count as connected (which would skip the backup).
    /// `text` as a JSON string, quotes and all.
    private static func json(_ text: String) -> String {
        let array = try! JSONSerialization.data(withJSONObject: [text], options: .withoutEscapingSlashes)
        return String(String(decoding: array, as: UTF8.self).dropFirst().dropLast())
    }

    @Test(arguments: CodingAgent.allCases)
    func aLookalikeHookIsTheUsers(_ agent: CodingAgent) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let lookalike = """
            {
              "hooks": {
                "Stop": [
                  {
                    "hooks": [
                      {
                        "type": "command",
                        "command": "echo 'backup YihaosNotch/agents/hook.sh'"
                      },
                      {
                        "type": "command",
                        "command": \(Self.json(AgentHooks.command(agent, clears: true) + " --mine"))
                      }
                    ]
                  }
                ]
              }
            }

            """
        let file = try file(agent, lookalike)
        #expect(!AgentHooks.isConnected(agent, home: home))
        try await AgentHooks.connect(agent, home: home)
        #expect(try read(AgentHooks.backup(of: file)) == lookalike)
        try await AgentHooks.disconnect(agent, home: home)
        #expect(try read(file) == lookalike)
    }

    /// The user's hooks on the same event and matcher as ours, and one they put in our
    /// group, all stay.
    @Test func theUsersHooksBesideOursStay() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let matcher = try #require(AgentHooks.events(.claude).first { $0.name == "Notification" }?.matcher)
        let users = """
            {
              "hooks": {
                "Notification": [
                  {
                    "matcher": "\(matcher)",
                    "hooks": [
                      {
                        "type": "command",
                        "command": "say waiting"
                      }
                    ]
                  }
                ]
              }
            }

            """
        let file = try file(.claude, users)
        try await AgentHooks.connect(.claude, home: home)
        #expect(try hooks(file)["Notification"]?.count == 2)
        // The user adds one of theirs to our group.
        var root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var events = try #require(root["hooks"] as? [String: [[String: Any]]])
        var ours = try #require(events["Notification"]?[1])
        ours["hooks"] = (ours["hooks"] as? [[String: Any]] ?? []) + [["type": "command", "command": "say also"]]
        events["Notification"]?[1] = ours
        root["hooks"] = events
        try JSONSerialization.data(withJSONObject: root).write(to: file)

        try await AgentHooks.disconnect(.claude, home: home)
        let left = try #require(try hooks(file)["Notification"])
        let commands = left.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        #expect(commands == ["say waiting", "say also"])
        #expect(Set(try hooks(file).keys) == ["Notification"])
        #expect(!AgentHooks.isConnected(.claude, home: home))
    }

    /// The backup is there before the first change, whatever was there before.
    @Test func aBackupComesFirst() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try file(.codex, "{}")
        try await AgentHooks.connect(.codex, home: home)
        #expect(try read(AgentHooks.backup(of: file)) == "{}")
        // Connected by hand, before the app kept backups: the first change still keeps one.
        let connected = try read(file)
        try FileManager.default.removeItem(at: AgentHooks.backup(of: file))
        try await AgentHooks.disconnect(.codex, home: home)
        #expect(try read(AgentHooks.backup(of: file)) == connected)
    }

    @Test func aLinkedSettingsFileStaysALink() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let link = try file(.claude, nil)
        let real = home.appending(path: "dotfiles.json")
        try Data("{}".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try await AgentHooks.connect(.claude, home: home)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(AgentHooks.isConnected(.claude, settings: try Data(contentsOf: real)))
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

/// Ends a wait that was read just now.
private func endAsRead(_ name: String, isSeen: Bool, in folder: URL) {
    let (found, seen, done) = AgentService.waits(in: folder)
    var was = found.merging(done) { $1 }
    for (name, wait) in seen { was[(name as NSString).deletingPathExtension + ".seen"] = wait }
    AgentService.end(name, isSeen: isSeen, in: folder, was: was)
}
