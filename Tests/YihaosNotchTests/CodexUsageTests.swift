import Foundation
import Testing
@testable import YihaosNotch

/// Reading limits out of Codex's session files: lines as Codex 0.177 writes them.
struct CodexUsageTests {
    private static let noted = "2026-12-12T08:07:07.080Z"
    private let start = Date(timeIntervalSince1970: 1_797_062_827)

    private static func line(primary: String? = #"{"used_percent":40.6,"window_minutes":300,"resets_at":1797080550}"#,
                             secondary: String? = #"{"used_percent":12.0,"window_minutes":10080,"resets_at":1797667350}"#,
                             id: String = #""codex""#, type: String = "token_count", at: String = noted) -> String {
        #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"\#(type)","info":null,"rate_limits":{"limit_id":\#(id),"primary":\#(primary ?? "null"),"secondary":\#(secondary ?? "null"),"plan_type":"plus"}}}"#
    }

    private func read(_ line: String) -> CodexUsage? { CodexUsage(line: Data(line.utf8)) }

    @Test func bothLimits() throws {
        let usage = try #require(read(Self.line()))
        #expect(usage.short == .init(percent: 41, resets: Date(timeIntervalSince1970: 1_797_080_550)))
        #expect(usage.weekly == .init(percent: 12, resets: Date(timeIntervalSince1970: 1_797_667_350)))
        #expect(abs(usage.noted.timeIntervalSince(start)) < 1)
    }

    @Test func toldApartByLength() throws {
        let weekly = #"{"used_percent":7,"window_minutes":10080,"resets_at":1797667350}"#
        let usage = try #require(read(Self.line(primary: weekly, secondary: nil)))
        #expect(usage.short == nil && usage.weekly?.percent == 7)
    }

    /// About five hours and about a week are known; any other length is left out.
    @Test func onlyKnownLengthsCount() throws {
        let hour = #"{"used_percent":7,"window_minutes":60,"resets_at":1797080550}"#
        let month = #"{"used_percent":9,"window_minutes":43200,"resets_at":1797667350}"#
        #expect(read(Self.line(primary: hour, secondary: month)) == nil)
        let usage = try #require(read(Self.line(secondary: month)))
        #expect(usage.short?.percent == 41 && usage.weekly == nil)
        #expect(CodexUsage.kind(minutes: 300) == .short && CodexUsage.kind(minutes: 10080) == .weekly)
        #expect(CodexUsage.kind(minutes: 1440) == nil && CodexUsage.kind(minutes: 30 * 1440) == nil)
    }

    @Test func olderVersionsGiveTheSecondsLeft() throws {
        let older = #"{"used_percent":7,"window_minutes":299,"resets_in_seconds":60}"#
        let usage = try #require(read(Self.line(primary: older, secondary: nil, id: "null")))
        #expect(abs(try #require(usage.short).resets.timeIntervalSince(usage.noted) - 60) < 0.01)
    }

    @Test(arguments: [line(primary: nil, secondary: nil), line(id: #""other-model""#), line(type: "agent_message"),
                      line(primary: #"{"used_percent":"lots"}"#, secondary: nil),
                      line(primary: #"{"used_percent":-5,"window_minutes":300,"resets_at":1}"#, secondary: nil),
                      #"{"payload":{"type":"token_count"}}"#, "{", ""])
    func anythingElseIsNothing(_ line: String) {
        #expect(read(line) == nil)
    }

    @Test func theLastOneInTheFileCounts() throws {
        let newer = Self.line(primary: #"{"used_percent":55,"window_minutes":300,"resets_at":1797080550}"#)
        // Cut mid-line at the start, and ending in a line still being written.
        let tail = [String(Self.line().dropFirst(30)), Self.line(), newer, Self.line(type: "agent_message"),
                    Self.line(primary: nil, secondary: nil), #"{"timestamp":"2026"#].joined(separator: "\n")
        #expect(CodexUsage.latest(in: Data(tail.utf8))?.short?.percent == 55)
        #expect(CodexUsage.latest(in: Data()) == nil)
    }

    @Test func aWindowThatHasResetIsntShown() throws {
        let usage = try #require(read(Self.line()))
        #expect(usage.current(at: start) == usage)
        let later = try #require(usage.current(at: Date(timeIntervalSince1970: 1_797_080_550)))
        #expect(later.short == nil && later.weekly?.percent == 12)
        #expect(usage.current(at: Date(timeIntervalSince1970: 1_797_667_350)) == nil)
    }

    @Test func whatItSays() throws {
        let usage = try #require(read(Self.line()))
        let both = try #require(usage.words { _ in "18:00" })
        #expect(both.used == "41%" && both.rest == "resets 18:00 · week 12%")
        let week = try #require(usage.current(at: Date(timeIntervalSince1970: 1_797_080_550))?.words { _ in "" })
        #expect(week.used == "12%" && week.rest == "of the week")
    }

    private func session(_ home: URL, _ path: String, _ text: String, changed: TimeInterval) throws {
        let file = home.appending(path: ".codex/sessions/\(path).jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(changed)], ofItemAtPath: file.path)
    }

    private static func reading(_ percent: Int, at: String) -> String {
        line(primary: #"{"used_percent":\#(percent),"window_minutes":300,"resets_at":1797080550}"#, at: at)
    }

    /// The reading noted last wins, whichever file changed last.
    @Test func theNewestReadingIsRead() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "Codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(CodexSessions.usage(home: home) == nil)
        let filler = String(repeating: #"{"type":"filler"}"# + "\n", count: 60_000)
        // Changed most recently, but its reading is the oldest.
        try session(home, "2026/12/12/rollout-a", Self.reading(10, at: "2026-12-12T08:00:00Z"), changed: 300)
        try session(home, "2026/12/11/rollout-b", filler + Self.reading(77, at: "2026-12-12T09:30:00.5Z") + "\n", changed: 100)
        try session(home, "2026/12/12/rollout-c", Self.reading(55, at: "2026-12-12T09:00:00Z"), changed: 200)
        // The newest has no reply yet.
        try session(home, "2026/12/12/rollout-d", #"{"type":"session_meta"}"#, changed: 400)
        #expect(CodexSessions.usage(home: home)?.short?.percent == 77)
    }

    /// Monday's conversation, carried on after eight newer ones began, has the newest
    /// reading.
    @Test func aConversationCarriedOnLaterIsRead() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "Codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try session(home, "2026/12/07/rollout-monday", Self.reading(82, at: "2026-12-17T10:00:00Z"), changed: 900)
        for day in 8...16 {
            try session(home, "2026/12/\(String(format: "%02d", day))/rollout-\(day)",
                        Self.reading(37, at: "2026-12-\(String(format: "%02d", day))T09:00:00Z"), changed: Double(day))
        }
        #expect(CodexSessions.usage(home: home)?.short?.percent == 82)
    }

    /// The ones changed last and the ones begun last, a few of each, and no others.
    @Test func theCandidatesAreTheNewestEitherWay() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "Codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for day in 1...20 {
            // Begun in day order, changed in the opposite order.
            try session(home, "2026/11/\(String(format: "%02d", day))/rollout-\(day)", "{}", changed: Double(100 - day))
        }
        try session(home, "notes/rollout-other", "{}", changed: 1000)
        let names = Set(CodexSessions.candidates(in: home.appending(path: ".codex/sessions")).map(\.url.lastPathComponent))
        let expected = Set(((1...8).map { $0 } + (13...20).map { $0 }).map { "rollout-\($0).jsonl" })
        #expect(names == expected)
    }

    /// A file that hasn't changed isn't read again; one that has is.
    @Test func unchangedFilesAreRemembered() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "Codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try session(home, "2026/12/12/rollout-a", Self.reading(20, at: "2026-12-12T08:00:00Z"), changed: 10)
        var cache: CodexSessions.Cache = [:]
        #expect(CodexSessions.usage(home: home, cache: &cache)?.short?.percent == 20)
        // New contents, same date: the remembered reading stands.
        try session(home, "2026/12/12/rollout-a", Self.reading(60, at: "2026-12-12T09:00:00Z"), changed: 10)
        #expect(CodexSessions.usage(home: home, cache: &cache)?.short?.percent == 20)
        try session(home, "2026/12/12/rollout-a", Self.reading(60, at: "2026-12-12T09:00:00Z"), changed: 20)
        #expect(CodexSessions.usage(home: home, cache: &cache)?.short?.percent == 60)
        #expect(cache.count == 1)
    }
}
