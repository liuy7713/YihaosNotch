import Foundation
import Synchronization
import Testing
@testable import YihaosNotch

/// Which of two players the notch shows, and what becomes of a click on Play that didn't
/// take. No player is asked anything: their scripts go to a stand-in, and lyrics are off.
@MainActor
struct PlayerChoiceTests {
    /// What the players would answer.
    private final class Players: Sendable {
        private struct Script { var asked: [String] = []; var answer: String? }
        private let state = Mutex(Script())
        var asked: [String] { state.withLock(\.asked) }

        /// `answer` is for reading a player's state; a command is accepted unless that's nil.
        init(answer: String? = nil) { state.withLock { $0.answer = answer } }

        func run(_ script: String) -> String? {
            state.withLock {
                $0.asked.append(script)
                if script.contains("playpause") { return $0.answer == nil ? nil : "" }
                return script.contains("set s to player state") ? $0.answer : nil
            }
        }
    }

    private func service(_ players: Players = Players(), running: Bool = true) -> NowPlayingService {
        let service = NowPlayingService(run: { players.run($0) }, isRunning: { _ in running })
        service.lyricsEnabled = false
        return service
    }

    private func update(_ title: String, _ state: String = "Playing") -> PlayerUpdate {
        PlayerUpdate(state: state, track: Track(id: title, title: title, artist: "", album: "", duration: 200), position: 10)
    }

    // MARK: Which one

    @Test func theOnePlayingWinsOverOneTouchedLater() {
        let service = service()
        service.apply(update("A"), from: .music)
        service.apply(update("B", "Paused"), from: .spotify)
        #expect(service.source == .music)
        #expect(service.track?.title == "A")
        #expect(service.isPlaying)
    }

    @Test func ofTwoPlayingTheLatestWins() {
        let service = service()
        service.apply(update("A"), from: .music)
        service.apply(update("B"), from: .spotify)
        #expect(service.track?.title == "B")
        service.apply(update("C"), from: .music)
        #expect(service.track?.title == "C")
    }

    @Test func ofTwoPausedTheLatestWins() {
        let service = service()
        service.apply(update("A", "Paused"), from: .spotify)
        service.apply(update("B", "Paused"), from: .music)
        #expect(service.source == .music)
        service.apply(update("A", "Paused"), from: .spotify)
        #expect(service.source == .spotify)
        #expect(!service.isPlaying)
    }

    /// The one playing quits: the paused one takes over, without a claim on the menu bar.
    @Test func aPausedOneTakesOverQuietly() {
        let service = service()
        service.apply(update("A", "Paused"), from: .spotify)
        service.apply(update("B"), from: .music)
        #expect(service.isRecentlyActive)
        service.apply(PlayerUpdate(state: "Stopped"), from: .music)
        #expect(service.track?.title == "A")
        #expect(!service.isPlaying)
        #expect(!service.isRecentlyActive)
    }

    /// Paused where it was, it stays a while.
    @Test func onePausedKeepsTheWingsAtFirst() {
        let service = service()
        service.apply(update("A"), from: .music)
        service.apply(update("A", "Paused"), from: .music)
        #expect(!service.isPlaying)
        #expect(service.isRecentlyActive)
    }

    @Test func theLastOneStoppingClearsEverything() {
        let service = service()
        service.apply(update("A"), from: .music)
        service.apply(PlayerUpdate(state: "Stopped"), from: .music)
        #expect(service.source == nil)
        #expect(service.track == nil)
        #expect(!service.isPlaying)
        #expect(!service.isRecentlyActive)
    }

    /// A report without a track is about the one it had; from a player with none, nothing.
    @Test func aReportWithoutATrackKeepsIt() {
        let service = service()
        service.apply(PlayerUpdate(state: "Playing"), from: .spotify)
        #expect(service.track == nil)
        service.apply(update("A"), from: .music)
        service.apply(PlayerUpdate(state: "Paused"), from: .music)
        #expect(service.track?.title == "A")
        #expect(!service.isPlaying)
    }

    // MARK: Play and pause

    /// It shows at once, and is taken back when the player turns it down.
    @Test(arguments: ["Playing", "Paused"]) func aFailedClickIsTakenBack(_ state: String) async throws {
        let players = Players()
        let service = service(players)
        service.apply(update("A", state), from: .music)
        let was = service.isPlaying
        service.playPause()
        #expect(service.isPlaying == !was)
        let back = try await eventually { service.isPlaying == was }
        #expect(back)
        #expect(players.asked.contains { $0.contains("playpause") && $0.contains(MusicSource.music.bundleID) })
    }

    @Test func aPlayerThatsGoneTakesItBackAtOnce() {
        let players = Players()
        let service = service(players, running: false)
        service.apply(update("A"), from: .music)
        service.playPause()
        #expect(service.isPlaying)
        #expect(!players.asked.contains { $0.contains("playpause") })
    }

    /// What the player has said since is news; the failed click has no say over it.
    @Test func aReportMeanwhileStands() async throws {
        let players = Players()
        let service = service(players)
        service.apply(update("A"), from: .music)
        service.playPause()
        service.apply(update("A", "Paused"), from: .music)
        let asked = try await eventually { players.asked.contains { $0.contains("playpause") } }
        #expect(asked)
        // Time for the failure to be heard of, if it were going to change anything.
        try await Task.sleep(for: .milliseconds(200))
        #expect(!service.isPlaying)
    }

    /// The command was accepted and nothing came of it: the player's own word, a second later.
    @Test func whatThePlayerSaysAfterwardsCounts() async throws {
        let fields = ["playing", "A", "", "", "200", "12", "a"].joined(separator: PlayerUpdate.fieldSeparator)
        let service = service(Players(answer: fields))
        var playing = update("A")
        playing.track?.id = "A"
        service.apply(playing, from: .music)
        service.playPause()
        #expect(!service.isPlaying)
        let back = try await eventually { service.isPlaying }
        #expect(back)
    }
}
