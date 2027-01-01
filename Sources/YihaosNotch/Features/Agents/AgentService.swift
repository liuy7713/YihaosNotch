import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Agents")

/// Says which Claude Code or Codex session is waiting for the user, or has finished something
/// long, from the files `AgentHookScript` leaves. Needs no permission, and does nothing until
/// one is connected in Settings.
@MainActor
@Observable
final class AgentService {
    private(set) var alert: AgentAlert?
    /// The sessions the alert is about, newest first, to choose from when there are several.
    private(set) var requests: [AgentRequest] = []
    /// Connected agents, as their own settings say. Read when Settings looks.
    private(set) var connected: Set<CodingAgent> = []
    private(set) var present: Set<CodingAgent> = []
    private(set) var busy = false
    /// Why the last Connect or Disconnect didn't work.
    private(set) var problem: (agent: CodingAgent, text: String)?

    /// Says when a long task is done, too.
    @ObservationIgnored var showsDone = true {
        didSet { if showsDone != oldValue, watcher != nil { read() } }
    }

    @ObservationIgnored private var board: AgentBoard
    /// What each file said when it was last read, by its name.
    @ObservationIgnored private var lastRead: [String: AgentWait] = [:]
    /// The finished ones that were up while the pointer was on the open panel.
    @ObservationIgnored private var lookedAt: [AgentRequest] = []
    @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var nextTick: Task<Void, Never>?
    /// Whose settings say which agents are connected.
    @ObservationIgnored private let home: URL

    /// The time, and how long ago the user last touched anything.
    @ObservationIgnored private let clock: @MainActor () -> (now: TimeInterval, idle: TimeInterval)
    @ObservationIgnored private let wait: @MainActor (Double) async -> Void

    /// Tests pass a board, a home and a clock of their own, and what waits for it.
    init(board: AgentBoard = AgentBoard(), home: URL = .homeDirectory,
         clock: @escaping @MainActor () -> (now: TimeInterval, idle: TimeInterval) = {
             (Date.now.timeIntervalSince1970, SystemIdle.seconds)
         },
         wait: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.board = board
        self.home = home
        self.clock = clock
        self.wait = wait
        show()
    }

    private var now: TimeInterval { clock().now }

    /// Watches for waiting sessions, if an agent was ever connected.
    func start() {
        guard watcher == nil else { return }
        AgentHookScript.refresh(isWanted: CodingAgent.allCases.contains { AgentHooks.isConnected($0, home: home) })
        Self.clearLeftovers(in: AgentHookScript.waitingFolder, now: .now)
        let folder = Darwin.open(AgentHookScript.waitingFolder.path, O_EVTONLY)
        guard folder >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        source.setCancelHandler { Darwin.close(folder) }
        source.activate()
        watcher = source

        let covered = board.isCovered
        board = AgentBoard(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        cover(covered)
        follow(NSWorkspace.didActivateApplicationNotification) { $0.board.activated($1) }
        follow(NSWorkspace.didTerminateApplicationNotification) { service, app in
            app.map { service.board.finished(with: $0) } ?? []
        }
        read()
    }

    private func stop() {
        watcher?.cancel()
        watcher = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        let covered = board.isCovered
        board = AgentBoard()
        cover(covered)
        lastRead = [:]
        show()
    }

    private func follow(_ name: Notification.Name,
                        _ change: @escaping @MainActor (AgentService, String?) -> [String]) {
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settle(change(self, app))
            }
        })
    }

    /// What sessions of `agent` have asked for, as its hooks say.
    func asks(of agent: CodingAgent) -> [String: [AgentAsk]] { board.asks(of: agent, now: now) }

    private func read() {
        let (found, seen, done) = Self.waits(in: AgentHookScript.waitingFolder)
        lastRead = found.merging(done) { $1 }
        for (name, wait) in seen { lastRead[Self.seenName(name)] = wait }
        if !showsDone { done.keys.forEach { Self.end($0, isSeen: false, in: AgentHookScript.waitingFolder, was: lastRead) } }
        let (now, idle) = clock()
        settle(board.update(found, seen: seen, done: showsDone ? done : [:], now: now, idle: idle))
    }

    /// Deletes the files of waits that are over, or marks them as seen, shows the rest, and
    /// wakes when the next one is due.
    private func settle(_ over: [String]) {
        for name in over {
            let isSeen = board.seen[name] != nil
            Self.end(name, isSeen: isSeen, in: AgentHookScript.waitingFolder, was: lastRead)
            // Under its new name from now on.
            if isSeen { lastRead[Self.seenName(name)] = lastRead[name] }
        }
        show()
    }

    /// The waits in the folder and those marked as seen, both by the name they were written
    /// under, and the long tasks that are done.
    nonisolated static func waits(in folder: URL)
        -> (found: [String: AgentWait], seen: [String: AgentWait], done: [String: AgentWait]) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found: [String: AgentWait] = [:], seen: [String: AgentWait] = [:], done: [String: AgentWait] = [:]
        for file in files where ["json", "seen", "done"].contains(file.pathExtension) {
            guard let wait = (try? Data(contentsOf: file)).flatMap(AgentWait.init(json:)) else { continue }
            if file.pathExtension == "done" {
                done[file.lastPathComponent] = wait
                continue
            }
            let name = file.deletingPathExtension().appendingPathExtension("json").lastPathComponent
            if file.pathExtension == "json" { found[name] = wait } else { seen[name] = wait }
        }
        return (found, seen, done)
    }

    /// What finished while the app wasn't running is old news. When a turn began is no use
    /// once its session is long gone, which one that was killed doesn't say.
    nonisolated static func clearLeftovers(in folder: URL, now: Date) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let file = folder.appending(path: name)
            switch file.pathExtension {
            case "done": break
            case "began", "told":
                let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                guard let written, now.timeIntervalSince(written) > 7 * 24 * 60 * 60 else { continue }
            default: continue
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// `was` is what the files said when it was found to be over. One that says something
    /// else by now is about a newer wait, which hasn't been read yet: that's left alone.
    nonisolated static func end(_ name: String, isSeen: Bool, in folder: URL, was: [String: AgentWait]) {
        func isSame(_ file: URL) -> Bool {
            guard let before = was[file.lastPathComponent] else { return false }
            return (try? Data(contentsOf: file)).flatMap(AgentWait.init(json:)) == before
        }
        let file = folder.appending(path: name), seen = folder.appending(path: seenName(name))
        if isSeen {
            // Over one from before. Fails if the agent carried on just now, as it should.
            if isSame(file) { rename(file.path, seen.path) }
        } else {
            for file in name.hasSuffix(".done") ? [file] : [file, seen] where isSame(file) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private nonisolated static func seenName(_ name: String) -> String {
        (name as NSString).deletingPathExtension + ".seen"
    }

    /// Something that goes before an alert is in the closed notch, or no longer is: what's
    /// done only has its time while it can be seen.
    func cover(_ covered: Bool) {
        guard covered != board.isCovered else { return }
        // What ran out just before is over, rather than stopped.
        if !board.done.isEmpty { tick() }
        let (now, idle) = clock()
        board.cover(covered, now: now, idle: idle)
        if !board.done.isEmpty { show() }
    }

    /// Time passed.
    private func tick() {
        let (now, idle) = clock()
        settle(board.tick(now: now, idle: idle))
    }

    private func show() {
        let (now, idle) = clock()
        // What's waiting may have just come before it, or gone.
        board.timeDone(now: now, idle: idle)
        let requests = board.requests(now: now)
        if requests != self.requests { self.requests = requests }
        var latest = AgentAlert(requests.map(\.wait), areDone: requests.first?.isDone == true)
        // Observed, so an alert that was missed over a full-screen app shows again as its time
        // starts to run (see `NotchViewModel.timePressing`).
        latest?.isNoticed = board.areNoticed(requests)
        if latest != alert { alert = latest }
        nextTick?.cancel()
        nextTick = board.nextChange(after: now).map { due in
            Task { [weak self, wait] in
                await wait(due - now + 0.05)
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    /// The pointer is on the open panel, which says what's done.
    func panelLookedAt() {
        for request in requests where request.isDone && !lookedAt.contains(request) { lookedAt.append(request) }
    }

    /// The user closed the panel: what they had in front of them there is over. Not one that
    /// came up as they were leaving it, or during Clean Keyboard.
    func panelDismissed() {
        if !lookedAt.isEmpty { settle(board.looked(at: lookedAt)) }
    }

    /// However it closed. If the screen locked or went off, what was done may not have been seen.
    func panelClosed() { lookedAt = [] }

    /// The alert was clicked. With one session it goes there; false when it doesn't, as
    /// with several: which one is the user's to say.
    func openOnly() -> Bool {
        guard requests.count == 1 else { return false }
        return open(requests[0])
    }

    /// Going to the app a session is in, by way of the list of sessions. Returns what to say
    /// once that's done: the app that came forward, or nil if none did.
    func choose(session: String, _ agent: CodingAgent) -> @MainActor (String?) -> Void {
        let click = board.choose(board.names(of: session, agent))
        return { [weak self] app in
            guard let self else { return }
            self.settle(self.board.opened(app ?? "", click, succeeded: app != nil))
        }
    }

    /// Brings forward the app a session is in. False if it has carried on meanwhile, or its
    /// app isn't running: then there's nothing to go to.
    /// The alert stays until the app has come forward: one that didn't open hasn't shown its
    /// prompt.
    @discardableResult
    func open(_ request: AgentRequest) -> Bool {
        guard board.requests(now: now).contains(request) else { return false }
        let host = request.wait.host
        // Through the workspace: an app without a Dock icon asking another to come forward
        // directly can be turned down.
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: host).first?.bundleURL else {
            log.error("\(host, privacy: .public) isn't running")
            return false
        }
        let click = board.choose([request.id])
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { [weak self] _, error in
            if let error { log.error("couldn't open \(host, privacy: .public): \(error)") }
            Task { @MainActor in
                guard let self else { return }
                self.settle(self.board.opened(host, click, succeeded: error == nil))
            }
        }
        return true
    }

    // MARK: Connecting

    func refreshConnections() {
        present = Set(CodingAgent.allCases.filter { AgentHooks.isPresent($0, home: home) })
        connected = Set(CodingAgent.allCases.filter { AgentHooks.isConnected($0, home: home) })
    }

    func connect(_ agent: CodingAgent) {
        change(agent) {
            try AgentHookScript.install()
            try await AgentHooks.connect(agent)
        }
    }

    func disconnect(_ agent: CodingAgent) {
        change(agent) { try await AgentHooks.disconnect(agent) }
    }

    private func change(_ agent: CodingAgent, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            do {
                try await work()
            } catch AgentHooks.Problem.unreadable {
                problem = (agent, "Its settings file couldn't be read, so nothing was changed.")
            } catch AgentHooks.Problem.unexpectedLayout {
                problem = (agent, "Its hooks aren't laid out the way \(agent.fullName) documents them, so nothing was changed.")
            } catch AgentHooks.Problem.missingTarget {
                problem = (agent, "Its settings file is a link to one that isn't there, so nothing was changed.")
            } catch {
                problem = (agent, "Its settings couldn't be saved. Try again.")
            }
            busy = false
            refreshConnections()
            // Not from `connected`: an agent whose settings can't be read just now would lose the
            // script its entries call, and never be heard of again.
            if CodingAgent.allCases.contains(where: { AgentHooks.mayBeConnected($0, home: home) }) {
                start()
            } else {
                stop()
                AgentHookScript.remove()
            }
        }
    }

    /// Development aid (`--preview-agents`, `--preview-agent-done`): a made-up session
    /// waiting, or done.
    func showDemo(done: Bool = false, several: Bool = false) {
        var waits = [AgentWait(agent: .claude, cwd: "/tmp/my-app", at: now - 60)]
        if several {
            waits.append(AgentWait(agent: .codex, cwd: "/tmp/field-notes", at: now - 260))
            waits.append(AgentWait(agent: .claude, cwd: "/tmp/harbour-web", at: now - 900))
        }
        requests = waits.map { AgentRequest(id: $0.cwd, wait: $0, isDone: done) }
        alert = AgentAlert(waits, areDone: done)
    }
}
