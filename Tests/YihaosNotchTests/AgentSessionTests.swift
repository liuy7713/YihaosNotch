import Foundation
import os
import Synchronization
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

    @Test(arguments: [(0, "0"), (850, "850"), (1000, "1k"), (96_400, "96k"), (114_900_000, "114.9M"),
                      (999_499, "999k"), (999_500, "1.0M"), (999_949_999, "999.9M"), (1_240_000_000, "1.2B")])
    func tokens(_ count: Int, _ words: String) {
        #expect(AgentSession.count(count) == words)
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
        let codex = session(.working, ago: 60, id: "x", agent: .codex), claude = session(.working, id: "x")
        func ask(_ ago: TimeInterval, isMain: Bool = true, isSeen: Bool = false) -> AgentAsk {
            AgentAsk(at: now.addingTimeInterval(-ago), isMain: isMain, isSeen: isSeen)
        }
        func state(_ asks: AgentAsk..., stepped: TimeInterval? = nil, of session: AgentSession? = nil) -> AgentSession.State? {
            var session = session ?? codex
            session.stepped = stepped.map { now.addingTimeInterval(-$0) }
            return AgentSessionsService.listed([session], codexAsks: ["x": asks], seen: [:]).first?.state
        }
        let needs = AgentSession.State.waiting(need: "Needs approval"), asked = AgentSession.State.waiting(need: "Asked for approval")
        let listed = AgentSessionsService.listed([codex, claude], codexAsks: ["x": [ask(20)]], seen: [:])
        #expect(listed.map(\.state) == [needs, .working] && listed.map(\.agent) == [.codex, .claude])
        #expect(listed.first?.since == now.addingTimeInterval(-20))
        // Codex was brought forward since: whether it was answered there isn't known.
        #expect(state(ask(20, isSeen: true)) == asked)
        #expect(state(ask(20, isSeen: true), ask(30)) == needs)
        // It got on with something since, or not since.
        #expect(state(ask(20, isSeen: true), stepped: 10) == .working)
        #expect(state(ask(20), stepped: 25) == needs)
        // The count that comes with asking.
        #expect(state(ask(20), stepped: 19.9) == needs)
        // The session can get on while a subagent of its waits.
        #expect(state(ask(20, isMain: false, isSeen: true), stepped: 10) == asked)
        // Left over from an earlier turn.
        #expect(state(ask(70)) == .working)
        // Over since: the hooks' note can outlast it by a moment.
        #expect(state(ask(20), of: session(.finished, id: "x", agent: .codex)) == .finished)
    }

    @MainActor @Test func aFinishedOneLeavesOnceClickedUntilItFinishesAgain() {
        let first = session(.finished, ago: 60), again = session(.finished, ago: 5)
        let seen = [first.id: first.since]
        #expect(AgentSessionsService.listed([first], codexAsks: [:], seen: seen).isEmpty)
        #expect(AgentSessionsService.listed([again], codexAsks: [:], seen: seen) == [again])
        #expect(AgentSessionsService.listed([session(.working, ago: 60)], codexAsks: [:], seen: seen).count == 1)
    }

    @Test func theHooksNamesAreReadBack() {
        var board = AgentBoard()
        let id = "01a2a284-9efd-7bb1-ada9-48ddd4dcfc43", helper = "01a2a2a9-f28b-7510-a3a1-5da9048e7d96"
        let codex = AgentWait(agent: .codex, cwd: "/a", at: 100)
        _ = board.update(["codex-\(id)-main.json": codex, "codex-\(id)-\(helper).json": codex, "codex-b-c-main.json": codex,
                          "claude-b-main.json": AgentWait(agent: .claude, cwd: "/a", at: 100)], now: 100)
        // Not before it's worth showing.
        #expect(board.asks(of: .codex, now: 102).isEmpty)
        let asks = board.asks(of: .codex, now: 106)
        #expect(Set(asks.keys) == [id, "b-c"])
        #expect(asks[id]?.map(\.isMain).sorted { $0 && !$1 } == [true, false])
        #expect(Array(board.asks(of: .claude, now: 106).keys) == ["b"])
    }

    @Test func whatTheTokensWentOn() {
        var claude = session(.working)
        #expect(claude.used == nil && claude.details == "a")
        claude.tokens = TokenUse(input: 984, output: 748_621, cacheWrite: 3_495_429, cacheRead: 115_641_642)
        #expect(claude.details == """
            a

            119.9M tokens since the session began, with its subagents
            Input: 984
            Output: 749k
            Cache write: 3.5M
            Cache read: 115.6M
            """)
        #expect(claude.used == "119.9M tokens in all")
        claude.state = .waiting(need: "Needs input")
        #expect(claude.used == "119.9M tokens")
        var codex = session(.working, agent: .codex)
        codex.tokens = TokenUse(input: 800, output: 100, cacheRead: 1200)
        #expect(codex.details == """
            a

            2k tokens since the session began, without its subagents
            Input: 800
            Output: 100
            Cache read: 1k
            """)
    }

    @Test func countsThatCantBeRightDontAddUp() {
        #expect(AgentTokens.areRight(1, nil, 2) && !AgentTokens.areRight(.max, 1, 1) && !AgentTokens.areRight(5, -1))
        let most = TokenUse(input: .max, output: .max, cacheWrite: .max, cacheRead: .max)
        #expect((most + most).total == .max)
        #expect(AgentTokens.plus(.max, 1) == .max)
        #expect(AgentSession.count(.max).hasSuffix("B"))
    }

    /// Turned off, it keeps nothing of what it read.
    @MainActor @Test func turningItOffForgetsEverything() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "agents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appending(path: ".claude/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let at = Date.now.timeIntervalSince1970 * 1000
        try Data(#"{"pid":1,"sessionId":"s","cwd":"/work/a","startedAt":\#(at),"status":"busy","statusUpdatedAt":\#(at)}"#.utf8)
            .write(to: folder.appending(path: "1.json"))
        let service = AgentSessionsService(makeReader: { AgentSessionReader(home: home, isRunning: { _, _ in true }) }, codexAsks: { [:] })
        service.panelOpened()
        #expect(service.reader == nil)
        service.isOn = true
        _ = try await eventually { !service.sessions.isEmpty }
        #expect(service.sessions.count == 1)
        weak let reader = service.reader
        #expect(reader != nil)
        service.isOn = false
        #expect(service.sessions.isEmpty && service.reader == nil)
        // The read that was waiting its turn lets go of it too.
        #expect(try await eventually { reader == nil })
    }

    /// Closed, it reads nothing, however often it was opened before.
    @MainActor @Test func closingThePanelStopsTheReading() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "agents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appending(path: ".claude/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let at = Date.now.timeIntervalSince1970 * 1000
        try Data(#"{"pid":1,"sessionId":"s","cwd":"/work/a","startedAt":\#(at),"status":"busy","statusUpdatedAt":\#(at)}"#.utf8)
            .write(to: folder.appending(path: "1.json"))
        // Each session it reads is asked after.
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let service = AgentSessionsService(makeReader: {
            AgentSessionReader(home: home, isRunning: { _, _ in reads.withLock { $0 += 1 }; return true })
        }, codexAsks: { [:] }, pause: .milliseconds(20))
        service.isOn = true
        for _ in 0..<20 {
            service.panelOpened()
            service.panelClosed()
        }
        service.panelOpened()
        // Open, it goes on reading.
        #expect(try await eventually { service.hasRead && reads.withLock { $0 } > 3 })
        service.panelClosed()
        #expect(!service.hasRead)
        // One may be under way still.
        try await Task.sleep(for: .milliseconds(200))
        let before = reads.withLock { $0 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(reads.withLock { $0 } == before)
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

    private func reader(running: Bool = true, locked: Bool = true, longest: Int = GrowingFile.longest) -> AgentSessionReader {
        AgentSessionReader(home: home, longest: longest, isRunning: { _, _ in running }, isLocked: { _ in locked })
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
        #expect(await reader.sessions(now: now).first?.tokens == TokenUse(input: 2, output: 50, cacheWrite: 1000, cacheRead: 90_000))
        // More, with a line still being written; then the rest of it.
        let last = reply("m3", input: 1, written: 0, read: 5, output: 7)
        try append(file, reply("m2", input: 0, written: 100, read: 91_000, output: 10) + last.prefix(40))
        #expect(await reader.sessions(now: now).first?.tokens?.total == 182_162)
        try append(file, String(last.dropFirst(40)))
        #expect(await reader.sessions(now: now).first?.tokens?.total == 182_175)
        // Its subagents', and the transcript after a move to a worktree.
        try write(".claude/projects/-work-trail-app/s1/subagents/agent-1.jsonl", reply("n1", input: 0, written: 0, read: 0, output: 1000))
        try write(".claude/projects/-work-trail-app-worktree/s1.jsonl", reply("o1", input: 0, written: 0, read: 0, output: 5))
        #expect(await reader.sessions(now: now).first?.tokens?.total == 183_180)
        // A reply that's in both counts once.
        try append(".claude/projects/-work-trail-app-worktree/s1.jsonl", reply("m2", input: 0, written: 100, read: 91_000, output: 10))
        #expect(await reader.sessions(now: now).first?.tokens?.total == 183_180)
        // Counts that can't be right are passed over.
        try append(file, reply("m4", input: .max, written: .max, read: 0, output: 1) + reply("m2", input: -5, written: 0, read: 0, output: 1)
            + reply("m2", input: 0, written: 0, read: .max, output: 1))
        #expect(await reader.sessions(now: now).first?.tokens?.total == 183_180)
        // Written afresh.
        try write(file, reply("m9", input: 0, written: 0, read: 0, output: 3))
        #expect(await reader.sessions(now: now).first?.tokens?.total == 92_118)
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
        #expect(working.tokens == TokenUse(input: 800, output: 100, cacheRead: 1200) && working.place == .desktop && working.session == Self.id)
        #expect(working.status(at: now) == "3m")

        try append(log, event("task_complete", ago: 30))
        #expect(await reader.sessions(now: now).first?.state == .finished)
        try append(log, event("task_started", ago: 20))
        #expect(await reader.sessions(now: now).first?.state == .working)
        // Stopped by the user.
        try append(log, event("turn_aborted", ago: 10))
        #expect(await reader.sessions(now: now).isEmpty)
    }

    /// A file for another session.
    private func other(_ number: Int, _ text: String, changed: Date? = nil) throws {
        let id = "01a2a284-9efd-7bb1-ada9-" + String(format: "%012d", number)
        try write(".codex/sessions/2026/12/23/rollout-2026-12-23T11-00-00-\(id).jsonl",
                  text.replacingOccurrences(of: Self.id, with: id), changed: changed)
    }

    @Test func aCodexSessionIsListedHoweverManyNewerOnesThereAre() async throws {
        try write(log, meta() + event("task_started", ago: 7200), changed: now.addingTimeInterval(-7000))
        for number in 0..<40 {
            try other(number, meta(source: number < 20 ? #"{"subagent":"review"}"# : #""vscode""#) + event("task_started", ago: 60))
        }
        let sessions = await reader().sessions(now: now)
        #expect(sessions.count == 21 && sessions.contains { $0.session == Self.id })
    }

    @Test func quietCodexSessionsThatArentOpenAreLeftOut() async throws {
        try write(".codex/thread-writer-locks/.coordination.lock", "")
        try write(log, meta() + event("task_started", ago: 7200), changed: now.addingTimeInterval(-7000))
        #expect(await reader(locked: false).sessions(now: now).isEmpty)
        #expect(await reader(locked: true).sessions(now: now).map(\.session) == [Self.id])
    }

    @Test func newCodexSessionsAreFoundAsTimeGoesOn() async throws {
        try write(log, meta() + event("task_started", ago: 60))
        let reader = reader()
        #expect(await reader.sessions(now: now).count == 1)
        try other(1, meta() + event("task_started", ago: 1))
        #expect(await reader.sessions(now: now.addingTimeInterval(10)).count == 2)
    }

    @Test func whenCodexLastGotOnWithSomething() async throws {
        try write(log, meta() + event("task_started", ago: 60) + event("token_count", ago: 30, more: used)
            + event("token_count", ago: 20, more: #","info":{"total_token_usage":{"input_tokens":9223372036854775807,"cached_input_tokens":-9,"output_tokens":9223372036854775807}}"#))
        let session = try #require(await reader().sessions(now: now).first)
        // A wrong count is still a step. One without a count, just the plan's limits, isn't.
        try append(log, event("token_count", ago: 5, more: #","info":null"#))
        #expect(await reader().sessions(now: now).first == session)
        // The one before it is out of date by then.
        #expect(session.tokens == nil)
        #expect(abs(try #require(session.stepped).timeIntervalSince(now) + 20) < 0.01)
    }

    /// Replaced by one as long, or longer: nothing of the first one is left.
    @Test(arguments: [false, true]) func aCodexFileWrittenOver(_ inPlace: Bool) async throws {
        let first = meta() + event("task_started", ago: 180) + event("token_count", ago: 100, more: used)
        try write(log, first)
        let reader = reader()
        #expect(await reader.sessions(now: now).first?.tokens?.total == 2100)
        let second = meta(cwd: "/work/other-notes") + event("task_started", ago: 60)
        for filler in [first.utf8.count - second.utf8.count - 1, 5000] {
            let text = second + String(repeating: " ", count: filler) + "\n"
            #expect(text.utf8.count >= first.utf8.count)
            if inPlace {
                let handle = try FileHandle(forWritingTo: home.appending(path: log))
                try handle.write(contentsOf: Data(text.utf8))
                try handle.truncate(atOffset: UInt64(text.utf8.count))
                try handle.close()
                try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: home.appending(path: log).path)
            } else {
                try FileManager.default.removeItem(at: home.appending(path: log))
                try write(log, text)
            }
            let session = try #require(await reader.sessions(now: now).first)
            #expect(session.title == "other-notes" && session.tokens == nil)
        }
    }

    /// Of the lines it passes over, not even the last one stays: only a digest of it.
    @Test func nothingOfWhatWasSaidIsRemembered() async throws {
        let said = "a distinctive phrase"
        let line = #"{"type":"response_item","payload":{"type":"message","text":"\#(said)"}}"# + "\n"
        try write(log, meta() + event("task_started", ago: 60) + line)
        try write(".claude/sessions/42.json", claude(status: "busy"))
        try write(".claude/projects/-work-trail-app/s1.jsonl", reply("m1", input: 1, written: 1, read: 1, output: 1) + line)
        let reader = reader()
        #expect(await reader.sessions(now: now).count == 2)
        #expect(!Self.holds(reader, said))
        // The search does find what's kept.
        #expect(Self.holds(reader, "field-notes") && Self.holds([Data("x \(said)".utf8)], said))

        // An append, with a line still being written, is read from where it was.
        try append(log, line + String(line.dropLast(9)))
        #expect(await reader.sessions(now: now).count == 2 && !Self.holds(reader, said))
        try append(log, String(line.suffix(9)) + event("task_complete", ago: 5))
        #expect(await reader.sessions(now: now).contains { $0.state == .finished })
        #expect(!Self.holds(reader, said))
    }

    /// Whether any text or data in `value`, however deep, has `text` in it.
    private static func holds(_ value: Any, _ text: String) -> Bool {
        if let string = value as? String { return string.contains(text) }
        if let data = value as? Data { return data.range(of: Data(text.utf8)) != nil }
        if let bytes = value as? [UInt8] { return Data(bytes).range(of: Data(text.utf8)) != nil }
        return Mirror(reflecting: value).children.contains { holds($0.value, text) }
    }

    /// The same length, and only the last of it is different or only the first.
    @Test func oneOfTheSameLengthWrittenInPlace() throws {
        let file = home.appending(path: "lines")
        var growing = GrowingFile(), lines: [String] = [], restarts = 0
        func read() {
            growing.read(file, linesWith: ["needle"], afresh: { restarts += 1; lines = [] }) { lines.append(String(decoding: $0, as: UTF8.self)) }
        }
        try write("lines", "needle 1\nneedle 2\n")
        read()
        read()
        #expect(lines == ["needle 1", "needle 2"] && restarts == 0)
        try append("lines", "needle 3\nneed")
        read()
        #expect(lines.count == 3 && restarts == 0)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("needle 1\nneedle 2\nneedle 4\nneed".utf8))
        read()
        #expect(lines == ["needle 1", "needle 2", "needle 4"] && restarts == 1)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data("needle 0".utf8))
        try handle.close()
        read()
        #expect(lines == ["needle 0", "needle 2", "needle 4"] && restarts == 2)
    }

    /// Left overnight: still listed, up to the limit the README gives.
    @Test func aCodexSessionQuietForHours() async throws {
        try write(".codex/thread-writer-locks/.coordination.lock", "")
        for (hours, count) in [(11.0, 1), (13.0, 0)] {
            try write(log, meta() + event("task_started", ago: hours * 3600), changed: now.addingTimeInterval(-hours * 3600))
            #expect(await reader(locked: true).sessions(now: now).count == count, "\(hours) hours")
        }
    }

    @Test func aCancelledReadStopsAndLosesNothing() async throws {
        try write(log, meta() + event("task_started", ago: 60))
        try write(".claude/sessions/42.json", claude(status: "busy"))
        let reader = reader(), now = now
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            return await reader.sessions(now: now)
        }
        cancelled.cancel()
        #expect(await cancelled.value.isEmpty)
        #expect(await reader.sessions(now: now).count == 2)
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
        // Unlocked rather than only closed: a process another test starts at that moment has
        // the file open too for an instant, and the lock with it.
        #expect(flock(descriptor, LOCK_UN) == 0)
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

    /// The same lines, however the file falls into reads.
    @Test func everyLineWhateverTheSizeOfARead() throws {
        let words = ["needle", "", "x", "no", "a needle and more", "needl", String(repeating: "y", count: 40), "né needle"]
        for seed in 0..<40 {
            let lines: [String] = (0..<30).map { (line: Int) in words[(seed * 7 + line * line * 3 + line) % words.count] }
            try write("lines", lines.joined(separator: "\n") + (seed % 2 == 0 ? "\n" : ""))
            var file = GrowingFile(), found: [String] = []
            for _ in 0..<2 {
                file.read(home.appending(path: "lines"), linesWith: ["needle", "yy"], chunk: seed + 1) {
                    found.append(String(decoding: $0, as: UTF8.self))
                }
            }
            let finished = seed % 2 == 0 ? lines : lines.dropLast()
            #expect(found == finished.filter { $0.contains("needle") || $0.contains("yy") }, "\(seed)")
            #expect(!file.isPartial)
        }
    }

    /// Never held whole: passed over, also when its end is written later, and said so.
    @Test func aLineTooLongToHold() throws {
        let path = home.appending(path: "lines")
        var file = GrowingFile(), lines: [String] = []
        func read() {
            file.read(path, linesWith: ["needle"], chunk: 8, longest: 30, afresh: { lines = [] }) { lines.append(String(decoding: $0, as: UTF8.self)) }
        }
        try write("lines", "needle 1\nneedle " + String(repeating: "x", count: 100))
        read()
        #expect(lines == ["needle 1"] && file.isPartial)
        try append("lines", " needle")
        read()
        try append("lines", " needle\nneedle 2\n")
        read()
        #expect(lines == ["needle 1", "needle 2"] && file.isPartial)
        // Written anew without it.
        try write("lines", "needle 3\n")
        read()
        #expect(lines == ["needle 3"] && !file.isPartial)
    }

    /// Codex notes the whole count each time, so one that was passed over makes the one before
    /// it out of date, until the next.
    @Test(arguments: [false, true]) func aCodexCountPassedOverIsntTheOldOne(isWrittenLater: Bool) async throws {
        func count(_ input: Int, padding: Int = 0) -> String {
            #"{"type":"event_msg","payload":{"type":"token_count","pad":"\#(String(repeating: "x", count: padding))","info":{"total_token_usage":{"input_tokens":\#(input),"output_tokens":0}}}}"# + "\n"
        }
        let reader = reader(longest: 1 << 20)
        func tokens() async -> Int? { await reader.sessions(now: now).first?.tokens?.total }
        // Longer than one read, but not too long.
        try write(log, meta() + event("task_started", ago: 60) + String(repeating: "x", count: 4 << 20) + "\n" + count(900, padding: 500_000))
        #expect(await tokens() == 900)
        let long = count(1900, padding: 9 << 20)
        if isWrittenLater {
            // Without its end, and then with it and what follows.
            try append(log, String(long.dropLast(200)))
            #expect(await tokens() == nil)
            try append(log, String(long.suffix(200)) + event("agent_message", ago: 5))
        } else {
            try append(log, long)
        }
        #expect(await tokens() == nil)
        #expect(await reader.sessions(now: now).count == 1)
        try append(log, count(2000))
        #expect(await tokens() == 2000)
        // One right after another, in the same read.
        try append(log, long + count(2100))
        #expect(await tokens() == 2100)
        try append(log, count(2200) + long)
        #expect(await tokens() == nil)
        // Another file in its place owes nothing to that.
        try write(log, meta() + event("task_started", ago: 60) + count(50))
        #expect(await tokens() == 50)
    }

    /// Neither what's missing in a count nor what doesn't add up is made up for: there's no number
    /// then, whether there was one before or a line was passed over, until the next whole count.
    @Test(arguments: [
        #"{"output_tokens":100,"total_tokens":2100}"#, #"{"input_tokens":2000,"total_tokens":2000}"#,
        #"{"total_tokens":2100}"#, "{}", #"{"input_tokens":2000,"cached_input_tokens":1200}"#,
        // More from the cache than there was, less than nothing, and a total of something else.
        #"{"input_tokens":50,"cached_input_tokens":100,"output_tokens":25}"#,
        #"{"input_tokens":50,"cached_input_tokens":-1,"output_tokens":25,"total_tokens":75}"#,
        #"{"input_tokens":-50,"output_tokens":100,"total_tokens":50}"#,
        #"{"input_tokens":2000,"cached_input_tokens":1200,"output_tokens":100,"total_tokens":2101}"#,
        // What Codex itself writes when a session has outgrown its context window.
        #"{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":272000}"#,
        // Not numbers, and cut short.
        #"{"input_tokens":"2000","output_tokens":100,"total_tokens":2100}"#, #"{"input_tokens":2000,"#,
    ]) func aCodexCountThatIsntWholeIsNone(_ part: String) async throws {
        func count(_ usage: String) -> String { event("token_count", ago: 5, more: #","info":{"total_token_usage":\#(usage)}"#) }
        let reader = reader(longest: 1 << 20)
        /// What the row says, which always has the same number as its tooltip, or neither has one.
        func tokens() async throws -> Int? {
            let session = try #require(await reader.sessions(now: now).first)
            if let used = session.tokens {
                #expect(session.used == "\(AgentSession.count(used.total)) tokens in all")
                #expect(session.details == """
                    \(session.title)

                    \(AgentSession.count(used.total)) tokens since the session began, without its subagents
                    Input: \(AgentSession.count(used.input))
                    Output: \(AgentSession.count(used.output))
                    Cache read: \(AgentSession.count(used.cacheRead))
                    """)
            } else {
                #expect(session.used == nil && session.details == session.title)
            }
            return session.tokens?.total
        }
        try write(log, meta() + event("task_started", ago: 60) + event("token_count", ago: 30, more: used))
        #expect(try await tokens() == 2100)
        try append(log, count(part))
        #expect(try await tokens() == nil)
        // The plan's limits by themselves change nothing.
        try append(log, event("token_count", ago: 4, more: #","info":null"#))
        #expect(try await tokens() == nil)
        try append(log, event("token_count", ago: 3, more: used))
        #expect(try await tokens() == 2100)
        // After a line too long to read, whichever count it is.
        guard part == "{}" || everyCase else { return }
        try append(log, #"{"pad":"\#(String(repeating: "x", count: 9 << 20))"}"# + "\n" + count(part))
        #expect(try await tokens() == nil)
        try append(log, count(#"{"input_tokens":3000,"cached_input_tokens":1200,"output_tokens":200,"total_tokens":3200}"#))
        #expect(try await tokens() == 3200)
        #expect(await reader.sessions(now: now).first?.state == .working)
    }

    /// As older versions wrote it, and a session that hasn't used any.
    @Test(arguments: [
        (#"{"input_tokens":2000,"cached_input_tokens":null,"output_tokens":100,"reasoning_output_tokens":null,"total_tokens":2100}"#, TokenUse(input: 2000, output: 100)),
        (#"{"input_tokens":2000,"output_tokens":100}"#, TokenUse(input: 2000, output: 100)),
        (#"{"input_tokens":2000,"cached_input_tokens":2000,"output_tokens":0,"total_tokens":2000}"#, TokenUse(cacheRead: 2000)),
        (#"{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"total_tokens":0}"#, TokenUse()),
        (#"{"input_tokens":2000,"cached_input_tokens":1200,"cache_write_input_tokens":300,"output_tokens":100,"total_tokens":2100}"#, TokenUse(input: 800, output: 100, cacheRead: 1200)),
    ]) func aWholeCodexCountIsRead(_ usage: String, tokens: TokenUse) async throws {
        try write(log, meta() + event("task_started", ago: 60) + event("token_count", ago: 30, more: #","info":{"total_token_usage":\#(usage)}"#))
        #expect(await reader().sessions(now: now).first?.tokens == tokens)
    }

    /// Claude Code notes each reply's own, so what was passed over is missing for good.
    @Test func aClaudeReplyPassedOverLeavesNoCount() async throws {
        func reply(_ id: String, _ output: Int, padding: Int = 0) -> String {
            #"{"message":{"id":"\#(id)","pad":"\#(String(repeating: "x", count: padding))","usage":{"input_tokens":0,"output_tokens":\#(output)}}}"# + "\n"
        }
        try write(".claude/sessions/42.json", claude(status: "busy"))
        let reader = reader(longest: 1 << 20)
        func tokens() async -> Int? { await reader.sessions(now: now).first?.tokens?.total }
        let id = try #require(await reader.sessions(now: now).first?.session)
        let file = ".claude/projects/site/\(id).jsonl"
        try write(file, reply("a", 40))
        #expect(await tokens() == 40)
        try append(file, reply("b", 60, padding: 9 << 20))
        #expect(await tokens() == nil)
        try append(file, reply("c", 1))
        #expect(await tokens() == nil)
        try write(file, reply("d", 7))
        #expect(await tokens() == 7)
    }

    /// A long history isn't waited for: its session is listed first, then again with its tokens.
    @Test func aLongHistoryIsListedBeforeItsTokens() async throws {
        try write(".claude/sessions/42.json", claude(status: "busy"))
        try write(log, meta() + event("task_started", ago: 60))
        let id = try #require(await reader().sessions(now: now).first { $0.agent == .claude }?.session)
        let early = Mutex<[[AgentSession]]>([])
        func read(_ reader: AgentSessionReader) async -> [AgentSession] {
            await reader.sessions(now: now) { rows in early.withLock { $0.append(rows) } }
        }
        let reply = #"{"message":{"id":"m","usage":{"input_tokens":3,"output_tokens":40}}}"# + "\n"
        try write(".claude/projects/site/\(id).jsonl", reply)
        #expect(await read(reader()).first { $0.agent == .claude }?.tokens?.total == 43)
        let before = early.withLock { $0.count }
        #expect(before == 0)

        try append(".claude/projects/site/\(id).jsonl", String(repeating: String(repeating: "x", count: 999) + "\n", count: 33_000))
        let reader = reader()
        let all = await read(reader)
        #expect(all.count == 2 && all.first { $0.agent == .claude }?.tokens?.total == 43)
        let rows = early.withLock { $0 }
        let first = try #require(rows.first)
        #expect(first.map(\.id) == all.map(\.id) && first.first { $0.agent == .claude }?.tokens == nil)
        // Read by now, so there's nothing to wait for.
        let again = await read(reader), count = early.withLock { $0.count }
        #expect(again == all && count == 1)
    }
}
