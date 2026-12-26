import SwiftUI

/// The coding agents' sessions, in the calendar's place. A click brings forward the app a
/// session is in.
struct AgentSessionList: View {
    @Environment(AgentSessionsService.self) private var agents
    @Environment(AgentService.self) private var alerts
    /// Taller than its space; only then is its bottom faded.
    @State private var overflows = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(agents.sessions) { session in
                        AgentSessionRow(session: session, now: context.date) {
                            agents.open(session, then: alerts.choose(session: session.session, session.agent))
                        }
                    }
                }
                .padding(.bottom, overflows ? 12 : 0)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height > geometry.containerSize.height + 1
            } action: { _, taller in
                overflows = taller
            }
        }
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black, location: overflows ? 0.86 : 1),
                                   .init(color: overflows ? .clear : .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        // The highlight reaches past the text, which lines up with the rest of the column.
        .padding(.horizontal, -8)
        .animation(.easeOut(duration: 0.2), value: agents.sessions)
    }
}

/// Which of several waiting (or finished) sessions to go to, from what the hooks say: for
/// when the list of sessions is off, or doesn't have them all.
struct AgentRequestList: View {
    @Environment(AgentService.self) private var agents

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(agents.requests) { request in
                        AgentSessionRow(session: AgentSession(request), now: context.date, leads: true) {
                            agents.open(request)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, -8)
        .animation(.easeOut(duration: 0.2), value: agents.requests)
    }
}

extension AgentSession {
    /// The hooks give a project and no title.
    init(_ request: AgentRequest) {
        self.init(agent: request.wait.agent, session: request.id, title: request.wait.project, project: nil,
                  state: request.isDone ? .finished : .waiting(need: request.wait.agent.need),
                  since: Date(timeIntervalSince1970: request.wait.at), tokens: nil, place: .unknown)
    }
}

private struct AgentSessionRow: View {
    let session: AgentSession
    let now: Date
    /// It has somewhere to go even though its place isn't known here.
    var leads = false
    let action: () -> Void

    private var status: String { session.status(at: now) }
    private var agent: String { [session.project, session.agent.name].compactMap(\.self).joined(separator: " · ") }
    /// "In all", as the time above it is only how long this turn has taken. Waiting takes no
    /// tokens, so beside that time there's nothing to mix up, and little room.
    private var tokens: String? {
        session.tokens.map { "\(AgentSession.count($0.total)) tokens" + (session.isWaiting ? "" : " in all") }
    }
    /// How long it has been waiting comes before what it has used.
    private var counts: String? {
        let parts = [session.waited(at: now), tokens].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// A finished one can always be cleared.
    private var canClick: Bool { leads || session.place != .unknown || session.state == .finished }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(" ")
                    .frame(width: 11)
                    .overlay { StateMark(state: session.state) }
                VStack(alignment: .leading, spacing: 2) {
                    line(Text(session.title).foregroundStyle(Theme.primary),
                         Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(statusColor))
                        .font(.system(size: 12.5, weight: .semibold))
                    line(Text(agent), counts.map { Text($0) })
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableRowStyle())
        .modifier(HoverHighlight(cornerRadius: 9))
        .allowsHitTesting(canClick)
        .help(session.details)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([session.title, agent, status, session.waited(at: now).map { "for \($0)" }, tokens].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(canClick ? .isButton : [])
        .accessibilityAction { if canClick { action() } }
    }

    /// The first gives way to the second, which is always there in full.
    private func line(_ first: some View, _ second: (some View)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            first.lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            second?.fixedSize()
        }
    }

    private var statusColor: Color {
        switch session.state {
        case .waiting: Theme.attention
        case .working: Theme.secondary
        case .finished: Theme.charge
        }
    }
}

/// Dims on press: a whole row shrinking like the small buttons do would be too much.
private struct PressableRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// An orange dot, a turning ring or a tick.
private struct StateMark: View {
    let state: AgentSession.State

    var body: some View {
        switch state {
        case .waiting:
            Circle().fill(Theme.attention).frame(width: 7, height: 7)
        case .working:
            WorkingRing()
        case .finished:
            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.charge)
        }
    }
}

private struct WorkingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle().stroke(Theme.fillStrong, lineWidth: 1.8)
            Circle().trim(from: 0, to: 0.28)
                .stroke(Theme.primary, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(turning ? .linear(duration: 1.2).repeatForever(autoreverses: false) : nil, value: turning)
        }
        .frame(width: 9, height: 9)
        .onAppear { turning = !reduceMotion }
    }
}

/// How many sessions there are, in the panel's header; a click shows or hides the list.
struct AgentCounter: View {
    let active: Bool
    let action: () -> Void

    @Environment(AgentSessionsService.self) private var agents

    private var label: String {
        let count = agents.sessions.count
        return (count == 1 ? "1 agent session" : "\(count) agent sessions") + (agents.isAnyWaiting ? ", waiting for you" : "")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if agents.isAnyWaiting {
                    Circle().fill(Theme.attention).frame(width: 6, height: 6)
                } else {
                    Image(systemName: "terminal.fill").font(.system(size: 10, weight: .semibold))
                }
                Text("\(agents.sessions.count)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            }
            .fixedSize()
            .foregroundStyle(active ? Color.black : Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(active ? Theme.primary : .clear))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.2), value: active)
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 11)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
