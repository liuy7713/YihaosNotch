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
        board.choose(["claude-1-main.json"])
        #expect(board.activated(terminal) == ["claude-1-main.json"])
        #expect(board.opened(terminal, ["claude-1-main.json"], succeeded: true).isEmpty)
        #expect(up(board, 201) == ["api"])
        // The one left is like any other: being there has been enough.
        _ = board.activated(safari)
        #expect(board.activated(terminal) == ["claude-2-main.json"])
    }

    /// The app was in front already, so nothing says it came forward.
    @Test func choosingOneInTheAppInFront() {
        var board = board()
        _ = board.activated(terminal)
        board.choose(["claude-2-main.json"])
        #expect(board.opened(terminal, ["claude-2-main.json"], succeeded: true) == ["claude-2-main.json"])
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
