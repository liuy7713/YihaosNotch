import SwiftUI

struct NowPlayingCard: View {
    @Environment(NotchViewModel.self) private var model
    @Environment(NowPlayingService.self) private var nowPlaying

    /// Tall enough for title, artist, two lyric lines and the controls beside it.
    static let artSize: CGFloat = 112

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The artwork's colour, lifted further on glass, which is never quite black.
    private var lyricColor: Color {
        model.usesGlass ? Color(nsColor: GlassLook.readable(NSColor(nowPlaying.accent))) : nowPlaying.accent
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let track = nowPlaying.track {
                playing(track)
                    .transition(.contentSwap(reduceMotion: reduceMotion))
            } else {
                idle
                    .transition(.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: nowPlaying.track == nil)
        .animation(.easeOut(duration: 0.25), value: nowPlaying.lyrics == nil)
    }

    private func playing(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Button { nowPlaying.openPlayer() } label: {
                    ArtworkView(image: nowPlaying.artwork, size: Self.artSize, cornerRadius: 15)
                }
                .buttonStyle(PressableStyle())
                .help("Open \(nowPlaying.source?.appName ?? "player")")
                .accessibilityLabel("Open \(nowPlaying.source?.appName ?? "player")")

                VStack(alignment: .leading, spacing: 0) {
                    let whole = [track.title, track.artist, track.album].filter { !$0.isEmpty }.joined(separator: "\n")
                    Text(track.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                        .lineLimit(1)
                        .help(whole)
                    Text(track.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .help(whole)
                        .padding(.top, 2)
                    if let lyrics = nowPlaying.lyrics {
                        LyricLine(lyrics: lyrics, color: lyricColor, playhead: nowPlaying.playhead)
                            .padding(.top, 6)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                    controls
                }
                .frame(height: Self.artSize)
            }
            Scrubber(duration: track.duration, isPlaying: nowPlaying.isPlaying,
                     position: { nowPlaying.position(at: $0) },
                     onSeek: { nowPlaying.seek(to: $0) })
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            control("backward.fill", size: 13, label: "Previous track") { nowPlaying.previousTrack() }
            control(nowPlaying.isPlaying ? "pause.fill" : "play.fill", size: 19,
                    label: nowPlaying.isPlaying ? "Pause" : "Play") { nowPlaying.playPause() }
                .contentTransition(.symbolEffect(.replace))
            control("forward.fill", size: 13, label: "Next track") { nowPlaying.nextTrack() }
        }
        .padding(.leading, -8)
    }

    private func control(_ symbol: String, size: CGFloat, label: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .frame(width: 34, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 9)
        .accessibilityLabel(label)
    }

    private var idle: some View {
        HStack(alignment: .top, spacing: 14) {
            ArtworkView(image: nil, size: Self.artSize, cornerRadius: 15, isQuiet: true)
            // The players are where the artist and lyrics go, not the buttons: music that
            // starts by itself mustn't put a button under a pointer about to click.
            VStack(alignment: .leading, spacing: 10) {
                Text("Nothing playing")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                HStack(spacing: 6) {
                    ForEach(MusicSource.allCases.filter { $0.appURL != nil }, id: \.self) { source in
                        PlayerChip(source: source) { nowPlaying.openPlayer(source) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct PlayerChip: View {
    let source: MusicSource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon = source.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 14, height: 14)
                }
                Text(source.appName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Theme.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

/// The current lyric line, wrapping onto a second line when it's long. Each new line
/// slides up into place (or fades, with Reduce Motion).
///
/// It sleeps until the next line is due, and starts afresh when the playhead moves. (A
/// timeline that looks a few times a second costs far more than it seems: ticking every
/// quarter of a second or faster, SwiftUI redraws the whole panel at the display's rate.)
private struct LyricLine: View {
    let lyrics: Lyrics
    let color: Color
    let playhead: Playhead

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Goes up as each line comes due, to look again at which one that is.
    @State private var turns = 0

    private struct Song: Equatable {
        let lyrics: Lyrics
        let playhead: Playhead
    }

    var body: some View {
        words(turn: turns)
            .task(id: Song(lyrics: lyrics, playhead: playhead)) {
                while let next = lyrics.nextLine(after: .now, playhead) {
                    // Never no time at all, should the clocks disagree by a hair.
                    let wait = max(next.timeIntervalSinceNow, 0.01)
                    guard (try? await Task.sleep(for: .seconds(wait), tolerance: .milliseconds(50))) != nil else { return }
                    turns += 1
                }
            }
            .accessibilityHidden(true)
    }

    private func words(turn: Int) -> some View {
        let line = lyrics.line(at: .now, playhead) ?? ""
        return ZStack(alignment: .topLeading) {
            Text(line.isEmpty ? "♪" : line)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(color.opacity(line.isEmpty ? 0.5 : 0.95))
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
                .id(line)
                .transition(reduceMotion
                    ? .opacity
                    : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                  removal: .move(edge: .top).combined(with: .opacity)))
        }
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .topLeading)
        .clipped()
        .animation(.easeOut(duration: 0.28), value: line)
    }
}

/// Thin progress bar you can drag to seek; it thickens while dragging. Streams with no
/// fixed length (radio, live) show only the elapsed time. The timeline stops while paused.
private struct Scrubber: View {
    let duration: Double
    let isPlaying: Bool
    let position: (Date) -> Double
    let onSeek: (Double) -> Void

    @State private var dragFraction: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !isPlaying)) { context in
            let current = dragFraction.map { $0 * duration } ?? position(context.date)
            if duration > 0 {
                bar(current: current)
            } else {
                Text(current.playbackTime)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func bar(current: Double) -> some View {
        let fraction = min(max(current / duration, 0), 1)
        return VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fillStrong)
                    Capsule()
                        .fill(Theme.primary)
                        .frame(width: max(dragFraction == nil ? 4 : 6, geo.size.width * fraction))
                }
                .frame(height: dragFraction == nil ? 4 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragFraction = min(max(value.location.x / geo.size.width, 0), 1)
                        }
                        .onEnded { _ in
                            if let dragFraction { onSeek(dragFraction * duration) }
                            dragFraction = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragFraction == nil)
            }
            .frame(height: 10)

            HStack {
                Text(current.playbackTime)
                Spacer()
                // U+2212 minus sign, which lines up with the digits.
                Text("\u{2212}" + max(duration - current, 0).playbackTime)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(Theme.tertiary)
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(current.playbackTime) of \(duration.playbackTime)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSeek(min(current + 10, duration))
            case .decrement: onSeek(max(current - 10, 0))
            @unknown default: break
            }
        }
    }
}
