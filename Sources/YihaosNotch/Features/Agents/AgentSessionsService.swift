import AppKit
import Observation

/// The sessions the open panel lists. Off until turned on in Settings, and then read only
/// while the panel is open, so it costs nothing in between.
@MainActor
@Observable
final class AgentSessionsService {
    private(set) var sessions: [AgentSession] = []

    @ObservationIgnored private let reader: AgentSessionReader
    /// Codex sessions waiting for an approval. Their files don't say; the hooks do, once
    /// Codex is connected.
    @ObservationIgnored private let codexWaiting: () -> Set<String>
    @ObservationIgnored private var following: Task<Void, Never>?
    /// Finished sessions that were clicked, and when they'd finished: one that's asked for
    /// more and finishes again is news.
    @ObservationIgnored private var seen: [String: Date] = [:]

    init(reader: AgentSessionReader = AgentSessionReader(), codexWaiting: @escaping () -> Set<String>) {
        self.reader = reader
        self.codexWaiting = codexWaiting
    }

    @ObservationIgnored private var panelIsOpen = false

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            if isOn { follow() } else {
                following?.cancel()
                sessions = []
            }
        }
    }

    var isAnyWaiting: Bool { sessions.contains(where: \.isWaiting) }

    func panelOpened() {
        panelIsOpen = true
        follow()
    }

    func panelClosed() {
        panelIsOpen = false
        following?.cancel()
    }

    /// Reads them now and every two seconds until the panel closes.
    private func follow() {
        guard isOn, panelIsOpen else { return }
        following?.cancel()
        following = Task { [weak self, reader] in
            while !Task.isCancelled {
                let found = await reader.sessions()
                guard !Task.isCancelled, let self else { return }
                let listed = Self.listed(found, codexWaiting: self.codexWaiting(), seen: self.seen)
                if listed != self.sessions { self.sessions = listed }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    static func listed(_ found: [AgentSession], codexWaiting: Set<String>, seen: [String: Date]) -> [AgentSession] {
        AgentSession.ordered(found.compactMap { session in
            if session.state == .finished, seen[session.id] == session.since { return nil }
            var session = session
            if session.agent == .codex, session.state == .working, codexWaiting.contains(session.session) {
                session.state = .waiting(need: CodingAgent.codex.need)
            }
            return session
        })
    }

    /// Brings forward the app it's in. A finished one then leaves the list, also when its
    /// app has quit or can't be told.
    func open(_ session: AgentSession) {
        guard let app = Self.app(session) else { return opened(session) }
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { [weak self] _, error in
            guard error == nil else { return }
            Task { @MainActor in self?.opened(session) }
        }
    }

    func opened(_ session: AgentSession) {
        guard session.state == .finished else { return }
        seen = seen.filter { Date.now.timeIntervalSince($0.value) < AgentSession.keep }
        seen[session.id] = session.since
        sessions.removeAll { $0.id == session.id && $0.since == session.since && $0.state == .finished }
    }

    private static func app(_ session: AgentSession) -> URL? {
        switch session.place {
        case .desktop:
            return NSRunningApplication.runningApplications(withBundleIdentifier: session.agent.desktopApp).first?.bundleURL
        case .process(let pid):
            var next: pid_t? = pid
            while let process = next, process > 1 {
                if let app = NSRunningApplication(processIdentifier: process), app.activationPolicy == .regular {
                    return app.bundleURL
                }
                next = Processes.parent(process)
            }
            return nil
        case .unknown:
            return nil
        }
    }

    /// Development aid (`--preview-sessions`): made-up sessions, read from nowhere.
    func showDemo(now: Date = .now) {
        func session(_ agent: CodingAgent, _ title: String, _ project: String?, _ state: AgentSession.State,
                     minutes: Double, tokens: Int) -> AgentSession {
            AgentSession(agent: agent, session: title, title: title, project: project, state: state,
                         since: now.addingTimeInterval(-minutes * 60), tokens: tokens, place: .unknown)
        }
        sessions = [
            session(.claude, "Fix the sign-in redirect", "harbour-web", .waiting(need: "Needs approval"), minutes: 1, tokens: 96_000),
            session(.codex, "Write the parser tests", "field-notes", .working, minutes: 3, tokens: 58_000),
            session(.claude, "Add offline maps", "trail-app", .working, minutes: 12, tokens: 412_000),
            session(.claude, "Tidy the settings page", "trail-app", .finished, minutes: 8, tokens: 1_240_000),
            session(.codex, "Plan a weekend in Lisbon", nil, .finished, minutes: 40, tokens: 12_000),
        ]
    }
}
