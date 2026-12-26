import CryptoKit
import Foundation

/// Reads the sessions both agents have on this Mac from the files they keep for themselves.
/// Nothing is written or kept, and what was said is passed over: only a session's title,
/// folder, state and token counts are taken.
///
/// None of these files is documented, so anything unexpected reads as a session with less
/// to say, or none.
actor AgentSessionReader {
    private let home: URL
    /// The longest line that's read.
    private let longest: Int
    /// The process is there, and is the one that was running at the time given.
    private let isRunning: @Sendable (pid_t, Date) -> Bool
    /// Something holds a lock on the file.
    private let isLocked: @Sendable (URL) -> Bool

    init(home: URL = .homeDirectory, longest: Int = GrowingFile.longest,
         isRunning: @escaping @Sendable (pid_t, Date) -> Bool = Processes.isRunning,
         isLocked: @escaping @Sendable (URL) -> Bool = Processes.isLocked) {
        self.home = home
        self.longest = longest
        self.isRunning = isRunning
        self.isLocked = isLocked
    }

    /// How far each file has been read, and what it came to. Only what's new is read again.
    private struct Progress<Value> { var file = GrowingFile(); var value: Value }
    private var claudeTokens: [String: Progress<AgentTokens.Claude>] = [:]
    private var codexLogs: [String: Progress<CodexSessionLog>] = [:]
    private var codexTitles: (changed: Date, titles: [String: String])?
    /// Codex's files that could matter, and when they were last looked for.
    private var codexFiles: (at: Date, files: [(url: URL, changed: Date)])?
    /// Looking at every date in a long history is most of the work, so that's done this
    /// often; what's in the files found is read each time.
    private static let lookAgain: TimeInterval = 10

    /// Stops early, with less to say, when its task is cancelled. `early` gets every session
    /// before the tokens of Claude Code's long ones are added up, which takes a moment.
    func sessions(now: Date = .now, early: @Sendable ([AgentSession]) async -> Void = { _ in }) async -> [AgentSession] {
        var claude = claude(now: now)
        let codex = codex(now: now)
        guard !Task.isCancelled else { return AgentSession.ordered(claude + codex) }
        let projects = contents(home.appending(path: ".claude/projects", directoryHint: .isDirectory))
        let transcripts = claude.map { self.transcripts(of: $0.session, in: projects) }
        let isLong = transcripts.map { $0.reduce(0) { $0 + unread($1) } > Self.much }
        func count(long: Bool) {
            for index in claude.indices where isLong[index] == long {
                for file in transcripts[index] where !Task.isCancelled { self.count(file) }
                claude[index].tokens = tokens(in: transcripts[index])
            }
        }
        count(long: false)
        if isLong.contains(true) {
            await early(AgentSession.ordered(claude + codex))
            count(long: true)
        }
        if !Task.isCancelled {
            let used = Set(transcripts.joined().map(\.path))
            claudeTokens = claudeTokens.filter { used.contains($0.key) }
        }
        return AgentSession.ordered(claude + codex)
    }

    /// About a tenth of a second's reading.
    private static let much = 32_000_000

    // MARK: Claude Code

    /// Without their tokens.
    private func claude(now: Date) -> [AgentSession] {
        let folder = home.appending(path: ".claude/sessions", directoryHint: .isDirectory)
        return contents(folder).filter { $0.pathExtension == "json" }.compactMap { url in
            guard !Task.isCancelled, let data = try? Data(contentsOf: url),
                  let file = try? JSONDecoder().decode(ClaudeSessionFile.self, from: data),
                  !file.isScripted, let (state, since) = file.state(at: now), isRunning(file.pid, file.started)
            else { return nil }
            let project = AgentSession.project(file.cwd)
            // Until it has a title, its name is made from the folder's.
            let title = (file.nameSource == "derived" ? nil : file.name) ?? file.hostSessionId.flatMap(desktopTitle)
            let named = title.flatMap { $0.isEmpty ? nil : $0 }
            return AgentSession(agent: .claude, session: file.sessionId, title: named ?? project,
                                project: named == nil ? nil : project, state: state, since: since, tokens: nil,
                                place: file.entrypoint == "claude-desktop" ? .desktop : .process(file.pid))
        }
    }

    /// The session's transcript and its subagents'. Found by name: a session that moves to a
    /// worktree changes folder.
    private func transcripts(of session: String, in projects: [URL]) -> [URL] {
        projects.flatMap { project in
            var files = [project.appending(path: "\(session).jsonl")]
            if let subagents = FileManager.default.enumerator(at: project.appending(path: "\(session)/subagents"),
                                                              includingPropertiesForKeys: nil) {
                files += subagents.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
            }
            return files.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    private func unread(_ file: URL) -> Int {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        return max(size - Int(claudeTokens[file.path]?.file.offset ?? 0), 0)
    }

    private func count(_ file: URL) {
        var progress = claudeTokens[file.path] ?? Progress(value: .init())
        progress.file.read(file, linesWith: ["\"usage\""], longest: longest, afresh: { progress.value = .init() }) {
            progress.value.add(line: $0)
        }
        claudeTokens[file.path] = progress
    }

    /// nil when nothing's noted yet, or some of it couldn't be read.
    private func tokens(in files: [URL]) -> TokenUse? {
        let read = files.map { claudeTokens[$0.path] }
        guard read.allSatisfy({ $0.map { !$0.file.isPartial } ?? false }) else { return nil }
        let total = AgentTokens.Claude.total(read.compactMap { $0?.value })
        return total.total == 0 ? nil : total
    }

    /// The title in Claude's sidebar, from the desktop app's note of the session.
    private func desktopTitle(_ session: String) -> String? {
        // Part of a file's name, so nothing that could lead elsewhere.
        guard session.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        struct Note: Decodable { let title: String? }
        let store = home.appending(path: "Library/Application Support/Claude/claude-code-sessions", directoryHint: .isDirectory)
        for account in contents(store) {
            for organisation in contents(account) {
                if let data = try? Data(contentsOf: organisation.appending(path: "\(session).json")) {
                    return (try? JSONDecoder().decode(Note.self, from: data))?.title
                }
            }
        }
        return nil
    }

    // MARK: Codex

    private func codex(now: Date) -> [AgentSession] {
        let codex = home.appending(path: ".codex", directoryHint: .isDirectory)
        let files = codexFiles(in: codex.appending(path: "sessions", directoryHint: .isDirectory), now: now)
        codexLogs = codexLogs.filter { path, _ in files.contains { $0.url.path == path } }
        guard !files.isEmpty else { return [] }
        let titles = titles(in: codex.appending(path: "session_index.jsonl"))
        let locks = codex.appending(path: "thread-writer-locks", directoryHint: .isDirectory)
        // Versions before the locks can't say.
        let hasLocks = FileManager.default.fileExists(atPath: locks.path)

        func isRunning(_ session: String) -> Bool { !hasLocks || isLocked(locks.appending(path: "\(session).lock")) }

        return files.compactMap { url, changed in
            var progress = codexLogs[url.path] ?? Progress(value: .init())
            // Quiet too long to have just finished, and not open: nothing to list. Files are
            // named by when they began and the session.
            let named = String(url.deletingPathExtension().lastPathComponent.suffix(36))
            guard !Task.isCancelled, !progress.value.isSubagent,
                  now.timeIntervalSince(changed) < AgentSession.keep || UUID(uuidString: named) == nil || isRunning(named)
            else { return nil }
            progress.file.read(url, linesWith: CodexSessionLog.needles, longest: longest, afresh: { progress.value = .init() },
                               passedOver: { progress.value.missedLine() }) {
                progress.value.add(line: $0)
            }
            codexLogs[url.path] = progress

            let log = progress.value
            guard let session = log.session, !log.isSubagent,
                  let (state, since) = log.state(isRunning: isRunning(session), at: now)
            else { return nil }
            // Chats without a project each get a folder with a made-up name.
            let project = log.cwd.isEmpty || log.cwd.contains("/Documents/Codex/") ? nil : AgentSession.project(log.cwd)
            let title = titles[session]
            return AgentSession(agent: .codex, session: session, title: title ?? project ?? "New chat",
                                project: title == nil ? nil : project, state: state, since: since,
                                tokens: log.tokens, place: log.isDesktop ? .desktop : .unknown,
                                stepped: log.stepped)
        }
    }

    private func codexFiles(in folder: URL, now: Date) -> [(url: URL, changed: Date)] {
        if let codexFiles, abs(now.timeIntervalSince(codexFiles.at)) < Self.lookAgain { return codexFiles.files }
        let files = CodexSessions.changed(since: now.addingTimeInterval(-AgentBoard.stale), in: folder)
        if !Task.isCancelled { codexFiles = (now, files) }
        return files
    }

    /// The names in Codex's sidebar, by session.
    private func titles(in index: URL) -> [String: String] {
        guard let changed = try? FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date
        else { return [:] }
        if let codexTitles, codexTitles.changed == changed { return codexTitles.titles }
        struct Entry: Decodable { let id: String; let thread_name: String? }
        var titles: [String: String] = [:]
        var file = GrowingFile()
        file.read(index, linesWith: ["\"thread_name\""]) { line in
            // Renamed ones are noted again, further down.
            guard let entry = try? JSONDecoder().decode(Entry.self, from: line), let name = entry.thread_name,
                  !name.isEmpty else { return }
            titles[entry.id] = name
        }
        if !Task.isCancelled { codexTitles = (changed, titles) }
        return titles
    }

    private func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }
}

/// A file that only gets longer, read from where the last read ended.
struct GrowingFile {
    /// The longest line to hold, in bytes.
    static let longest = 64 << 20

    private(set) var offset: UInt64 = 0
    /// Which file it was, and a digest of the last of what's been read of it: never the
    /// text itself, which can be what was said.
    private var number: UInt64 = 0
    private var ending: (length: Int, digest: SHA256Digest)?
    /// In the middle of a line too long to hold.
    private var isPassingOver = false
    /// A line was too long to hold, so what the file came to lacks it.
    private(set) var isPartial = false

    /// Hands over each new line that has one of `needles` in it. A line still being written
    /// waits for the next read. When it isn't the file it was, `afresh` comes first, and
    /// then every line from the start. `passedOver` comes in place of a line too long to hold.
    mutating func read(_ url: URL, linesWith needles: [String], chunk: Int = 4 << 20, longest: Int = Self.longest,
                       afresh: () -> Void = {}, passedOver: () -> Void = {}, _ line: (Data) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return }
        var last = Data()
        if offset > 0 {
            if let same = continued(by: handle, info) { last = same } else {
                self = GrowingFile()
                afresh()
            }
        }
        number = info.st_ino
        guard (try? handle.seek(toOffset: offset)) != nil else { return }
        let needles = needles.map { Data($0.utf8) }
        var held = Data()
        var isMore = true
        // What each round leaves behind goes with it: kept until the end, that's more than the
        // whole file.
        while isMore, !Task.isCancelled { isMore = autoreleasepool {
            guard let more = try? handle.read(upToCount: chunk), !more.isEmpty else { return false }
            held.append(more)
            var whole = held.count
            if let end = held.lastIndex(of: UInt8(ascii: "\n")) {
                whole = held.distance(from: held.startIndex, to: end) + 1
            } else if !isPassingOver, held.count <= longest {
                return true
            }
            // Without an end by now, it's passed over up to where it does end.
            let isTooLong = held[held.startIndex + whole - 1] != UInt8(ascii: "\n")
            Self.lines(in: held.prefix(whole), with: needles, isFirstWhole: !isPassingOver, isLastWhole: !isTooLong, line)
            if isTooLong, !isPassingOver { passedOver() }
            if isTooLong { (isPassingOver, isPartial) = (true, true) } else { isPassingOver = false }
            offset += UInt64(whole)
            last = Data((last + held.prefix(whole).suffix(Self.compared)).suffix(Self.compared))
            ending = (last.count, SHA256.hash(data: last))
            held = Data(held.dropFirst(whole))
            return true
        } }
    }

    /// Only the lines that are handed over are copied.
    private static func lines(in text: Data, with needles: [Data], isFirstWhole: Bool, isLastWhole: Bool, _ line: (Data) -> Void) {
        text.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var start = 0
            while start < bytes.count {
                let end = memchr(base + start, Int32(UInt8(ascii: "\n")), bytes.count - start)
                    .map { UnsafeRawPointer($0) - base }
                defer { start = (end ?? bytes.count) + 1 }
                guard end != nil || isLastWhole, start > 0 || isFirstWhole else { continue }
                let length = (end ?? bytes.count) - start
                let isWanted = needles.contains { needle in
                    needle.withUnsafeBytes { memmem(base + start, length, $0.baseAddress!, $0.count) != nil }
                }
                if isWanted { line(Data(bytes: base + start, count: length)) }
            }
        }
    }

    private static let compared = 256

    /// The last of what was read, if it's still there; nil when the file isn't the one it
    /// was. Its length alone can't say: one written over it can be as long, or longer.
    private func continued(by handle: FileHandle, _ info: stat) -> Data? {
        guard let ending, info.st_ino == number, info.st_size >= offset,
              (try? handle.seek(toOffset: offset - UInt64(ending.length))) != nil,
              let last = try? handle.read(upToCount: ending.length), SHA256.hash(data: last) == ending.digest
        else { return nil }
        return last
    }
}

/// What the system says about processes. Needs no permission.
enum Processes {
    @Sendable static func isRunning(_ pid: pid_t, by date: Date) -> Bool {
        guard let info = info(pid) else { return false }
        // Its number can have gone to another process since. (Start times have been seen a
        // moment either side of what the process itself notes.)
        let began = info.kp_proc.p_starttime
        return Double(began.tv_sec) <= date.timeIntervalSince1970 + 5
    }

    static func parent(_ pid: pid_t) -> pid_t? { info(pid)?.kp_eproc.e_ppid }

    /// Asked without taking the lock, which would get in the way of whoever wants it.
    @Sendable static func isLocked(_ url: URL) -> Bool {
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { return false }
        defer { close(file) }
        var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        return fcntl(file, F_GETLK, &lock) == 0 && lock.l_type != Int16(F_UNLCK)
    }

    private static func info(_ pid: pid_t) -> kinfo_proc? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }
}
