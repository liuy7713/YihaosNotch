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
            // By length rather than place: a plan can have only the weekly one. A length
            // that's neither is left out rather than shown as one of them.
            switch Self.kind(minutes: minutes) {
            case .short?: short = read
            case .weekly?: weekly = read
            case nil: break
            }
        }
        if short == nil, weekly == nil { return nil }
    }

    enum Kind { case short, weekly }

    /// About five hours, or about a week; nil for any other length.
    static func kind(minutes: Double) -> Kind? {
        switch minutes {
        case 4 * 60...6 * 60: .short
        case 6 * 24 * 60...8 * 24 * 60: .weekly
        default: nil
        }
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
    /// From each end: enough to get past sessions that have had no reply yet.
    static let candidates = 8

    /// What a file held when last read, so one that hasn't changed isn't read again.
    struct Reading: Sendable {
        let changed: Date
        let usage: CodexUsage?
    }

    typealias Cache = [String: Reading]

    /// The newest limits noted in the sessions changed last and those begun last.
    ///
    /// Sessions are filed by the day they began (`sessions/2026/12/20/rollout-….jsonl`)
    /// and stay there when carried on, so the most recently changed are found by their
    /// files' dates (a session begun on Monday and carried on today is one of them), and
    /// those just begun by their folders. Only those files' ends are read, and of those only
    /// the ones changed since `cache` saw them.
    static func usage(home: URL = .homeDirectory, cache: inout Cache) -> CodexUsage? {
        let files = candidates(in: home.appending(path: ".codex/sessions", directoryHint: .isDirectory))
        var kept: Cache = [:]
        for (url, changed) in files {
            let reading = cache[url.path].flatMap { $0.changed == changed ? $0 : nil }
                ?? Reading(changed: changed, usage: end(of: url).flatMap(CodexUsage.latest))
            kept[url.path] = reading
        }
        cache = kept
        // Whichever was noted last, not whichever file changed last: a file can be touched
        // without a new reading.
        return kept.values.compactMap(\.usage).max { $0.noted < $1.noted }
    }

    static func usage(home: URL = .homeDirectory) -> CodexUsage? {
        var cache: Cache = [:]
        return usage(home: home, cache: &cache)
    }

    /// The sessions changed last and those begun last, `candidates` of each (often the
    /// same). Every file's date is looked at, which is quick; none is opened.
    static func candidates(in folder: URL) -> [(url: URL, changed: Date)] {
        var begunLast: [(url: URL, changed: Date)] = []
        var changedLast: [(url: URL, changed: Date)] = []
        for day in days(in: folder) {
            for file in files(in: day).sorted(by: { $0.url.lastPathComponent > $1.url.lastPathComponent }) {
                if begunLast.count < candidates { begunLast.append(file) }
                // Kept short as it goes: the whole history is never sorted.
                if changedLast.count < candidates || file.changed > changedLast[changedLast.count - 1].changed {
                    let place = changedLast.firstIndex { $0.changed < file.changed } ?? changedLast.count
                    changedLast.insert(file, at: place)
                    if changedLast.count > candidates { changedLast.removeLast() }
                }
            }
        }
        var seen = Set<String>()
        return (changedLast + begunLast).filter { seen.insert($0.url.path).inserted }
    }

    /// Every session changed since `date`, however many there are.
    static func changed(since date: Date, in folder: URL) -> [(url: URL, changed: Date)] {
        var found: [(url: URL, changed: Date)] = []
        for day in days(in: folder) {
            if Task.isCancelled { return [] }
            found += files(in: day).filter { $0.changed > date }
        }
        return found
    }

    /// The folders of the days sessions began on, the latest first.
    private static func days(in folder: URL) -> [URL] {
        numbered(in: folder).flatMap(numbered).flatMap(numbered)
    }

    private static func files(in day: URL) -> [(url: URL, changed: Date)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: day, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap { url in
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (url, $0) }
        }
    }

    /// The folders named with a number, highest first: years, months or days.
    private static func numbered(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { url in Int(url.lastPathComponent).map { (url, $0) } }
            .sorted { $0.1 > $1.1 }.map(\.0)
    }

    private static func end(of file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        return try? handle.readToEnd()
    }
}
