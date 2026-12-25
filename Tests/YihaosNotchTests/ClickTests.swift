import AppKit
import SwiftUI
import Testing
@testable import YihaosNotch

/// A click on the closed notch goes to what it was showing.
struct ClickTargetTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func eachActivityHasItsPlace() throws {
        let alert = try #require(AgentAlert([AgentWait(agent: .claude, cwd: "/work/app", at: 0)]))
        #expect(ClickTarget(.timer) == .timer)
        #expect(ClickTarget(.holding(count: 2)) == .files)
        #expect(ClickTarget(.agent(alert)) == .agents)
        for other: LiveActivity? in [nil, .music, .converting(progress: 0.5), .converted(count: 2, total: 3), .timerDone] {
            #expect(ClickTarget(other) == .overview)
        }
    }

    /// Shown at 23:58, for a meeting listed under tomorrow.
    @Test func aMeetingIsFoundOnItsOwnDay() {
        let midnight = Date(timeIntervalSince1970: 1_800_057_600)
        #expect(utc.startOfDay(for: midnight) == midnight)
        let event = LiveActivity.event(id: "standup", title: "Standup", start: midnight.addingTimeInterval(300), color: .blue)
        #expect(ClickTarget(event, calendar: utc) == .agenda(.init(id: "standup", day: midnight)))
    }

    @Test func aShortMeetingThatsOverIsntOffered() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func found(_ minutes: Double) -> CalendarItem? {
            let start = now.addingTimeInterval(-90)
            let item = CalendarItem(id: "a", calendarURL: nil, title: "Ping", start: start,
                                    end: start.addingTimeInterval(minutes * 60), isAllDay: false, location: nil,
                                    color: .blue, meeting: nil)
            return CalendarService.imminentEvent(withinMinutes: 5, at: now, calendar: utc) { day in
                utc.isDate(day, inSameDayAs: start) ? [item] : []
            }
        }
        #expect(found(1) == nil)
        #expect(found(30) != nil)
    }
}

/// Several sessions waiting in one app: going there answers one of them at most.
struct AgentsSharingAnAppTests {
    private let terminal = "com.apple.Terminal", safari = "com.apple.Safari"

    private func wait(_ project: String, at: TimeInterval, _ app: String = "com.apple.Terminal") -> AgentWait {
        AgentWait(agent: .claude, cwd: "/work/\(project)", at: at, app: app)
    }

    private func board() -> AgentBoard {
        var board = AgentBoard(front: safari)
        _ = board.update(["claude-1-main.json": wait("site", at: 100), "claude-2-main.json": wait("api", at: 101)], now: 200)
        return board
    }

    private func up(_ board: AgentBoard, _ now: TimeInterval) -> [String] { board.requests(now: now).map(\.wait.project) }

    @Test func choosingOneEndsOnlyThatOne() {
        var board = board()
        #expect(up(board, 200) == ["api", "site"])
        let click = board.choose(["claude-1-main.json"])
        #expect(board.activated(terminal) == ["claude-1-main.json"])
        #expect(board.opened(terminal, click, succeeded: true).isEmpty)
        #expect(up(board, 201) == ["api"])
        // The one left is like any other: being there has been enough.
        _ = board.activated(safari)
        #expect(board.activated(terminal) == ["claude-2-main.json"])
    }

    /// The app was in front already, so nothing says it came forward.
    @Test func choosingOneInTheAppInFront() {
        var board = board()
        _ = board.activated(terminal)
        let click = board.choose(["claude-2-main.json"])
        #expect(board.opened(terminal, click, succeeded: true) == ["claude-2-main.json"])
        #expect(up(board, 201) == ["site"])
    }

    @Test func aFirstVisitOnlyLooksAndASecondEndsThem() {
        var board = board()
        #expect(board.activated(terminal).isEmpty)
        #expect(board.tick(now: 201).isEmpty)
        #expect(up(board, 202).count == 2)
        // Quiet once the app has been in front a while, and back when the user is elsewhere.
        #expect(board.nextChange(after: 210) == 231)
        #expect(board.tick(now: 231).isEmpty)
        #expect(up(board, 231).isEmpty)
        _ = board.activated(safari)
        #expect(up(board, 232).count == 2)
        #expect(board.activated(terminal).count == 2)
        #expect(up(board, 233).isEmpty)
    }

    /// What the hooks say comes first: one that carried on goes, and one that asks again is new.
    @Test func progressEndsTheRightOne() {
        var board = board()
        _ = board.activated(terminal)
        _ = board.activated(safari)
        _ = board.update(["claude-1-main.json": wait("site", at: 300), "claude-2-main.json": wait("api", at: 101)], now: 310)
        #expect(board.activated(terminal) == ["claude-2-main.json"])
        #expect(up(board, 311) == ["site"])
    }

    @Test func twoAppsAreApart() {
        var board = AgentBoard(front: safari)
        _ = board.update(["claude-1-main.json": wait("site", at: 100), "claude-2-main.json": wait("api", at: 101, "com.googlecode.iterm2")], now: 200)
        #expect(board.activated(terminal) == ["claude-1-main.json"])
        #expect(up(board, 201) == ["api"])
    }

    // MARK: Asked again while the app was on its way

    private static let one = "claude-1-main.json"

    private func alone() -> (AgentBoard, AgentBoard.Click) {
        var board = AgentBoard(front: safari)
        _ = board.update([Self.one: wait("site", at: 100)], now: 110)
        let click = board.choose([Self.one])
        _ = board.update([Self.one: wait("site", at: 120)], now: 121)
        return (board, click)
    }

    /// The app can come forward before or after it's said to have opened.
    @Test(arguments: [false, true]) func aNewerRequestOutlivesTheClickOnTheOldOne(comesForwardFirst: Bool) {
        var (board, click) = alone()
        if comesForwardFirst { #expect(board.activated(terminal).isEmpty) }
        #expect(board.opened(terminal, click, succeeded: true).isEmpty)
        if !comesForwardFirst { #expect(board.activated(terminal).isEmpty) }
        #expect(board.showing(now: 122) == [wait("site", at: 120)])
        // From here it's like any other: a while in its app, or another visit, is enough.
        var visited = board
        _ = visited.activated(safari)
        #expect(visited.activated(terminal) == [Self.one])
        #expect(board.tick(now: 122).isEmpty)
        #expect(board.tick(now: 152) == [Self.one])
    }

    @Test func aClickThatFailedLeavesNothingBehind() {
        var (board, click) = alone()
        #expect(board.opened(terminal, click, succeeded: false).isEmpty)
        #expect(board.showing(now: 122).count == 1)
        #expect(board.activated(terminal) == [Self.one])
    }

    @Test func aNewerRequestAmongSeveralIsKept() {
        var board = board()
        let click = board.choose([Self.one])
        _ = board.update([Self.one: wait("site", at: 201), "claude-2-main.json": wait("api", at: 101)], now: 202)
        #expect(board.activated(terminal).isEmpty)
        #expect(board.opened(terminal, click, succeeded: true).isEmpty)
        #expect(up(board, 203) == ["site", "api"])
        // The older one has been looked at once, the newer one hasn't.
        _ = board.activated(safari)
        #expect(board.activated(terminal) == ["claude-2-main.json"])
    }

    /// The first click's answer says nothing about the second's.
    @Test func twoClicksAreApart() {
        var board = board()
        let first = board.choose([Self.one]), second = board.choose(["claude-2-main.json"])
        #expect(board.opened(terminal, first, succeeded: true) == [Self.one])
        #expect(board.opened(terminal, second, succeeded: true) == ["claude-2-main.json"])
    }

    /// It asked again after the first click, and that was clicked too.
    private func clickedTwice() -> (AgentBoard, old: AgentBoard.Click, new: AgentBoard.Click) {
        var (board, old) = alone()
        let new = board.choose([Self.one])
        return (board, old, new)
    }

    /// Each click's answer is about what that click was on, whichever comes first.
    @Test(arguments: [false, true]) func twoClicksOnOneSessionAreApart(newestFirst: Bool) {
        var (board, old, new) = clickedTwice()
        if newestFirst {
            #expect(board.opened(terminal, new, succeeded: true) == [Self.one])
            #expect(board.opened(terminal, old, succeeded: true).isEmpty)
        } else {
            #expect(board.opened(terminal, old, succeeded: true).isEmpty)
            #expect(board.showing(now: 122) == [wait("site", at: 120)])
            #expect(board.opened(terminal, new, succeeded: true) == [Self.one])
        }
        #expect(board.showing(now: 122).isEmpty)
    }

    /// The second one didn't get there, so what it was on is still waiting.
    @Test(arguments: [false, true]) func theNewerClickFailing(newestFirst: Bool) {
        var (board, old, new) = clickedTwice()
        for click in newestFirst ? [new, old] : [old, new] {
            #expect(board.opened(terminal, click, succeeded: click == old).isEmpty)
        }
        #expect(board.showing(now: 122) == [wait("site", at: 120)])
        // The first one's app coming forward now isn't an answer to it either.
        #expect(board.activated(terminal).isEmpty)
        #expect(board.showing(now: 122) == [wait("site", at: 120)])
    }

    /// The first one's failure doesn't undo the second one's way there.
    @Test func theOlderClickFailingLeavesTheNewerOneOnItsWay() {
        var (board, old, _) = clickedTwice()
        #expect(board.opened(terminal, old, succeeded: false).isEmpty)
        let third = wait("site", at: 130)
        var again = board
        _ = again.update([Self.one: third], now: 131)
        #expect(again.activated(terminal).isEmpty && again.showing(now: 132) == [third])
        #expect(board.activated(terminal) == [Self.one])
    }

    /// The app is in front before either click hears that it opened.
    @Test func comingForwardAnswersTheNewerClick() {
        var (board, old, new) = clickedTwice()
        #expect(board.activated(terminal) == [Self.one])
        #expect(board.opened(terminal, old, succeeded: true).isEmpty)
        #expect(board.opened(terminal, new, succeeded: true).isEmpty)
        #expect(board.showing(now: 122).isEmpty)
    }

    /// Two sessions in one app, clicked in turn, the first of them asking again meanwhile.
    @Test func overlappingClicksAmongSeveral() {
        var board = board()
        let other = "claude-2-main.json", next = wait("site", at: 201)
        let first = board.choose([Self.one])
        _ = board.update([Self.one: next, other: wait("api", at: 101)], now: 202)
        let second = board.choose([other]), third = board.choose([Self.one])
        #expect(board.opened(terminal, first, succeeded: true).isEmpty)
        #expect(board.opened(terminal, third, succeeded: false).isEmpty)
        #expect(up(board, 203) == ["site", "api"])
        #expect(board.activated(terminal) == [other])
        #expect(board.opened(terminal, second, succeeded: true).isEmpty)
        #expect(board.showing(now: 203) == [next])
    }

    @Test func aNewRequestGetsAReminderOfItsOwn() {
        var board = AgentBoard(front: terminal)
        _ = board.update([Self.one: wait("site", at: 100)], now: 110)
        #expect(board.update([Self.one: wait("site", at: 135)], now: 136).isEmpty)
        #expect(board.tick(now: 141).isEmpty)
        #expect(board.tick(now: 166) == [Self.one])
    }

    /// Written after the folder was last read, so nothing has shown it yet.
    @Test func endingAWaitLeavesANewerFileAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Waits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let codex = "codex-1-main.json"
        for name in [Self.one, codex, "claude-1-main.done"] {
            let old = wait("site", at: 100), new = wait("site", at: 120)
            let file = folder.appendingPathComponent(name)
            for isSeen in name == codex ? [false, true] : [false] {
                try JSONEncoder().encode(new).write(to: file)
                AgentService.end(name, isSeen: isSeen, in: folder, was: [name: old])
                #expect(FileManager.default.fileExists(atPath: file.path), "\(name)")
                AgentService.end(name, isSeen: isSeen, in: folder, was: [name: new])
                #expect(!FileManager.default.fileExists(atPath: file.path), "\(name)")
            }
        }
        #expect(AgentService.waits(in: folder).seen[codex]?.at == 120)
    }

    // MARK: Which list has them all

    private func request(_ session: String, _ agent: CodingAgent = .claude, sub: String = "main", at: TimeInterval = 100,
                         done: Bool = false) -> AgentRequest {
        AgentRequest(id: "\(agent.rawValue)-\(session)-\(sub).\(done ? "done" : "json")",
                     wait: AgentWait(agent: agent, cwd: "/work/site", at: at), isDone: done)
    }

    private func row(_ session: String, _ agent: CodingAgent = .claude, _ state: AgentSession.State = .waiting(need: "Needs approval"),
                     since: TimeInterval = 100, place: AgentSession.Place = .desktop) -> AgentSession {
        AgentSession(agent: agent, session: session, title: "site", project: nil, state: state,
                     since: Date(timeIntervalSince1970: since), tokens: nil, place: place)
    }

    private func areAll(_ requests: [AgentRequest], in rows: [AgentSession]) -> Bool {
        AgentRequest.areAll(requests, in: rows) { $0.place != .unknown }
    }

    @Test func theSessionsHaveToBeTheOnesThatAsked() {
        let a = "0b5f0c1e-6a3d-4f0a-9d6e-0a1b2c3d4e5f", b = "1c6f1d2f-7b4e-4a1b-8e7f-1b2c3d4e5f60"
        #expect(areAll([request(a), request(b)], in: [row(a), row(b), row("c")]))
        // As many as were asked for, one of them another, though the project's name is the same.
        #expect(!areAll([request(a), request(b)], in: [row(a), row("c")]))
        // The other agent's, or one that's got on with it.
        #expect(!areAll([request(a)], in: [row(a, .codex)]))
        #expect(!areAll([request(a)], in: [row(a, .claude, .working)]))
        // A session and its helper are one row.
        #expect(areAll([request(a, .codex), request(a, .codex, sub: b)], in: [row(a, .codex)]))
        // A click on it has to lead somewhere.
        #expect(!areAll([request(a)], in: [row(a, place: .unknown)]))
        // A file named some other way.
        #expect(!areAll([AgentRequest(id: "odd", wait: wait("site", at: 100))], in: [row("")]))
    }

    @Test func aRowAboutAnEarlierApprovalIsntThisOne() {
        #expect(!areAll([request("a", .codex, at: 200)], in: [row("a", .codex, .waiting(need: "Asked for approval"), since: 100)]))
        #expect(areAll([request("a", .codex, at: 200)], in: [row("a", .codex, since: 200)]))
        // Claude Code notes the time itself, not to the moment.
        #expect(areAll([request("a", at: 200)], in: [row("a", since: 194)]))
    }

    @Test func finishedOnesAreMatchedTheSameWay() {
        #expect(areAll([request("a", done: true)], in: [row("a", .claude, .finished), row("b")]))
        #expect(!areAll([request("a", done: true)], in: [row("a"), row("b", .claude, .finished)]))
    }

    @Test func aSessionsWaitsAreFoundByItsName() {
        let board = board()
        #expect(board.names(of: "2", .claude) == ["claude-2-main.json"])
        #expect(board.names(of: "2", .codex).isEmpty)
    }

    @Test func aRequestThatWentCantBeOpened() async {
        let gone = AgentRequest(id: "claude-9-main.json", wait: wait("gone", at: 1, "com.example.never"))
        let service = await AgentService()
        #expect(await service.open(gone) == false)
        #expect(await service.openOnly() == false)
    }
}

extension ConvertServiceSuites {
    /// What the notch was clicked for shows over a conversion without losing it.
    @MainActor
    @Suite(.serialized)
    final class CoveringTests {
        private let folder: URL
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)
        private let convert: ConvertService
        private let model: NotchViewModel

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("Covering-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            settings.convertSaveLocation = .folder
            settings.convertFolder = folder.path
            settings.convertDropEnabled = true
            convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            model = NotchViewModel(settings: settings, nowPlaying: NowPlayingService(), calendar: CalendarService(),
                                   timer: TimerService(), convert: convert, agents: AgentService())
        }

        private func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
        }

        private func picture(_ name: String = "in.png") throws -> URL {
            let url = folder.appendingPathComponent(name)
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            try #require(image?.representation(using: .png, properties: [:])).write(to: url)
            return url
        }

        private func open(_ target: ClickTarget) {
            model.prepare(for: target)
            model.state = .open
            convert.panelOpened()
        }

        private func close() {
            model.state = .closed
            convert.panelClosed()
        }

        private let meeting = ClickTarget.agenda(.init(id: "a", day: .now))

        @Test func aResultWaitsUnderTheMeetingThatWasClicked() async throws {
            defer { cleanUp() }
            convert.stage([try picture()])
            convert.convert(to: .pdf)
            close()
            open(meeting)
            #expect(model.showsCards && model.eventFocus?.id == "a")
            await convert.job?.value
            // It arrived meanwhile: still the agenda, with a way to the result.
            #expect(convert.phase == .finished && model.showsCards && model.hidesConversion)
            #expect(convert.unseen)
            close()
            // Not seen yet, so the next opening shows it.
            open(.overview)
            #expect(convert.phase == .finished && !model.showsCards && !convert.unseen)
            close()
            #expect(convert.last != nil)
        }

        @Test func theHeaderGoesBackToIt() async throws {
            defer { cleanUp() }
            convert.stage([try picture()])
            convert.convert(to: .pdf)
            await convert.job?.value
            open(.timer)
            #expect(model.showingTimer && model.showsCards && convert.unseen)
            // Another card in between doesn't let go of it.
            convert.makeWay()
            #expect(convert.phase == .finished)
            model.uncover()
            #expect(!model.showsCards && !convert.unseen && !model.showingTimer)
        }

        @Test func tuckedFilesComeOutInTheirOrder() throws {
            defer { cleanUp() }
            let files = [try picture("b.png"), try picture("a.png")]
            convert.stage(files)
            convert.tuck(true)
            close()
            open(.overview)
            #expect(model.showsCards)
            close()
            open(.files)
            #expect(!model.showsCards && convert.files == files)
            close()
            // A meeting over them leaves them as they were.
            open(meeting)
            #expect(model.showsCards && !convert.tucked && convert.files == files)
        }

        /// Files dragged over always get their drop target.
        @Test func aDragComesFirst() throws {
            defer { cleanUp() }
            open(meeting)
            convert.hover([try picture()])
            #expect(!model.showsCards)
        }
    }
}
