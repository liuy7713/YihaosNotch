import AppKit
import EventKit
import SwiftUI
import os
import Testing
@testable import YihaosNotch

extension ConvertServiceSuites {
    /// Every main view draws with made-up content: a service missing from its environment, or
    /// a state nobody looked at, otherwise only shows as a crash or an empty panel once
    /// someone opens it. Nothing appears on the screen: the views are never in a window.
    /// Nothing real is behind them either: no calendar, player, agents' settings or network.
    ///
    /// `DRAWINGS=FOLDER swift test --filter DrawingTests` also writes each one as a picture,
    /// to look at without the app.
    ///
    /// Left out, as they start something real as they appear: the camera mirror (the camera)
    /// and the welcome's permissions (which look at each permission, and at the players).
    @MainActor
    @Suite(.serialized)
    final class DrawingTests {
        /// What drawing the panel must never do.
        private final class NoCalendar: EventStore {
            func reset() { Issue.record("read the calendar") }
            func calendars(for entityType: EKEntityType) -> [EKCalendar] {
                Issue.record("read the calendar")
                return []
            }
            func predicateForEvents(withStart startDate: Date, end endDate: Date, calendars: [EKCalendar]?) -> NSPredicate {
                NSPredicate(value: false)
            }
            func events(matching predicate: NSPredicate) -> [EKEvent] { [] }
            func requestFullAccessToEvents(completion: @escaping @Sendable (Bool, (any Error)?) -> Void) {
                Issue.record("asked for the calendar")
            }
        }

        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool)
        private let folder: URL

        /// With nothing in it until it's filled.
        private let nowPlaying = NowPlayingService()
        private let battery = BatteryService()
        private let calendar = CalendarService(store: NoCalendar(), status: { .denied })
        private let timer = TimerService()
        private let updates = UpdateService(offering: Release(
            version: AppVersion("99.0")!, notes: "", download: URL(string: "https://example.com/x.dmg")!, sha256: ""), fetch: { _ in
            Issue.record("asked GitHub")
            throw URLError(.cancelled)
        })
        private let convert: ConvertService
        private let ask = AskService(findModel: { FakeModel { _, _ in "• The hall is booked for Friday.\n• Doors open at seven." } })
        private let cleaning = FakeCleaningSystem()
        private let cleaner: CleanKeyboardSession
        private let agents: AgentService
        private let sessions = AgentSessionsService(codexAsks: { [:] })
        private let codex = CodexUsageService()
        private let binRefuses = OSAllocatedUnfairLock(initialState: false)
        private let keepAwake = KeepAwakeService(hold: { _ in true }, save: { _ in })
        private let model: NotchViewModel

        init() throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "Drawing-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            settings.convertSaveLocation = .folder
            settings.convertFolder = folder.path
            settings.convertDropEnabled = true
            timer.sound = {}
            timer.haptic = {}
            convert = ConvertService(settings: settings, recycle: { [binRefuses] _ in
                if binRefuses.withLock(\.self) { throw CocoaError(.fileWriteNoPermission) }
            }, sizer: { _ in 1_200_000 })
            cleaner = CleanKeyboardSession(system: cleaning) { 30 }
            agents = AgentService(home: folder)
            model = NotchViewModel(settings: settings, nowPlaying: nowPlaying, calendar: calendar, timer: timer,
                                   convert: convert, agents: agents)
            convert.onFilesChanged = { [ask] in ask.filesChanged($0) }
            model.cleanKeyboardShowing = { [cleaner] in cleaner.phase.isShowing }
        }

        /// The app's own made-up track and events.
        private func fill() { DemoContent.fill(nowPlaying: nowPlaying, calendar: calendar) }

        private func cleanUp() {
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
            try? FileManager.default.removeItem(at: folder)
        }

        // MARK: Drawing

        /// The open panel, its flares and some of its shadow.
        private static let panel = CGSize(width: 700, height: 270)
        private static let closed = CGSize(width: 460, height: 60)
        private static let drawn = NotchGeometry.drawn(menuBarHeight: 30)
        /// A 14-inch MacBook's, at its widest setting.
        private static let wide = NotchGeometry.hardware(CGSize(width: 225, height: 38))
        private static let geometries = [("notch", NotchGeometry.hardware(CGSize(width: 185, height: 32))),
                                         ("wide notch", wide), ("no notch", drawn)]

        /// The whole notch, as the app makes it (see AppDelegate), less the camera: only the
        /// mirror reads that.
        private var notch: some View {
            NotchRootView()
                .environment(model)
                .environment(settings)
                .environment(nowPlaying)
                .environment(battery)
                .environment(calendar)
                .environment(timer)
                .environment(updates)
                .environment(convert)
                .environment(ask)
                .environment(cleaner)
                .environment(agents)
                .environment(sessions)
                .environment(codex)
                .environment(keepAwake)
        }

        private static func host(_ view: some View, _ size: CGSize, contrast: Bool = false, reduceMotion: Bool = false) -> NSView {
            let host = NSHostingView(rootView: view
                .environment(\._colorSchemeContrast, contrast ? .increased : .standard)
                .environment(\._accessibilityReduceMotion, reduceMotion))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            return host
        }

        /// Draws `view` and checks there's something to see: at least `parts` in a thousand of
        /// it stand out from black.
        private func draw(_ name: String, _ view: some View, _ size: CGSize, parts: Int = 10,
                          contrast: Bool = false, reduceMotion: Bool = false,
                          sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let host = Self.host(view, size, contrast: contrast, reduceMotion: reduceMotion)
            // What it does as it appears, and what that changes.
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
            try look(at: host, name, parts: parts, sourceLocation: sourceLocation)
        }

        private func look(at host: NSView, _ name: String, parts: Int = 10,
                          sourceLocation: SourceLocation = #_sourceLocation) throws {
            let picture = try Self.picture(of: host)
            if let folder = ProcessInfo.processInfo.environment["DRAWINGS"] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try picture.representation(using: .png, properties: [:])?
                    .write(to: URL(filePath: folder).appending(path: "\(name).png"))
            }
            #expect(Self.partsSeen(in: picture) >= parts, "\(name) is blank, or nearly", sourceLocation: sourceLocation)
        }

        private static func picture(of host: NSView) throws -> NSBitmapImageRep {
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            return picture
        }

        /// How much of a picture stands out from black (or nothing), in thousandths.
        private static func partsSeen(in picture: NSBitmapImageRep) -> Int {
            // On black, as plain bytes: asking for one colour at a time takes longer than drawing.
            let (width, height) = (picture.pixelsWide, picture.pixelsHigh)
            guard let image = picture.cgImage, let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 0 }
            context.setFillColor(.black)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            var seen = 0, looked = 0
            for y in stride(from: 0, to: height, by: 2) {
                for at in stride(from: y * width * 4, to: (y + 1) * width * 4, by: 8) {
                    looked += 1
                    if max(bytes[at], bytes[at + 1], bytes[at + 2]) > 51 { seen += 1 }
                }
            }
            return looked > 0 ? seen * 1000 / looked : 0
        }

        private func drawPanel(_ name: String, contrast: Bool = false, reduceMotion: Bool = false,
                               sourceLocation: SourceLocation = #_sourceLocation) async throws {
            model.state = .open
            try await draw("panel, \(name)", notch, Self.panel, contrast: contrast,
                           reduceMotion: reduceMotion, sourceLocation: sourceLocation)
        }

        /// Black, and black with one small word on it.
        @Test func blankIsToldFromNearlyBlank() throws {
            defer { cleanUp() }
            func seen(_ view: some View) throws -> Int {
                try Self.partsSeen(in: Self.picture(of: Self.host(view.background(Color.black), CGSize(width: 200, height: 40))))
            }
            #expect(try seen(Color.black) == 0)
            #expect(try seen(Text("Done").foregroundStyle(Theme.primary).frame(width: 200, height: 40)) >= 10)
        }

        // MARK: The open panel

        @Test func thePanelAsItOpens() async throws {
            defer { cleanUp() }
            try await drawPanel("calendar not connected, nothing playing")
            fill()
            for (name, geometry) in Self.geometries {
                model.geometry = geometry
                try await drawPanel("cards, \(name)")
            }
            try await drawPanel("cards, more contrast", contrast: true)
            try await drawPanel("cards, less motion", reduceMotion: true)
        }

        @Test func aCrowdedHeader() async throws {
            defer { cleanUp() }
            fill()
            battery.showDemo()
            agents.showDemo()
            sessions.showDemo()
            codex.showDemo()
            keepAwake.turnOn(hours: 2)
            timer.start(minutes: 25)
            try convert.stage([picture("Harbour.png")])
            convert.tuck(true)
            for (name, geometry) in Self.geometries {
                model.geometry = geometry
                try await drawPanel("crowded, \(name)")
            }
            try await drawPanel("crowded, more contrast", contrast: true, reduceMotion: true)
            model.flash(.volume(level: 0.6, muted: false), seconds: 60)
            try await drawPanel("volume in the header")
        }

        @Test func theTimer() async throws {
            defer { cleanUp() }
            fill()
            model.showingTimer = true
            try await drawPanel("timer, choosing")
            timer.start(minutes: 25)
            try await drawPanel("timer, running")
            timer.pause()
            try await drawPanel("timer, paused")
            timer.startPomodoro()
            try await drawPanel("timer, Pomodoro")
            timer.pause()
        }

        @Test func theAgents() async throws {
            defer { cleanUp() }
            fill()
            sessions.showDemo()
            model.showingAgents = true
            try await drawPanel("agents, sessions")
            try await drawPanel("agents, sessions, less motion", reduceMotion: true)
            agents.showDemo(several: true)
            model.choosingAgent = true
            try await drawPanel("agents, choosing one")
            agents.showDemo(done: true)
            try await drawPanel("agents, one that's done")
        }

        /// In place of the calendar when that's off. Nothing else runs between turning it off
        /// and on again, as the setting is shared.
        @Test func theClock() throws {
            defer { cleanUp() }
            let shows = settings.calendarEnabled
            defer { settings.calendarEnabled = shows }
            settings.calendarEnabled = false
            model.state = .open
            try look(at: Self.host(notch, Self.panel), "panel, clock")
        }

        // MARK: Converting and asking

        private func picture(_ name: String) throws -> URL {
            let url = folder.appending(path: name)
            try writePNG(url)
            return url
        }

        @Test func converting() async throws {
            defer { cleanUp() }
            fill()
            let one = try picture("Harbour.png"), two = try picture("Boats.png")
            convert.panelOpened()
            convert.hover([one])
            try await drawPanel("converter, a file over it")
            convert.stage([one])
            try await drawPanel("converter, one file")
            convert.stage([two])
            try await drawPanel("converter, two files")
            try await drawPanel("converter, two files, less motion", reduceMotion: true)
            convert.convert(to: .jpeg)
            try await drawPanel("converter, working")
            await convert.job?.value
            #expect(convert.results.count == 2)
            try await drawPanel("converter, finished")
        }

        /// What was undone or stopped couldn't go to the Bin: beside a newer result, beside held
        /// files, and by itself.
        @Test func aBinThatRefusedLate() async throws {
            defer { cleanUp() }
            fill()
            binRefuses.withLock { $0 = true }
            convert.panelOpened()
            convert.stage([try picture("Harbour.png")])
            convert.convert(to: .jpeg)
            await convert.job?.value
            convert.undo()
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(try await eventually { convert.leftover != nil })
            #expect(convert.phase == .finished)
            try await drawPanel("converter, finished, one left from before")
            convert.undo()
            convert.dismiss()
            convert.stage([try picture("Boats.png")])
            #expect(try await eventually { convert.leftover != nil })
            try await drawPanel("converter, one file, one left from before")
            convert.convert(to: .jpeg)
            await convert.job?.value
            convert.undo()
            convert.dismiss()
            #expect(try await eventually { convert.phase != .idle })
            try await drawPanel("converter, one left from before")
        }

        @Test func whatCantBeConverted() async throws {
            defer { cleanUp() }
            fill()
            let file = folder.appending(path: "Notes.xyz")
            try Data("x".utf8).write(to: file)
            convert.stage([file])
            #expect(convert.phase != .idle && convert.phase != .choosing)
            try await drawPanel("converter, refused")
        }

        @Test func asking() async throws {
            defer { cleanUp() }
            fill()
            let file = folder.appending(path: "Letter.txt")
            try Data("The hall is booked for Friday.\nDoors open at seven.".utf8).write(to: file)
            ask.panelOpened()
            convert.stage([file])
            #expect(ask.isOffered)
            try await drawPanel("ask, offered")
            ask.open()
            try await drawPanel("ask, the box")
            ask.summarise()
            try await drawPanel("ask, working")
            let done = try await eventually { !ask.isWorking }
            #expect(done)
            if case .summary = ask.phase {} else { Issue.record("no summary: \(ask.phase)") }
            try await drawPanel("ask, a summary")
        }

        @Test func pickingPages() async throws {
            defer { cleanUp() }
            fill()
            let file = folder.appending(path: "Minutes.pdf")
            #expect(try SomePagesTests.document(12).write(to: file))
            convert.panelOpened()
            convert.stage([file])
            #expect(convert.canPickPages)
            try await drawPanel("converter, a PDF")
            convert.pickPages()
            await convert.picker.counting?.value
            try await drawPanel("pages, the box")
            // Each time the box appears, it looks whether the file has changed since: until then nothing counts.
            await convert.picker.check?.value
            convert.picker.typed = "2, 4-6"
            #expect(convert.picker.selection?.pages == [2, 4, 5, 6])
            try await drawPanel("pages, some chosen")
            await convert.picker.check?.value
            convert.picker.typed = "13"
            #expect(convert.picker.message.needsLook)
            try await drawPanel("pages, one that isn't there", contrast: true)
        }

        // MARK: Clean Keyboard

        @Test func cleaningTheKeyboard() async throws {
            defer { cleanUp() }
            fill()
            let refusals: [(String, CleanKeyboardSession.Phase)] = [
                ("needs permission", .needsPermission(prompted: false)), ("asked for permission", .needsPermission(prompted: true)),
                ("refused", .refused(.secureInput)),
            ]
            for (name, refusal) in refusals {
                cleaning.refusalToGive = refusal
                cleaner.request()
                try await drawPanel("cleaning, \(name)")
                cleaner.dismiss()
            }
            cleaning.refusalToGive = nil
            cleaner.request()
            #expect(cleaner.phase.isRunning)
            try await drawPanel("cleaning, about to")
            try await draw("cleaning, over the screen", CleaningOverlayView().environment(cleaner),
                           CGSize(width: 900, height: 600), parts: 5)
            cleaning.advance(6)
            if case .cleaning = cleaner.phase {} else { Issue.record("not cleaning: \(cleaner.phase)") }
            try await drawPanel("cleaning, on")
            cleaner.interrupt()
            cleaner.dismiss()
        }

        // MARK: The closed notch

        @Test func whatTheClosedNotchShows() async throws {
            defer { cleanUp() }
            fill()
            battery.showDemo()
            timer.startPomodoro()
            let waiting = AgentAlert([AgentWait(agent: .claude, cwd: "/tmp/my-app", at: 0)], areDone: false)
            let done = AgentAlert([AgentWait(agent: .codex, cwd: "/tmp/my-app", at: 0)], areDone: true)
            // "Holding" follows what's held.
            try convert.stage([picture("Harbour.png")])
            let shown: [(String, LiveActivity)] = [
                ("music", .music), ("charging", .charging(level: 84)), ("low battery", .lowBattery(level: 10)),
                ("event", .event(id: "e", title: "Design review", start: .now.addingTimeInterval(240), color: .purple)),
                ("volume", .volume(level: 0.5, muted: false)), ("muted", .volume(level: 0, muted: true)),
                ("brightness", .brightness(level: 0.8)), ("headphones", .headphones(name: "AirPods Pro", symbol: "airpodspro")),
                ("Pomodoro", .timer), ("timer done", .timerDone), ("converting", .converting(progress: 0.4)),
                ("converted", .converted(count: 3, total: 4)), ("converted, look", .converted(count: 1, total: 1, needsLook: true)),
                ("holding", .holding(count: 1)), ("agent waiting", .agent(try #require(waiting))),
                ("agent done", .agent(try #require(done))), ("keep awake off", .awakeEnded),
            ]
            for (place, geometry) in Self.geometries {
                model.geometry = geometry
                // A wider notch only moves the same things apart.
                for (name, activity) in place == "wide notch" && !everyCase ? Array(shown.prefix(4)) : shown {
                    model.flash(activity, seconds: 60)
                    #expect(model.activity == activity)
                    try await draw("closed, \(name), \(place)", notch, Self.closed, parts: 2)
                }
                model.state = .arming
                try await draw("arming, \(place)", notch, Self.closed, parts: 2)
                model.state = .closed
            }
        }

        /// On a screen without a notch: at rest, and as a file is dragged towards it.
        @Test func theLip() async throws {
            defer { cleanUp() }
            model.geometry = Self.drawn
            #expect(model.isLip)
            try await draw("lip", notch, CGSize(width: 200, height: 60), parts: 1)
            for pull in [DragPull.far, .near, .over] {
                model.pull = pull
                try await draw("lip, file \(pull)", notch, CGSize(width: 200, height: 60), parts: 2)
            }
        }

        // MARK: The windows

        @Test func theSettings() async throws {
            defer { cleanUp() }
            fill()
            // Not turned on, so it asks for nothing and catches no keys.
            let mediaKeys = MediaKeyController()
            let blocked = BlockedPlayers { [.spotify] }
            await blocked.look().value
            for contrast in [false, true] {
                try await draw("settings\(contrast ? ", more contrast" : "")",
                               SettingsView(settings: settings, calendar: calendar, mediaKeys: mediaKeys, updates: updates,
                                            agents: agents, blocked: blocked),
                               CGSize(width: SettingsView.width, height: SettingsView.height), contrast: contrast)
            }
        }

        @Test func theWelcome() async throws {
            defer { cleanUp() }
            let login = WelcomePermissions.LoginItem(isOn: { false }, register: { Issue.record("registered") }, unregister: {})
            for page in 0...1 {
                for reduceMotion in [false, true] {
                    try await draw("welcome, page \(page)\(reduceMotion ? ", less motion" : "")",
                                   WelcomeView(settings: settings, calendar: calendar, mediaKeys: MediaKeyController(),
                                               permissions: WelcomePermissions(firstRun: true, loginItem: login),
                                               onFinish: {}, startPage: page),
                                   WelcomeView.size, reduceMotion: reduceMotion)
                }
            }
        }
    }
}
