import Foundation

/// Where a Pomodoro is: a round of focus, then a break, round after round, with a longer
/// break at the end of each set. It has no clock of its own; `TimerService` counts each
/// stage down and asks for the next.
struct Pomodoro: Equatable {
    static let focusMinutes = 25
    static let shortBreakMinutes = 5
    static let longBreakMinutes = 15
    /// Rounds of focus before the long break.
    static let rounds = 4

    enum Stage: Int, Equatable { case focus, shortBreak, longBreak }

    private(set) var stage: Stage = .focus
    /// From 1 to `rounds`. A break belongs to the round it follows.
    private(set) var round = 1

    init() {}

    /// Back where it was before the app quit; nil if there's no such place.
    init?(stage: Int, round: Int) {
        guard let stage = Stage(rawValue: stage), (1...Self.rounds).contains(round) else { return nil }
        // The last round's break is the long one, and only that round's.
        guard stage == .focus || (stage == .longBreak) == (round == Self.rounds) else { return nil }
        self.stage = stage
        self.round = round
    }

    var minutes: Int {
        switch stage {
        case .focus: Self.focusMinutes
        case .shortBreak: Self.shortBreakMinutes
        case .longBreak: Self.longBreakMinutes
        }
    }

    /// In the wings, where there's room for a word.
    var name: String { stage == .focus ? "Focus" : "Break" }

    /// In the open panel: "Focus · round 2 of 4".
    var title: String {
        "\(stage == .longBreak ? "Long break" : name) · round \(round) of \(Self.rounds)"
    }

    /// The stage after this one. It never ends by itself: the long break leads back to
    /// the first round.
    var next: Pomodoro {
        var next = self
        switch stage {
        case .focus:
            next.stage = round < Self.rounds ? .shortBreak : .longBreak
        case .shortBreak:
            next.stage = .focus
            next.round += 1
        case .longBreak:
            next = Pomodoro()
        }
        return next
    }
}
