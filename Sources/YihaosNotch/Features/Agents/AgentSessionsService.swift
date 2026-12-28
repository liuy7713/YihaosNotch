import AppKit
import Observation

/// The sessions the open panel lists. Off until turned on in Settings, and then read only
/// while the panel is open, so it costs nothing in between.
@MainActor
@Observable
final class AgentSessionsService {
    private(set) var sessions: [AgentSession] = []
    /// They've been read since the panel opened.
    private(set) var hasRead = false

    /// Only there while it's on: it remembers what it has read.
    @ObservationIgnored private(set) var reader: AgentSessionReader?
    @ObservationIgnored private let makeReader: () -> AgentSessionReader
    /// Approvals Codex sessions have asked for. Their files don't say; the hooks do, once
    /// Codex is connected.
    @ObservationIgnored private let codexAsks: () -> [String: [AgentAsk]]
    @ObservationIgnored private var following: Task<Void, Never>?
    /// Finished sessions that were clicked, and when they'd finished: one that's asked for
    /// more and finishes again is news.
    @ObservationIgnored private var seen: [String: Date] = [:]

    init(makeReader: @escaping () -> AgentSessionReader = { AgentSessionReader() },
         codexAsks: @escaping () -> [String: [AgentAsk]], pause: Duration = .seconds(2)) {
        self.makeReader = makeReader
        self.codexAsks = codexAsks
        self.pause = pause
    }

    /// Between one reading and the next, while the panel is open.
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private var panelIsOpen = false

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            if isOn { follow() } else {
                // Nothing it read stays, and a read that's under way stops.
                following?.cancel()
                following = nil
                reader = nil
                sessions = []
                seen = [:]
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
        hasRead = false
        following?.cancel()
    }

    /// Reads them now and every so often until the panel closes.
    private func follow() {
        guard isOn, panelIsOpen else { return }
        following?.cancel()
        let reader = reader ?? makeReader()
        self.reader = reader
        following = Task { [weak self] in
            while !Task.isCancelled {
                let found = await reader.sessions { [weak self] in await self?.show($0) }
                guard !Task.isCancelled, let self else { return }
                self.show(found)
                try? await Task.sleep(for: pause)
            }
        }
    }

    private func show(_ found: [AgentSession]) {
        guard !Task.isCancelled else { return }
        let listed = Self.listed(found, codexAsks: codexAsks(), seen: seen)
        if listed != sessions { sessions = listed }
        if !hasRead { hasRead = true }
    }

    static func listed(_ found: [AgentSession], codexAsks: [String: [AgentAsk]], seen: [String: Date]) -> [AgentSession] {
        AgentSession.ordered(found.compactMap { session in
            if session.state == .finished, seen[session.id] == session.since { return nil }
            var session = session
            if session.agent == .codex, session.state == .working,
               let ask = open(codexAsks[session.session] ?? [], in: session) {
                session.state = .waiting(need: ask.isSeen ? "Asked for approval" : CodingAgent.codex.need)
                session.since = ask.at
            }
            return session
        })
    }

    /// The approval a working session is held up by, as far as can be told: asked for in
    /// this turn, and not got on from since. One the user hasn't been to see comes first.
    private static func open(_ asks: [AgentAsk], in session: AgentSession) -> AgentAsk? {
        let open = asks.filter { ask in
            // A second for clocks read a moment apart.
            guard ask.at > session.since.addingTimeInterval(-1) else { return false }
            // A subagent's steps aren't in the session's own file.
            guard ask.isMain, let stepped = session.stepped else { return true }
            return stepped < ask.at.addingTimeInterval(1)
        }
        return open.filter { !$0.isSeen }.max { $0.at < $1.at } ?? open.max { $0.at < $1.at }
    }

    /// Brings forward the app it's in. A finished one then leaves the list, also when its
    /// app has quit or can't be told. `then` hears which app came forward, or nil.
    func open(_ session: AgentSession, then: @escaping @MainActor (String?) -> Void = { _ in }) {
        guard let app = Self.app(session) else {
            opened(session)
            return then(nil)
        }
        let host = app.bundleIdentifier
        guard let url = app.bundleURL else { return then(nil) }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            let failed = error != nil
            Task { @MainActor in
                if !failed { self?.opened(session) }
                then(failed ? nil : host)
            }
        }
    }

    /// A click on it has somewhere to go.
    static func leads(_ session: AgentSession) -> Bool { app(session)?.bundleURL != nil }

    func opened(_ session: AgentSession) {
        guard session.state == .finished else { return }
        seen = seen.filter { Date.now.timeIntervalSince($0.value) < AgentSession.keep }
        seen[session.id] = session.since
        sessions.removeAll { $0.id == session.id && $0.since == session.since && $0.state == .finished }
    }

    private static func app(_ session: AgentSession) -> NSRunningApplication? {
        switch session.place {
        case .desktop:
            return NSRunningApplication.runningApplications(withBundleIdentifier: session.agent.desktopApp).first
        case .process(let pid):
            var next: pid_t? = pid
            while let process = next, process > 1 {
                if let app = NSRunningApplication(processIdentifier: process), app.activationPolicy == .regular {
                    return app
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
                     minutes: Double, _ tokens: TokenUse) -> AgentSession {
            AgentSession(agent: agent, session: title, title: title, project: project, state: state,
                         since: now.addingTimeInterval(-minutes * 60), tokens: tokens, place: .unknown)
        }
        sessions = [
            session(.claude, "Fix the sign-in redirect", "harbour-web", .waiting(need: "Needs approval"), minutes: 1,
                    TokenUse(input: 2_000, output: 14_000, cacheWrite: 80_000, cacheRead: 864_000)),
            session(.codex, "Write the parser tests", "field-notes", .working, minutes: 3,
                    TokenUse(input: 49_000, output: 9_000, cacheRead: 512_000)),
            session(.claude, "Add offline maps", "trail-app", .working, minutes: 12,
                    TokenUse(input: 1_000, output: 96_000, cacheWrite: 315_000, cacheRead: 9_140_000)),
            session(.claude, "Tidy the settings page", "trail-app", .finished, minutes: 8,
                    TokenUse(input: 3_000, output: 310_000, cacheWrite: 927_000, cacheRead: 41_300_000)),
            session(.codex, "Plan a weekend in Lisbon", nil, .finished, minutes: 40,
                    TokenUse(input: 10_000, output: 2_000, cacheRead: 31_000)),
        ]
    }
}
