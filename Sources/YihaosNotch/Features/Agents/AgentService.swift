import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Agents")

/// Says which Claude Code or Codex session is waiting for the user, from the files
/// `AgentHookScript` leaves. Needs no permission, and does nothing until one is connected
/// in Settings.
@MainActor
@Observable
final class AgentService {
    private(set) var alert: AgentAlert?
    /// Connected agents, as their own settings say. Read when Settings looks.
    private(set) var connected: Set<CodingAgent> = []
    private(set) var present: Set<CodingAgent> = []
    private(set) var busy = false
    /// Why the last Connect or Disconnect didn't work.
    private(set) var problem: (agent: CodingAgent, text: String)?

    @ObservationIgnored private var board = AgentBoard()
    @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var nextTick: Task<Void, Never>?

    private var now: TimeInterval { Date.now.timeIntervalSince1970 }

    /// Watches for waiting sessions, if an agent was ever connected.
    func start() {
        guard watcher == nil else { return }
        AgentHookScript.refresh()
        let folder = open(AgentHookScript.waitingFolder.path, O_EVTONLY)
        guard folder >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        source.setCancelHandler { Darwin.close(folder) }
        source.activate()
        watcher = source

        board = AgentBoard(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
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
        board = AgentBoard()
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
        let (found, seen) = Self.waits(in: AgentHookScript.waitingFolder)
        settle(board.update(found, seen: seen, now: now))
    }

    /// Deletes the files of waits that are over, or marks them as seen, shows the rest, and
    /// wakes when the next one is due.
    private func settle(_ over: [String]) {
        for name in over { Self.end(name, isSeen: board.seen[name] != nil, in: AgentHookScript.waitingFolder) }
        show()
    }

    /// The waits in the folder and those marked as seen, both by the name they were written
    /// under.
    nonisolated static func waits(in folder: URL) -> (found: [String: AgentWait], seen: [String: AgentWait]) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found: [String: AgentWait] = [:], seen: [String: AgentWait] = [:]
        for file in files where ["json", "seen"].contains(file.pathExtension) {
            guard let wait = (try? Data(contentsOf: file)).flatMap(AgentWait.init(json:)) else { continue }
            let name = file.deletingPathExtension().appendingPathExtension("json").lastPathComponent
            if file.pathExtension == "json" { found[name] = wait } else { seen[name] = wait }
        }
        return (found, seen)
    }

    nonisolated static func end(_ name: String, isSeen: Bool, in folder: URL) {
        let file = folder.appending(path: name)
        let seen = file.deletingPathExtension().appendingPathExtension("seen")
        if isSeen {
            // Over one from before. Fails if the agent carried on just now, as it should.
            rename(file.path, seen.path)
        } else {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: seen)
        }
    }

    private func show() {
        let now = now
        let latest = AgentAlert(board.showing(now: now))
        if latest != alert { alert = latest }
        nextTick?.cancel()
        nextTick = board.nextChange(after: now).map { due in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(due - now + 0.05))
                guard !Task.isCancelled, let self else { return }
                self.settle(self.board.tick(now: self.now))
            }
        }
    }

    /// Brings forward the app the newest waiting session is in.
    /// The alert stays until the app has come forward: one that isn't running, or didn't
    /// open, hasn't shown its prompt.
    func openNewest() {
        guard let host = board.showing(now: now).first?.host else { return }
        // Through the workspace: an app without a Dock icon asking another to come forward
        // directly can be turned down.
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: host).first?.bundleURL else {
            log.error("\(host, privacy: .public) isn't running")
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { [weak self] _, error in
            if let error { log.error("couldn't open \(host, privacy: .public): \(error)") }
            Task { @MainActor in
                guard let self else { return }
                self.settle(self.board.opened(host, succeeded: error == nil))
            }
        }
    }

    // MARK: Connecting

    func refreshConnections() {
        present = Set(CodingAgent.allCases.filter { AgentHooks.isPresent($0) })
        connected = Set(CodingAgent.allCases.filter { AgentHooks.isConnected($0) })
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
            } catch {
                problem = (agent, "Its settings couldn't be saved. Try again.")
            }
            busy = false
            refreshConnections()
            if connected.isEmpty {
                stop()
                AgentHookScript.remove()
            } else {
                start()
            }
        }
    }

    /// Development aid (`--preview-agents`): a made-up session waiting.
    func showDemo() {
        alert = AgentAlert([AgentWait(agent: .claude, cwd: "/tmp/my-app", at: now)])
    }
}
