import AppKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// The first song after installing, while macOS asks whether the app may control the player,
/// and lyrics that couldn't be looked up. No player is asked anything, and nothing is looked up.
@MainActor
struct FirstSongTests {
    /// The user's answer to macOS's question. Until it comes every script fails, as it does
    /// for real once it has waited a few seconds.
    private final class Question: Sendable {
        private struct State {
            var allowed = false, asked = 0, early = 0
            var waiting: [CheckedContinuation<Bool, Never>] = []
        }
        private let state = Mutex(State())
        var asked: Int { state.withLock(\.asked) }
        /// Scripts sent before there was an answer.
        var early: Int { state.withLock(\.early) }

        func ask() async -> Bool {
            await withCheckedContinuation { done in
                state.withLock {
                    $0.asked += 1
                    $0.waiting.append(done)
                }
            }
        }

        func allow() {
            let waiting = state.withLock {
                $0.allowed = true
                return $0.waiting
            }
            waiting.forEach { $0.resume(returning: true) }
        }

        func run(_ script: String) -> String? {
            guard state.withLock({
                if !$0.allowed { $0.early += 1 }
                return $0.allowed
            }) else { return nil }
            if script.contains("return player position") { return "42" }
            // The artwork's script writes it to a file it names.
            if let path = script.firstMatch(of: /POSIX file "([^"]+)"/)?.output.1 {
                try? FirstSongTests.picture.write(to: URL(filePath: String(path)))
                return "ok"
            }
            return ""
        }
    }

    private nonisolated static let picture: Data = {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }()

    /// As Music reports it: without a position.
    private let playing = PlayerUpdate(state: "Playing", track: Track(id: "1", title: "Slow Tides", artist: "", album: "", duration: 200))

    @Test func theFirstSongWaitsForTheAnswer() async throws {
        let question = Question()
        let service = NowPlayingService(run: { question.run($0) }, isRunning: { _ in true },
                                        askConsent: { _ in await question.ask() })
        service.apply(playing, from: .music)
        // Shown at once, from what the player announced.
        #expect(service.track?.title == "Slow Tides")
        #expect(try await eventually { question.asked > 0 })
        for _ in 0..<50 { await Task.yield() }
        #expect(question.early == 0)
        #expect(question.asked == 1)
        #expect(service.artwork == nil)

        question.allow()
        #expect(try await eventually { service.artwork != nil })
        #expect(try await eventually { service.position(at: .now) >= 42 })
        // Answered: it isn't asked again.
        service.refreshPosition()
        for _ in 0..<50 { await Task.yield() }
        #expect(question.asked == 1)
    }

    /// The player had quit, so there was nothing to ask about.
    @Test func withoutAnAnswerItAsksAgain() async throws {
        let asked = Mutex(0)
        let service = NowPlayingService(run: { _ in nil }, isRunning: { _ in true }, askConsent: { _ in
            asked.withLock { $0 += 1 }
            return false
        })
        service.apply(playing, from: .music)
        #expect(try await eventually { asked.withLock { $0 } > 0 })
        let before = asked.withLock { $0 }
        #expect(try await eventually {
            service.refreshPosition()
            return asked.withLock { $0 } > before
        })
    }

    @Test func lyricsThatFailedAreLookedUpWhenThePanelOpens() async throws {
        let lookups = Mutex(0)
        let service = NowPlayingService(run: { _ in "1" }, isRunning: { _ in true }, fetchLyrics: { _ in
            let count = lookups.withLock {
                $0 += 1
                return $0
            }
            return count == 1 ? .failed : .found(Lyrics(lrc: "[00:00.00] Back online")!)
        })
        service.apply(PlayerUpdate(state: "Playing", track: playing.track, position: 5), from: .spotify)
        #expect(try await eventually { lookups.withLock { $0 } == 1 })
        #expect(service.lyrics == nil)
        // What opening the panel does.
        #expect(try await eventually {
            service.refreshPosition()
            return service.lyrics != nil
        })
        #expect(lookups.withLock { $0 } == 2)
    }

    /// "None" is an answer: it isn't asked for again.
    @Test func noLyricsAreNotLookedUpTwice() async throws {
        let lookups = Mutex(0)
        let service = NowPlayingService(run: { _ in "1" }, isRunning: { _ in true }, fetchLyrics: { _ in
            lookups.withLock { $0 += 1 }
            return .notFound
        })
        service.apply(PlayerUpdate(state: "Playing", track: playing.track, position: 5), from: .spotify)
        #expect(try await eventually { lookups.withLock { $0 } == 1 })
        for _ in 0..<50 { await Task.yield() }
        service.refreshPosition()
        for _ in 0..<50 { await Task.yield() }
        #expect(lookups.withLock { $0 } == 1)
    }

    /// A radio station can keep one id while its songs go by: each has its own lyrics.
    @Test func aNewTitleUnderTheSameIDIsANewSong() async throws {
        let service = NowPlayingService(run: { _ in "1" }, isRunning: { _ in true }, fetchLyrics: { track in
            .found(Lyrics(lrc: "[00:00.00] \(track.title)")!)
        })
        func play(_ title: String) {
            service.apply(PlayerUpdate(state: "Playing", track: Track(id: "station", title: title, artist: "", album: "", duration: 0),
                                       position: 1), from: .music)
        }
        play("First")
        #expect(try await eventually { service.lyrics?.lines.first?.text == "First" })
        play("Second")
        #expect(try await eventually { service.lyrics?.lines.first?.text == "Second" })
        // Known by now, without a lookup.
        play("First")
        #expect(service.lyrics?.lines.first?.text == "First")
    }
}
