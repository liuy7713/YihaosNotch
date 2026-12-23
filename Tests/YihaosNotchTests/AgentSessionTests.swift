import Foundation
import Testing
@testable import YihaosNotch

/// The words in the panel's list of sessions, and its order.
struct AgentSessionTests {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)

    private func session(_ state: AgentSession.State, ago: TimeInterval = 0, id: String = "a",
                         agent: CodingAgent = .claude) -> AgentSession {
        AgentSession(agent: agent, session: id, title: id, project: nil, state: state,
                     since: now.addingTimeInterval(-ago), tokens: nil, place: .desktop)
    }

    @Test func whatARowSays() {
        #expect(session(.waiting(need: "Needs input"), ago: 500).status(at: now) == "Needs input")
        #expect(session(.working, ago: 20).status(at: now) == "Just started")
        #expect(session(.working, ago: 12 * 60 + 5).status(at: now) == "12m")
        #expect(session(.working, ago: 72 * 60).status(at: now) == "1h 12m")
        #expect(session(.finished, ago: 59).status(at: now) == "Done just now")
        #expect(session(.finished, ago: 8 * 60).status(at: now) == "Done 8m ago")
        // A clock set back.
        #expect(session(.working, ago: -500).status(at: now) == "Just started")
    }

    @Test(arguments: [(0, "0 tokens"), (850, "850 tokens"), (1000, "1k tokens"), (96_400, "96k tokens"),
                      (999_499, "999k tokens"), (999_500, "1.0M tokens"), (1_240_000, "1.2M tokens")])
    func tokens(_ count: Int, _ words: String) {
        #expect(AgentSession.words(tokens: count) == words)
    }

    @Test func waitingFirstThenWorkingThenFinished() {
        let list = [session(.finished, id: "done"), session(.working, ago: 90, id: "older"), session(.working, id: "newer"),
                    session(.waiting(need: ""), ago: 900, id: "waiting")]
        #expect(AgentSession.ordered(list).map(\.session) == ["waiting", "newer", "older", "done"])
    }

    @Test func aWorktreeIsItsRepositorys() {
        #expect(AgentSession.project("/work/site") == "site")
        #expect(AgentSession.project("/work/site/.claude/worktrees/fix-login") == "site")
        #expect(AgentSession.project("/work/site/.claude/worktrees/fix-login/Sources") == "site")
    }

    @MainActor @Test func codexIsWaitingWhenItsHooksSaySo() {
        let codex = session(.working, id: "x", agent: .codex), claude = session(.working, id: "x")
        let listed = AgentSessionsService.listed([codex, claude], codexWaiting: ["x"], seen: [:])
        #expect(listed.map(\.state) == [.waiting(need: "Needs approval"), .working])
        #expect(listed.map(\.agent) == [.codex, .claude])
        // Over since: the hooks' note can outlast it by a moment.
        #expect(AgentSessionsService.listed([session(.finished, id: "x", agent: .codex)], codexWaiting: ["x"], seen: [:])
            .first?.state == .finished)
    }

    @MainActor @Test func aFinishedOneLeavesOnceClickedUntilItFinishesAgain() {
        let first = session(.finished, ago: 60), again = session(.finished, ago: 5)
        let seen = [first.id: first.since]
        #expect(AgentSessionsService.listed([first], codexWaiting: [], seen: seen).isEmpty)
        #expect(AgentSessionsService.listed([again], codexWaiting: [], seen: seen) == [again])
        #expect(AgentSessionsService.listed([session(.working, ago: 60)], codexWaiting: [], seen: seen).count == 1)
    }

    @Test func theHooksNamesAreReadBack() {
        var board = AgentBoard()
        let id = "01a2a284-9efd-7bb1-ada9-48ddd4dcfc43"
        _ = board.update(["codex-\(id)-main.json": AgentWait(agent: .codex, cwd: "/a", at: 100),
                          "claude-b-main.json": AgentWait(agent: .claude, cwd: "/a", at: 100)], now: 100)
        // Not before it's worth showing.
        #expect(board.sessions(of: .codex, now: 102).isEmpty)
        #expect(board.sessions(of: .codex, now: 106) == [id])
        #expect(board.sessions(of: .claude, now: 106) == ["b"])
    }
}

/// Reading sessions from the agents' files, laid out as Claude Code 2.1.355 and Codex 0.180
/// keep them, in a folder of the test's own.
final class AgentSessionReaderTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: "agents-\(UUID().uuidString)")
    private let now = Date(timeIntervalSince1970: 1_798_000_000)

    deinit { try? FileManager.default.removeItem(at: home) }

    private func write(_ path: String, _ text: String, changed: Date? = nil) throws {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: changed ?? now], ofItemAtPath: file.path)
    }

    private func append(_ path: String, _ text: String) throws {
        let handle = try FileHandle(forWritingTo: home.appending(path: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: home.appending(path: path).path)
    }

    private func reader(running: Bool = true, locked: Bool = true) -> AgentSessionReader {
        AgentSessionReader(home: home, isRunning: { _, _ in running }, isLocked: { _ in locked })
    }

    // MARK: Claude Code

    private func claude(_ id: String = "s1", status: String, ago: Double = 60, opened: Double = 3600,
                        more: String = "", cwd: String = "/work/trail-app") -> String {
        let at = (now.timeIntervalSince1970 - ago) * 1000, began = (now.timeIntervalSince1970 - opened) * 1000
        return #"{"pid":42,"sessionId":"\#(id)","cwd":"\#(cwd)","startedAt":\#(began),"status":"\#(status)","statusUpdatedAt":\#(at),"entrypoint":"claude-desktop"\#(more)}"#
    }

    private func reply(_ id: String, input: Int, written: Int, read: Int, output: Int) -> String {
        #"{"type":"assistant","message":{"id":"\#(id)","content":[],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(written),"cache_read_input_tokens":\#(read),"output_tokens":\#(output)}}}"# + "\n"
    }

    @Test(arguments: [("busy", "", AgentSession.State.working),
                      ("waiting", #","waitingFor":"permission prompt""#, .waiting(need: "Needs approval")),
                      ("waiting", #","waitingFor":"input needed""#, .waiting(need: "Needs input")),
                      ("waiting", "", .waiting(need: "Needs input")), ("idle", "", .finished)])
    func claudesStates(_ status: String, _ more: String, _ state: AgentSession.State) async throws {
        try write(".claude/sessions/42.json", claude(status: status, more: more + #","name":"Add maps""#))
        let session = try #require(await reader().sessions(now: now).first)
        #expect(session.state == state && session.title == "Add maps" && session.project == "trail-app")
        #expect(session.since == now.addingTimeInterval(-60) && session.place == .desktop && session.tokens == nil)
    }

    @Test func whatClaudeLeavesOut() async throws {
        // Reopened but not asked anything, finished long ago, run by a script, unknown, broken.
        try write(".claude/sessions/1.json", claude("a", status: "idle", ago: 3599.8))
        try write(".claude/sessions/2.json", claude("b", status: "idle", ago: 3700, opened: 9000))
        try write(".claude/sessions/3.json", claude("c", status: "busy")
            .replacingOccurrences(of: "claude-desktop", with: "sdk-cli"))
        try write(".claude/sessions/4.json", claude("d", status: "dreaming"))
        try write(".claude/sessions/5.json", "{")
        #expect(await reader().sessions(now: now).isEmpty)
        // Left behind by a process that's gone.
        try write(".claude/sessions/6.json", claude("e", status: "busy"))
        #expect(await reader(running: false).sessions(now: now).isEmpty)
        #expect(await reader().sessions(now: now).map(\.session) == ["e"])
    }

    @Test func claudesTitles() async throws {
        let derived = #","name":"trail-app-c8","nameSource":"derived","hostSessionId":"local_1""#
        try write(".claude/sessions/42.json", claude(status: "busy", more: derived))
        let untitled = try #require(await reader().sessions(now: now).first)
        #expect(untitled.title == "trail-app" && untitled.project == nil)
        let note = "Library/Application Support/Claude/claude-code-sessions/account/organisation/local_1.json"
        try write(note, #"{"title":"Add offline maps"}"#)
        let titled = try #require(await reader().sessions(now: now).first)
        #expect(titled.title == "Add offline maps" && titled.project == "trail-app")
        // A name that isn't one doesn't lead elsewhere.
        try write("Library/Application Support/Claude/claude-code-sessions/account/secret.json", #"{"title":"No"}"#)
        try write(".claude/sessions/42.json", claude(status: "busy", more: derived.replacingOccurrences(of: "local_1", with: "../secret")))
        #expect(await reader().sessions(now: now).first?.title == "trail-app")
    }

    @Test func claudesTokens() async throws {
        let file = ".claude/projects/-work-trail-app/s1.jsonl"
        try write(".claude/sessions/42.json", claude(status: "busy"))
        // Two parts of one reply, each with its usage so far.
        try write(file, #"{"type":"user","message":{"content":"\"usage\""}}"# + "\n"
            + reply("m1", input: 2, written: 1000, read: 90_000, output: 1) + reply("m1", input: 2, written: 1000, read: 90_000, output: 50))
        let reader = reader()
        #expect(await reader.sessions(now: now).first?.tokens == 1052)
        // More, with a line still being written; then the rest of it.
        let last = reply("m3", input: 1, written: 0, read: 5, output: 7)
        try append(file, reply("m2", input: 0, written: 100, read: 91_000, output: 10) + last.prefix(40))
        #expect(await reader.sessions(now: now).first?.tokens == 1162)
        try append(file, String(last.dropFirst(40)))
        #expect(await reader.sessions(now: now).first?.tokens == 1170)
        // Its subagents', and the transcript after a move to a worktree.
        try write(".claude/projects/-work-trail-app/s1/subagents/agent-1.jsonl", reply("n1", input: 0, written: 0, read: 0, output: 1000))
        try write(".claude/projects/-work-trail-app-worktree/s1.jsonl", reply("o1", input: 0, written: 0, read: 0, output: 5))
        #expect(await reader.sessions(now: now).first?.tokens == 2175)
        // Written afresh.
        try write(file, reply("m9", input: 0, written: 0, read: 0, output: 3))
        #expect(await reader.sessions(now: now).first?.tokens == 1008)
    }

    // MARK: Codex

    private static let id = "01a2a284-9efd-7bb1-ada9-48ddd4dcfc43"
    private let log = ".codex/sessions/2026/12/23/rollout-2026-12-23T10-00-00-\(id).jsonl"

    private func meta(cwd: String = "/work/field-notes", source: String = #""vscode""#) -> String {
        #"{"timestamp":"2026-12-23T10:48:50.000Z","type":"session_meta","payload":{"id":"\#(Self.id)","cwd":"\#(cwd)","originator":"Codex Desktop","source":\#(source),"base_instructions":{"text":"long"}}}"# + "\n"
    }

    private func event(_ type: String, ago: TimeInterval, more: String = "") -> String {
        let at = now.addingTimeInterval(-ago).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        return #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"\#(type)"\#(more)}}"# + "\n"
    }

    private let used = #","info":{"total_token_usage":{"input_tokens":2000,"cached_input_tokens":1200,"output_tokens":100,"reasoning_output_tokens":20,"total_tokens":2100}}"#

    @Test func aCodexSessionFromStartToFinish() async throws {
        try write(".codex/thread-writer-locks/\(Self.id).lock", "")
        try write(".codex/session_index.jsonl", #"{"id":"\#(Self.id)","thread_name":"First"}"# + "\n"
            + #"{"id":"\#(Self.id)","thread_name":"Parser tests"}"# + "\n")
        try write(log, meta() + event("task_started", ago: 180) + event("token_count", ago: 100, more: used)
            + event("token_count", ago: 90, more: #","info":null"#))
        let reader = reader()
        let working = try #require(await reader.sessions(now: now).first)
        #expect(working.state == .working && working.title == "Parser tests" && working.project == "field-notes")
        #expect(working.tokens == 900 && working.place == .desktop && working.session == Self.id)
        #expect(working.status(at: now) == "3m")

        try append(log, event("task_complete", ago: 30))
        #expect(await reader.sessions(now: now).first?.state == .finished)
        try append(log, event("task_started", ago: 20))
        #expect(await reader.sessions(now: now).first?.state == .working)
        // Stopped by the user.
        try append(log, event("turn_aborted", ago: 10))
        #expect(await reader.sessions(now: now).isEmpty)
    }

    @Test func aTurnLeftUnfinishedWhenCodexQuit() async throws {
        try write(log, meta() + event("task_started", ago: 180))
        // Versions without locks can't say.
        #expect(await reader(locked: false).sessions(now: now).count == 1)
        try write(".codex/thread-writer-locks/.coordination.lock", "")
        #expect(await reader(locked: false).sessions(now: now).isEmpty)
        #expect(await reader(locked: true).sessions(now: now).count == 1)
    }

    @Test func whatCodexLeavesOut() async throws {
        try write(log, meta(source: #"{"subagent":{"other":"guardian"}}"#) + event("task_started", ago: 60))
        #expect(await reader().sessions(now: now).isEmpty)
        try write(log, meta() + event("task_complete", ago: 3700))
        #expect(await reader().sessions(now: now).isEmpty)
        try write(log, meta() + event("task_started", ago: 60), changed: now.addingTimeInterval(-13 * 3600))
        #expect(await reader().sessions(now: now).isEmpty)
        try write(log, "{\n[]\n\"session_meta\"\n")
        #expect(await reader().sessions(now: now).isEmpty)
    }

    @Test func aCodexChatWithoutAProject() async throws {
        try write(log, meta(cwd: "/Users/someone/Documents/Codex/2026-12-23/plan-a") + event("task_started", ago: 60))
        let session = try #require(await reader().sessions(now: now).first)
        #expect(session.title == "New chat" && session.project == nil && session.tokens == nil)
    }

    // MARK: The system

    @Test func processesAndLocks() throws {
        #expect(Processes.isRunning(getpid(), by: .now))
        // A number taken over by a later process.
        #expect(!Processes.isRunning(getpid(), by: .distantPast))
        #expect(!Processes.isRunning(0, by: .now) && !Processes.isRunning(99_999_999, by: .now))
        #expect(Processes.parent(getpid()) == getppid())

        try write("lock", "")
        let file = home.appending(path: "lock")
        #expect(!Processes.isLocked(file) && !Processes.isLocked(home.appending(path: "none")))
        let descriptor = open(file.path, O_RDONLY)
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(Processes.isLocked(file))
        close(descriptor)
        #expect(!Processes.isLocked(file))
    }

    @Test func linesLongerThanOneReadAndSplitAcrossReads() throws {
        try write("lines", "a needle\n" + String(repeating: "x", count: 50) + " needle\nskipped\nlast needle\nunfinished needle")
        var file = GrowingFile(), lines: [String] = []
        file.read(home.appending(path: "lines"), linesWith: ["needle"], chunk: 7) { lines.append(String(decoding: $0, as: UTF8.self)) }
        #expect(lines.count == 3 && lines.first == "a needle" && lines.last == "last needle")
        #expect(lines.count == 3 && lines[1].count == 57)
    }
}
