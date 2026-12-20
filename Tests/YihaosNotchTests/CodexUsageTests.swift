import Foundation
import Testing
@testable import YihaosNotch

/// Reading limits out of Codex's session files: lines as Codex 0.177 writes them.
struct CodexUsageTests {
    private static let noted = "2026-12-12T08:07:07.080Z"
    private let start = Date(timeIntervalSince1970: 1_797_062_827)

    private static func line(primary: String? = #"{"used_percent":40.6,"window_minutes":300,"resets_at":1797080550}"#,
                             secondary: String? = #"{"used_percent":12.0,"window_minutes":10080,"resets_at":1797667350}"#,
                             id: String = #""codex""#, type: String = "token_count") -> String {
        #"{"timestamp":"\#(noted)","type":"event_msg","payload":{"type":"\#(type)","info":null,"rate_limits":{"limit_id":\#(id),"primary":\#(primary ?? "null"),"secondary":\#(secondary ?? "null"),"plan_type":"plus"}}}"#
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

    /// A session carried on later is filed under the day it began.
    @Test func theSessionChangedLastIsRead() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "Codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(CodexSessions.usage(home: home) == nil)
        func session(_ day: String, _ text: String, changed: TimeInterval) throws {
            let folder = home.appending(path: ".codex/sessions/2026/12/\(day)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "rollout-\(day).jsonl")
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(changed)],
                                                  ofItemAtPath: file.path)
        }
        let filler = String(repeating: #"{"type":"filler"}"# + "\n", count: 60_000)
        try session("10", filler + Self.line() + "\n", changed: 100)
        try session("11", Self.line(primary: #"{"used_percent":90,"window_minutes":300,"resets_at":1797080550}"#), changed: 50)
        // The newest has no reply yet.
        try session("12", #"{"type":"session_meta"}"#, changed: 200)
        #expect(CodexSessions.usage(home: home)?.short?.percent == 41)
    }
}
