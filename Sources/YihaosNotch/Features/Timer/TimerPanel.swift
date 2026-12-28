import SwiftUI

/// Shown in the right column when the header clock is clicked: presets to start a
/// timer, or the running countdown with its controls.
///
/// The last tile is the custom one: it starts whatever it shows, like the others, and
/// scrolling on it changes that (see `TimerDurations.stops`). It keeps its value, and
/// reads like the presets, always in minutes, marked only by a small ↕ after "min".
struct TimerPanel: View {
    @Environment(TimerService.self) private var timer
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let presets = [1, 3, 5, 10, 15, 25, 45]

    var body: some View {
        ZStack(alignment: .topLeading) {
            if timer.isActive {
                running.transition(.contentSwap(reduceMotion: reduceMotion))
            } else {
                presets.transition(.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: timer.isActive)
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Timer")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .padding(.leading, CalendarCard.inset)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(Self.presets, id: \.self) { minutes in
                    Button { timer.start(minutes: minutes) } label: {
                        tile(minutes: minutes)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("\(minutes) minute timer")
                }
                customTile
            }
            .padding(.horizontal, CalendarCard.inset)
            pomodoroTile
                .padding(.horizontal, CalendarCard.inset)
                // The same gap as between the tiles above.
                .padding(.top, -2)
        }
    }

    /// A row of its own, with room to say what it does.
    private var pomodoroTile: some View {
        Button { timer.startPomodoro() } label: {
            HStack(spacing: 6) {
                Text("Pomodoro")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Spacer(minLength: 0)
                Text("\(Pomodoro.focusMinutes) min focus, \(Pomodoro.shortBreakMinutes) min break")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.fill))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .help("Repeats until you stop it, with a \(Pomodoro.longBreakMinutes) minute break after every \(Pomodoro.rounds) rounds")
        .accessibilityLabel("Pomodoro: \(Pomodoro.focusMinutes) minutes of focus, then a \(Pomodoro.shortBreakMinutes) minute break, repeating")
    }

    private var customTile: some View {
        let minutes = settings.customTimerMinutes
        return Button { timer.start(minutes: minutes) } label: {
            tile(minutes: minutes, adjustable: true)
        }
        .buttonStyle(PressableStyle())
        .onScrollSteps { steps in adjustCustom(by: steps, haptic: true) }
        .help("Scroll to change")
        .accessibilityLabel("Custom timer")
        .accessibilityValue(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide)))
        .accessibilityHint("Adjust to change the length.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustCustom(by: 1, haptic: false)
            case .decrement: adjustCustom(by: -1, haptic: false)
            @unknown default: break
            }
        }
    }

    private func adjustCustom(by steps: Int, haptic: Bool) {
        let new = TimerDurations.adjust(settings.customTimerMinutes, by: steps)
        // At either end nothing changes and nothing ticks: the missing tick is the stop.
        guard new != settings.customTimerMinutes else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            settings.customTimerMinutes = new
        }
        // Every stop ticks (the stepper already limits how fast they come).
        guard haptic, settings.hapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func tile(minutes: Int, adjustable: Bool = false) -> some View {
        VStack(spacing: 0) {
            Text("\(minutes)")
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.primary)
                .contentTransition(.numericText())
                .lineLimit(1)
            HStack(spacing: 2) {
                Text("min")
                    .font(.system(size: 9.5, weight: .medium))
                if adjustable {
                    // Arrows rather than chevrons, which are macOS's pop-up-menu sign:
                    // a click here starts the timer.
                    Image(systemName: "arrow.up.and.down")
                        .font(.system(size: 7, weight: .semibold))
                }
            }
            .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.fill))
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var running: some View {
        let isPaused = timer.isPaused
        return VStack(alignment: .leading, spacing: 12) {
            TimelineView(.animation(minimumInterval: 1, paused: isPaused)) { _ in
                let remaining = timer.remaining()
                VStack(alignment: .leading, spacing: 10) {
                    Text(remaining.countdownText)
                        .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(isPaused ? Theme.secondary : Theme.primary)
                        .contentTransition(.numericText(countsDown: true))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.fillStrong)
                            Capsule()
                                .fill(Theme.primary)
                                .frame(width: geo.size.width * (timer.total > 0 ? remaining / timer.total : 0))
                        }
                    }
                    .frame(height: 4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(timer.pomodoro?.title ?? "Timer"), \(Duration.seconds(Int(remaining.rounded(.up))).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))) left")
            }
            HStack(spacing: 8) {
                if let pomodoro = timer.pomodoro {
                    Text(pomodoro.title)
                        .foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                }
                Text(isPaused ? "Paused" : "Ends at \((Date.now + timer.remaining()).shortTime)")
                    .foregroundStyle(Theme.tertiary)
            }
            .lineLimit(1)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            HStack(spacing: 6) {
                pill(isPaused ? "Resume" : "Pause", symbol: isPaused ? "play.fill" : "pause.fill") {
                    isPaused ? timer.resume() : timer.pause()
                }
                if let pomodoro = timer.pomodoro {
                    pill("Skip", symbol: "forward.end.fill") { timer.skip() }
                        .accessibilityLabel("Skip to \(pomodoro.next.name.lowercased())")
                    Spacer(minLength: 0)
                    pill("Stop", symbol: "stop.fill") { timer.cancel() }
                        .accessibilityLabel("Stop Pomodoro")
                } else {
                    pill("1 min", symbol: "plus") { timer.addMinute() }
                    Spacer(minLength: 0)
                    pill(nil, symbol: "xmark") { timer.cancel() }
                        .help("Cancel timer")
                        .accessibilityLabel("Cancel timer")
                }
            }
        }
        .padding(.horizontal, CalendarCard.inset)
        .padding(.top, 4)
    }

    private func pill(_ title: String?, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
                if let title { Text(title) }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.primary)
            .padding(.horizontal, title == nil ? 8 : 10)
            .frame(height: 24)
            .background(Capsule().fill(Theme.fillStrong))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}
