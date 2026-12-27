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
    /// How long it has been waiting comes before what it has used.
    private var counts: String? {
        let parts = [session.waited(at: now), session.used].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    private var spoken: String {
        [session.title, agent, status, session.waited(at: now).map { "for \($0)" }, session.used]
            .compactMap(\.self).joined(separator: ", ")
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
        // Under the row, for the pointer to rest on where there's nothing to click: without it
        // such a row, a Codex session in a terminal, shows no tooltip.
        .background { Color.clear.contentShape(Rectangle()) }
        .help(session.details)
        // Text where there's nothing to click: an action, even one that does nothing, has
        // VoiceOver call it a button.
        .accessibilityRepresentation {
            if canClick { Button(spoken, action: action) } else { Text(spoken) }
        }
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

/// Turned by Core Animation, like the music's bars: a SwiftUI animation that never ends
/// redraws the whole panel for every frame of it.
private struct WorkingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Only read so that the colours are looked up again when it changes.
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        WorkingRingLayerView(track: NSColor(Theme.fillStrong), arc: NSColor(Theme.primary), contrast: contrast,
                             turning: !reduceMotion)
            .frame(width: WorkingRingNSView.side, height: WorkingRingNSView.side)
    }
}

private struct WorkingRingLayerView: NSViewRepresentable {
    let track: NSColor
    let arc: NSColor
    let contrast: ColorSchemeContrast
    let turning: Bool

    func makeNSView(context: Context) -> WorkingRingNSView { WorkingRingNSView() }

    func updateNSView(_ view: WorkingRingNSView, context: Context) {
        view.update(track: track, arc: arc, turning: turning)
    }
}

final class WorkingRingNSView: NSView {
    static let side: CGFloat = 9
    static let animationKey = "turn"

    private let track = CAShapeLayer()
    let arc = CAShapeLayer()
    private var isTurning = false

    init() {
        let bounds = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        super.init(frame: bounds)
        // Layer-hosting: we own the layer tree.
        layer = CALayer()
        wantsLayer = true
        for ring in [track, arc] {
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: bounds, transform: nil)
            ring.fillColor = nil
            ring.lineWidth = 1.8
            layer?.addSublayer(ring)
        }
        arc.strokeEnd = 0.28
        arc.lineCap = .round
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Part of the row it's in: clicks are the row's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        matchScreen()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        matchScreen()
    }

    /// Sharp on a Retina display.
    private func matchScreen() {
        let scale = window?.backingScaleFactor ?? 2
        for ring in [track, arc] { ring.contentsScale = scale }
    }

    func update(track: NSColor, arc: NSColor, turning: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.track.strokeColor = track.cgColor
        self.arc.strokeColor = arc.cgColor
        CATransaction.commit()

        guard turning != isTurning else { return }
        isTurning = turning
        turning ? turn() : self.arc.removeAnimation(forKey: Self.animationKey)
    }

    private func turn() {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        // Clockwise: a layer's y goes up.
        turn.toValue = -2 * Double.pi
        turn.duration = 1.2
        turn.repeatCount = .infinity
        // As smooth to look at as every frame, for something this small.
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        arc.add(turn, forKey: Self.animationKey)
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
