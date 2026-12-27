import Foundation
import Synchronization
import Testing
@testable import YihaosNotch

/// Which lyrics are taken, and when "none" is certain, on made-up answers from LRCLIB.
struct LyricsChoiceTests {
    /// Answers in order for each address, the last one again after that; without any, it's
    /// as if offline.
    private final class Server: Sendable {
        typealias Answer = (status: Int, body: String)
        private let state: Mutex<(get: [Answer], search: [Answer], asked: [URL])>
        var asked: [URL] { state.withLock(\.asked) }
        var searches: Int { asked.count { $0.path == "/api/search" } }

        init(get: [Answer] = [], search: [Answer] = []) { state = Mutex((get, search, [])) }

        func load(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = request.url!
            let answer: Answer? = state.withLock {
                $0.asked.append(url)
                if url.path == "/api/get" { return $0.get.count > 1 ? $0.get.removeFirst() : $0.get.first }
                return $0.search.count > 1 ? $0.search.removeFirst() : $0.search.first
            }
            guard let answer else { throw URLError(.notConnectedToInternet) }
            return (Data(answer.body.utf8), HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static let track = Track(id: "1", title: "Slow Tides", artist: "Harbour Lights, The Boats", album: "Afterglow",
                                     duration: 214)
    private static let missing: Server.Answer = (404, "{}")
    private static let busy: Server.Answer = (503, "")

    private static func record(_ words: String?, duration: Double? = nil) -> String {
        let fields = [words.map { "\"syncedLyrics\": \"[00:01.00] \($0)\"" } ?? "\"syncedLyrics\": null",
                      duration.map { "\"duration\": \($0)" }].compactMap { $0 }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    private static func list(_ records: String...) -> Server.Answer { (200, "[" + records.joined(separator: ", ") + "]") }

    /// The first line found; "none" when there are certainly no lyrics, "failed" when it
    /// can't be told.
    private func words(_ server: Server, for track: Track = Self.track) async -> String? {
        switch await LyricsFetcher.fetch(for: track, pause: .zero, load: { try server.load($0) }) {
        case .found(let lyrics): lyrics.lines.first?.text
        case .notFound: "none"
        case .failed: "failed"
        }
    }

    @Test func anExactMatchIsTakenWithoutSearching() async {
        let server = Server(get: [(200, Self.record("exact"))], search: [Self.list(Self.record("searched"))])
        #expect(await words(server) == "exact")
        #expect(server.searches == 0)
        #expect(server.asked.first?.query?.contains("duration=214") == true)
    }

    /// Only the first artist is searched for.
    @Test func withoutSyncedLyricsItSearches() async {
        let server = Server(get: [(200, Self.record(nil))], search: [Self.list(Self.record("searched", duration: 214))])
        #expect(await words(server) == "searched")
        let search = URLComponents(url: server.asked.last!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(search?.first { $0.name == "artist_name" }?.value == "Harbour Lights")
    }

    /// Another version (live, remixed) would run out of step, so its length has to be within
    /// four seconds; one that doesn't say its length will do.
    @Test func theSearchTakesTheFirstOfTheRightLength() async {
        func found(_ records: String..., for track: Track = Self.track) async -> String? {
            await words(Server(get: [Self.missing], search: [(200, "[" + records.joined(separator: ", ") + "]")]), for: track)
        }
        #expect(await found(Self.record("live", duration: 300), Self.record("this", duration: 210), Self.record("later", duration: 214)) == "this")
        #expect(await found(Self.record("over", duration: 218.5)) == "none")
        #expect(await found(Self.record(nil, duration: 214), Self.record("unsaid")) == "unsaid")
        var radio = Self.track
        radio.duration = 0
        #expect(await found(Self.record("any", duration: 999), for: radio) == "any")
    }

    /// Synced lyrics that are there but empty, or have no times, don't hide the next record's.
    @Test func anEmptyRecordIsPassedOver() async {
        let empty = "{\"syncedLyrics\": \"\", \"duration\": 214}", untimed = "{\"syncedLyrics\": \"words\", \"duration\": 214}"
        let server = Server(get: [Self.missing], search: [Self.list(empty, untimed, Self.record("sung", duration: 214))])
        #expect(await words(server) == "sung")
    }

    @Test func noneIsCertainOnlyWhenBothSaySo() async {
        #expect(await words(Server(get: [Self.missing], search: [Self.list()])) == "none")
        #expect(await words(Server(get: [Self.missing], search: [Self.missing])) == "none")
        #expect(await words(Server(get: [Self.busy], search: [Self.list()])) == "failed")
        #expect(await words(Server(get: [Self.missing], search: [Self.busy])) == "failed")
        #expect(await words(Server()) == "failed")
    }

    @Test func theSearchCanMakeUpForAFailedLookup() async {
        #expect(await words(Server(get: [Self.busy], search: [Self.list(Self.record("searched", duration: 214))])) == "searched")
    }

    /// Once, and only after a failure.
    @Test func aFailureIsTriedOnceMore() async {
        let recovers = Server(get: [Self.busy, (200, Self.record("second"))], search: [Self.busy])
        #expect(await words(recovers) == "second")
        let down = Server(get: [Self.busy], search: [Self.busy])
        #expect(await words(down) == "failed")
        #expect(down.asked.count == 4)
        let none = Server(get: [Self.missing], search: [Self.list()])
        #expect(await words(none) == "none")
        #expect(none.asked.count == 2)
    }
}
