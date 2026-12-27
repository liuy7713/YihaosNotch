import Foundation
import Testing
@testable import YihaosNotch

struct LyricsTests {
    @Test func linesFollowThePosition() throws {
        let lyrics = try #require(Lyrics(lrc: "[00:01.00]first\n[00:03.50]second"))
        #expect(lyrics.line(at: 0.5) == nil)
        #expect(lyrics.line(at: 1.0) == "first")
        #expect(lyrics.line(at: 3.49) == "first")
        #expect(lyrics.line(at: 3.5) == "second")
        #expect(lyrics.line(at: 999) == "second")
    }

    @Test func severalStampsRepeatALine() throws {
        let lyrics = try #require(Lyrics(lrc: "[00:01.00][00:05.00]chorus\n[00:03.00]verse"))
        #expect(lyrics.lines.map(\.time) == [1, 3, 5])
        #expect(lyrics.line(at: 4) == "verse")
        #expect(lyrics.line(at: 5) == "chorus")
    }

    @Test func aPositiveOffsetShowsLinesSooner() throws {
        let lyrics = try #require(Lyrics(lrc: "[offset:+500]\n[00:02.00]line"))
        #expect(lyrics.line(at: 1.4) == nil)
        #expect(lyrics.line(at: 1.5) == "line")
    }

    @Test func wordTimingIsDropped() throws {
        let lyrics = try #require(Lyrics(lrc: "[00:01.00]<00:01.10>hello <00:01.50>world"))
        #expect(lyrics.lines.first?.text == "hello world")
    }

    @Test func aByteOrderMarkDoesNotHideTheFirstLine() throws {
        let lyrics = try #require(Lyrics(lrc: "\u{FEFF}[00:01.00]first"))
        #expect(lyrics.line(at: 1) == "first")
    }

    @Test func colonSeparatedHundredths() throws {
        let lyrics = try #require(Lyrics(lrc: "[00:01:50]line"))
        #expect(lyrics.lines.first?.time == 1.5)
    }

    @Test func aTimeInTheLyricStaysInTheText() throws {
        let lyrics = try #require(Lyrics(lrc: "[00:01.00]meet at [10:30]"))
        #expect(lyrics.lines.count == 1)
        #expect(lyrics.lines.first?.text == "meet at [10:30]")
    }

    @Test(arguments: ["just text", "", "[０１:００]full-width digits", "[ar:Artist]\n[ti:Title]"])
    func nothingSyncedIsNil(_ text: String) {
        #expect(Lyrics(lrc: text) == nil)
    }
}

/// When the panel wakes up for the next line, rather than looking for it all the time.
struct NextLineTests {
    private let lyrics = Lyrics(lrc: "[00:10.00]first\n[00:20.00]second\n[00:30.00]third")!
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func playhead(at seconds: Double, isPlaying: Bool = true, duration: Double = 200) -> Playhead {
        Playhead(anchor: seconds, date: start, isPlaying: isPlaying, duration: duration)
    }

    /// Seconds from the start until the next line.
    private func wait(_ playhead: Playhead, after seconds: Double = 0) -> Double? {
        lyrics.nextLine(after: start.addingTimeInterval(seconds), playhead)
            .map { ($0.timeIntervalSince(start) * 1000).rounded() / 1000 }
    }

    @Test func itWakesALittleBeforeTheLineIsSung() {
        #expect(wait(playhead(at: 0)) == 9.7)
        #expect(wait(playhead(at: 12)) == 7.7)
        // Asked later, of the same playhead.
        #expect(wait(playhead(at: 0), after: 12) == 19.7)
    }

    @Test func itSleepsWhenNoLineIsComing() {
        #expect(wait(playhead(at: 5, isPlaying: false)) == nil)
        #expect(wait(playhead(at: 30)) == nil)
        // A line past the end of the track never comes, and isn't waited for over and over.
        #expect(wait(playhead(at: 22, duration: 25)) == nil)
        #expect(wait(playhead(at: 22, duration: 25), after: 60) == nil)
        // A stream has no end.
        #expect(wait(playhead(at: 22, duration: 0)) == 7.7)
    }

    /// Waking only then shows, at every moment, the line that looking all the time would.
    @Test(arguments: [0.0, 9.69, 9.7, 15, 29.9, 45])
    func nothingIsMissedInBetween(from seconds: Double) throws {
        let lyrics = try #require(Lyrics(lrc: "[00:10.00]a\n[00:10.00]b\n[00:10.20]c\n[00:20.00]\n[00:30.00][00:41.00]d"))
        let playhead = playhead(at: seconds, duration: 40)
        var shown = lyrics.line(at: start, playhead)
        var next = lyrics.nextLine(after: start, playhead)
        var wakes = 0
        for step in 1...4_500 {
            let now = start.addingTimeInterval(Double(step) / 100)
            while let due = next, due <= now {
                // A hair late, as a sleep always is.
                let woken = due.addingTimeInterval(0.0001)
                shown = lyrics.line(at: woken, playhead)
                next = lyrics.nextLine(after: woken, playhead)
                wakes += 1
                try #require(wakes < 10, "keeps waking")
            }
            // Within a hundredth of a second of a line's time, the one before will do too.
            let right = [-0.01, 0, 0.001].map { lyrics.line(at: now.addingTimeInterval($0), playhead) }
            #expect(right.contains(shown), "at \(seconds + Double(step) / 100)")
        }
        #expect(next == nil)
    }
}

/// What has the lyrics start waiting afresh: every way the playhead can move.
@MainActor
struct PlayheadTests {
    private let lyrics = Lyrics(lrc: "[00:10.00]first\n[00:20.00]second\n[00:30.00]third")!

    private func service() -> NowPlayingService {
        let service = NowPlayingService(run: { _ in nil }, isRunning: { _ in false })
        service.lyricsEnabled = false
        return service
    }

    private func report(_ title: String = "A", _ state: String = "Playing", at position: Double?) -> PlayerUpdate {
        PlayerUpdate(state: state, track: Track(id: title, title: title, artist: "", album: "", duration: 200), position: position)
    }

    private func wait(_ service: NowPlayingService) -> Double? {
        lyrics.nextLine(after: .now, service.playhead).map(\.timeIntervalSinceNow)
    }

    @Test func aSeekMovesIt() throws {
        let service = service()
        service.apply(report(at: 11), from: .music)
        #expect(lyrics.line(at: .now, service.playhead) == "first")
        #expect(abs(try #require(wait(service)) - 8.7) < 0.5)
        let before = service.playhead
        service.seek(to: 25)
        #expect(service.playhead != before)
        #expect(lyrics.line(at: .now, service.playhead) == "second")
        #expect(abs(try #require(wait(service)) - 4.7) < 0.5)
        // Back again.
        service.seek(to: 2)
        #expect(lyrics.line(at: .now, service.playhead) == nil)
        #expect(abs(try #require(wait(service)) - 7.7) < 0.5)
    }

    @Test func pausingStopsTheWaitAndPlayingStartsItAgain() throws {
        let service = service()
        service.apply(report(at: 11), from: .music)
        service.apply(report("A", "Paused", at: 15), from: .music)
        #expect(!service.playhead.isPlaying)
        #expect(wait(service) == nil)
        #expect(lyrics.line(at: .now, service.playhead) == "first")
        service.apply(report(at: 15), from: .music)
        #expect(abs(try #require(wait(service)) - 4.7) < 0.5)
    }

    @Test func anotherSongStartsFromItsOwnPlace() throws {
        let service = service()
        service.apply(report(at: 25), from: .music)
        service.apply(report("B", at: 0), from: .music)
        #expect(lyrics.line(at: .now, service.playhead) == nil)
        #expect(abs(try #require(wait(service)) - 9.7) < 0.5)
    }

    /// A player that says it's somewhere else than was thought.
    @Test func aCorrectionMovesIt() {
        let service = service()
        service.apply(report(at: 11), from: .music)
        let before = service.playhead
        service.apply(report(at: 21), from: .music)
        #expect(service.playhead != before)
        #expect(lyrics.line(at: .now, service.playhead) == "second")
    }

    @Test func thereIsNoneWithoutATrack() {
        let service = service()
        #expect(service.position(at: .now) == 0)
        #expect(!service.playhead.isPlaying)
    }
}
