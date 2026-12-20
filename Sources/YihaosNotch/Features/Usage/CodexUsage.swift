import Foundation

/// How much of a Codex plan is used, as Codex notes it in its own session files after each
/// reply. The format isn't documented, so anything unexpected reads as nothing to show.
struct CodexUsage: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        /// 0 to 100.
        let percent: Int
        let resets: Date
    }

    /// The five-hour limit and the weekly one. Either can be missing.
    var short: Window?
    var weekly: Window?
    /// When Codex was told.
    var noted: Date

    /// One line of a session file; nil unless it has limits in it.
    init?(line: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let stamp = root["timestamp"] as? String,
              let noted = try? Date(stamp, strategy: .iso8601.year().month().day()
                .time(includingFractionalSeconds: stamp.contains("."))),
              let payload = root["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any],
              // Some models have limits of their own, noted apart from the plan's.
              limits["limit_id"] as? String ?? "codex" == "codex"
        else { return nil }
        self.noted = noted
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any],
                  let used = window["used_percent"] as? Double, used.isFinite, (0...1000).contains(used),
                  let minutes = window["window_minutes"] as? Double,
                  // Older versions gave the seconds left instead.
                  let resets = (window["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:))
                    ?? (window["resets_in_seconds"] as? Double).map(noted.addingTimeInterval)
            else { continue }
            let read = Window(percent: min(Int(used.rounded()), 100), resets: resets)
            // By length rather than place: a plan can have only the weekly one.
            if minutes <= 24 * 60 { short = read } else { weekly = read }
        }
        if short == nil, weekly == nil { return nil }
    }

    /// The last limits noted in the end of a session file, which can start mid-line.
    static func latest(in tail: Data) -> CodexUsage? {
        for line in tail.split(separator: UInt8(ascii: "\n")).reversed()
        where line.range(of: Data(#""token_count""#.utf8)) != nil {
            if let usage = CodexUsage(line: line) { return usage }
        }
        return nil
    }

    /// Without the windows that have started afresh since: what's used of the new ones
    /// isn't known until Codex runs again. nil when that's both.
    func current(at now: Date) -> CodexUsage? {
        var usage = self
        if let window = short, window.resets <= now { usage.short = nil }
        if let window = weekly, window.resets <= now { usage.weekly = nil }
        return usage.short == nil && usage.weekly == nil ? nil : usage
    }

    /// "41%" and "resets 18:00 · week 12%", or "12%" and "of the week".
    func words(time: (Date) -> String) -> (used: String, rest: String)? {
        if let short {
            return ("\(short.percent)%", "resets \(time(short.resets))" + (weekly.map { " · week \($0.percent)%" } ?? ""))
        }
        return weekly.map { ("\($0.percent)%", "of the week") }
    }
}

/// Finds the limits in Codex's session files.
enum CodexSessions {
    /// Limits come with every reply, so they're near the end.
    private static let tail: UInt64 = 512 * 1024
    /// The newest session may have had no reply yet.
    private static let filesToTry = 5

    static func usage(home: URL = .homeDirectory) -> CodexUsage? {
        let folder = home.appending(path: ".codex/sessions", directoryHint: .isDirectory)
        // Filed by the day a session began; one carried on later keeps its place, so it's
        // the time of the last change that counts.
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        let sessions = files.compactMap { file -> (url: URL, changed: Date)? in
            guard let url = file as? URL, url.pathExtension == "jsonl",
                  let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return nil }
            return (url, changed)
        }
        return sessions.sorted { $0.changed > $1.changed }.prefix(filesToTry).lazy
            .compactMap { end(of: $0.url).flatMap(CodexUsage.latest) }.first
    }

    private static func end(of file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        return try? handle.readToEnd()
    }
}
