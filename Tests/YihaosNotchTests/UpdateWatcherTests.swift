import Foundation
import Testing
@testable import YihaosNotch

/// When the previous version goes back, and when it mustn't. Nothing is opened or exchanged:
/// what runs, what macOS says and the time are made up.
@MainActor
struct UpdateWatcherTests {
    private static let old = ProgramFile(inode: 1), new = ProgramFile(inode: 2)

    @MainActor
    private final class Mac {
        let folder = OwnFolder("UpdateWatcherTests")
        lazy var records = UpdateRecords(folder: folder.url)
        var attempt = UpdateAttempt(old: .init(version: "1.0", build: 1, program: old),
                                    new: .init(version: "2.0", build: 2, program: new),
                                    app: "/A/App.app", folder: "/T", previous: "/T/App.app", phase: .placed)
        /// Which program is where.
        var programs: [String: ProgramFile] = ["/A/App.app": UpdateWatcherTests.new, "/T/App.app": UpdateWatcherTests.old]

        var time: Double = 0
        /// When the old copy quits.
        var oldQuits: Double = 0
        /// Seconds after opening until macOS answers; nil: never.
        var answersAfter: Double? = 0.1
        var refuses = false, hasPID = true, isTerminated = false
        /// When, after it was opened, the new version runs.
        var runs: ClosedRange<Double>? = 0.2...9_999
        /// What it reports, and when after opening.
        var reports: [(after: Double, UpdateReport.Outcome)] = []
        var othersRun = false
        var putBackFails = false, keepingFails = false
        /// Anything else that happens, by time after opening.
        var happens: [(after: Double, @MainActor (Mac) -> Void)] = []

        var opened: [String] = []
        var notes: [UpdateNotice] = []
        var putBacks = 0, deletions = 0
        var phaseWhenPutBack: UpdateAttempt.Phase?
        private var openedAt: Double?
        private var pending: [(at: Double, @MainActor () -> Void)] = []

        private func tick() {
            if let openedAt {
                let since = time - openedAt
                for (index, report) in reports.enumerated().reversed() where report.after <= since {
                    try? records.write(UpdateReport(attempt: attempt.id, outcome: report.1))
                    reports.remove(at: index)
                }
                for (index, event) in happens.enumerated().reversed() where event.after <= since {
                    happens.remove(at: index)
                    event.1(self)
                }
            }
            for (index, one) in pending.enumerated().reversed() where one.at <= time {
                pending.remove(at: index)
                one.1()
            }
        }

        func watch() async -> UpdateWatcher.Ending {
            try? records.write(attempt)
            let world = UpdateWatcher.World(
                oldIsRunning: { self.time < self.oldQuits },
                open: { app, done in
                    self.opened.append(app.path)
                    // Only the first is the new version's.
                    if self.openedAt == nil {
                        self.openedAt = self.time
                        guard let after = self.answersAfter else { return }
                        self.pending.append((self.time + after, {
                            done(self.refuses ? .refused : .opened(hasPID: self.hasPID, isTerminated: { self.isTerminated }))
                        }))
                    } else {
                        done(.opened(hasPID: true, isTerminated: { false }))
                    }
                },
                isRunning: { _ in
                    guard let at = self.openedAt, let runs = self.runs else { return false }
                    return runs.contains(self.time - at)
                },
                othersRun: { self.othersRun },
                program: { self.programs[$0.path] },
                putBack: { attempt in
                    self.putBacks += 1
                    self.phaseWhenPutBack = self.records.attempt?.phase
                    if self.putBackFails { throw UpdateInstaller.Failure.appManagement }
                    (self.programs[attempt.app], self.programs[attempt.previous]) = (self.programs[attempt.previous], self.programs[attempt.app])
                },
                keepForGood: { _ in
                    if self.keepingFails { throw UpdateInstaller.Failure.swap }
                    return URL(fileURLWithPath: "/Lasting/App.app")
                },
                deleteKept: { _ in self.deletions += 1 },
                note: { self.notes.append($0) },
                now: { self.time },
                pause: {
                    self.time += $0
                    self.tick()
                    await Task.yield()
                })
            return await UpdateWatcher(attempt, records: records, world: world).run()
        }

        /// The new version is still in place, and nobody was told otherwise.
        var leftAlone: Bool {
            putBacks == 0 && notes.isEmpty && opened == ["/A/App.app"] && programs["/A/App.app"] == UpdateWatcherTests.new
        }
    }

    private static let failed = UpdateNotice(failed: AppVersion("2.0")!)

    // MARK: It starts

    @Test func aStartThatIsReportedEndsIt() async {
        let mac = Mac()
        mac.reports = [(10.5, .started)]
        #expect(await mac.watch() == .accepted)
        #expect(mac.leftAlone)
        #expect(mac.deletions == 1)
        #expect(mac.records.attempt == nil)
        #expect(mac.time < 12)
    }

    /// The report was made just before it ended: a later crash isn't the update's start.
    @Test func aReportFoundAfterItHasGoneCounts() async {
        let mac = Mac()
        mac.runs = 0.2...10
        mac.reports = [(12, .started)]
        #expect(await mac.watch() == .accepted)
        #expect(mac.leftAlone)
    }

    // MARK: It doesn't

    /// Gone at once (macOS names no process, but says it has ended), a moment later, or before
    /// macOS answers; refused; and force-quit after a hang.
    @Test(arguments: ["at once", "after a second", "before the answer", "refused", "after a hang"])
    func theOldVersionGoesBack(_ how: String) async {
        let mac = Mac()
        switch how {
        case "at once": (mac.runs, mac.hasPID, mac.isTerminated) = (nil, false, true)
        case "after a second": mac.runs = 0.2...1.2
        case "before the answer": (mac.runs, mac.answersAfter) = (0.2...1.2, nil)
        case "refused": (mac.runs, mac.refuses) = (nil, true)
        default: mac.runs = 0.2...400
        }
        #expect(await mac.watch() == .restored)
        #expect(mac.putBacks == 1)
        #expect(mac.phaseWhenPutBack == .restoring)
        #expect(mac.programs["/A/App.app"] == Self.old)
        #expect(mac.notes == [Self.failed])
        // Once each, and the one that's back isn't watched.
        #expect(mac.opened == ["/A/App.app", "/A/App.app"])
        #expect(mac.records.attempt == nil)
        #expect(mac.deletions == 1)
        #expect(mac.time < (how == "after a hang" ? 410 : 10))
    }

    @Test func ifItCantGoBackItRunsFromALastingPlace() async {
        let mac = Mac()
        (mac.runs, mac.putBackFails) = (0.2...1.2, true)
        #expect(await mac.watch() == .runsFrom("/Lasting/App.app"))
        #expect(mac.opened == ["/A/App.app", "/Lasting/App.app"])
        #expect(mac.notes == [UpdateNotice(failed: AppVersion("2.0")!, keptAt: "/Lasting/App.app")])
        #expect(mac.putBacks == 1)
        #expect(mac.records.attempt == nil)
    }

    /// Then what's left isn't deleted: it's the only previous version there is.
    @Test func ifItCantBeMovedEitherItIsntDeleted() async {
        let mac = Mac()
        (mac.runs, mac.putBackFails, mac.keepingFails) = (0.2...1.2, true, true)
        #expect(await mac.watch() == .runsFrom("/T/App.app"))
        #expect(mac.deletions == 0)
        #expect(mac.opened.last == "/T/App.app")
    }

    // MARK: It can't be told, or somebody meant it

    /// Time alone never puts anything back.
    @Test func aHangIsLeftAlone() async {
        let mac = Mac()
        #expect(await mac.watch() == .left(.stillWaiting))
        #expect(mac.leftAlone)
        #expect(mac.time >= UpdateWatcher.observation)
        // Kept for the next launch to tidy up.
        #expect(mac.records.attempt?.phase == .opening)
        #expect(mac.deletions == 0)
    }

    @Test func aQuitIsHonoured() async {
        let mac = Mac()
        mac.runs = 0.2...3
        mac.reports = [(3, .quit)]
        #expect(await mac.watch() == .left(.quit))
        #expect(mac.leftAlone)
    }

    /// It gave way to another copy, or whoever was asked said no: it hasn't shown that it
    /// starts, but nothing failed. A busy copy opens it later, and that start counts.
    @Test(arguments: [true, false]) func givingWayIsNoFailure(_ opensLater: Bool) async {
        let mac = Mac()
        mac.runs = 0.2...1
        mac.reports = [(1, .gaveWay)]
        if opensLater {
            mac.happens = [(200, { $0.runs = 200...9_999 }), (211, { try? $0.records.write(UpdateReport(attempt: $0.attempt.id, outcome: .started)) })]
        }
        #expect(await mac.watch() == (opensLater ? .accepted : .left(.stillWaiting)))
        #expect(mac.leftAlone)
    }

    /// One from before the restart says nothing about this start.
    @Test func anEarlierReportDoesntCount() async throws {
        for outcome in [UpdateReport.Outcome.gaveWay, .started, .quit] {
            let mac = Mac()
            mac.runs = 0.2...1
            try mac.records.write(UpdateReport(attempt: mac.attempt.id, outcome: outcome))
            #expect(await mac.watch() == .restored)
        }
        // Nor does another attempt's.
        let mac = Mac()
        mac.runs = 0.2...1
        mac.happens = [(0.5, { try? $0.records.write(UpdateReport(attempt: UUID(), outcome: .started)) })]
        #expect(await mac.watch() == .restored)
    }

    /// macOS names no process, but the app runs.
    @Test func noPIDWithALiveAppIsNoFailure() async {
        let mac = Mac()
        (mac.hasPID, mac.reports) = (false, [(10.5, .started)])
        #expect(await mac.watch() == .accepted)
        #expect(mac.leftAlone)
    }

    /// No process, and macOS doesn't say it has ended, or never answers.
    @Test(arguments: [0.1, nil]) func notKnowingChangesNothing(_ answersAfter: Double?) async {
        let mac = Mac()
        (mac.runs, mac.hasPID, mac.answersAfter) = (nil, false, answersAfter)
        #expect(await mac.watch() == .left(.unknown))
        #expect(mac.leftAlone)
    }

    /// Another copy runs, so there's a notch: nothing is exchanged under it.
    @Test func anotherLiveCopyHoldsItBack() async {
        let mac = Mac()
        (mac.runs, mac.othersRun) = (0.2...1, true)
        #expect(await mac.watch() == .left(.stillWaiting))
        #expect(mac.leftAlone)
    }

    /// A gap between two processes (it was opened again by hand) isn't its end.
    @Test func aShortGapIsntTheEnd() async {
        let mac = Mac()
        mac.runs = 0.2...2
        mac.happens = [(4, { $0.runs = 4...9_999 })]
        mac.reports = [(15, .started)]
        #expect(await mac.watch() == .accepted)
        #expect(mac.leftAlone)
    }

    // MARK: Something else came between

    /// Another copy of the same build is another file.
    @Test(arguments: ["/A/App.app", "/T/App.app"]) func aReplacedCopyIsNeverExchanged(_ place: String) async {
        let mac = Mac()
        mac.runs = 0.2...1
        mac.happens = [(0.5, { $0.programs[place] = ProgramFile(inode: 3) })]
        #expect(await mac.watch() == .left(.replaced))
        #expect(mac.putBacks == 0)
        #expect(mac.notes.isEmpty)
        #expect(mac.opened.count == 1)
    }

    @Test func oneReplacedBeforeTheRestartIsOnlyOpened() async {
        let mac = Mac()
        mac.programs["/A/App.app"] = ProgramFile(inode: 3)
        #expect(await mac.watch() == .left(.replaced))
        #expect(mac.opened == ["/A/App.app"])
        #expect(mac.putBacks == 0)
    }

    /// A second update while the first is still being looked after: the first steps back, and
    /// takes only its own leftovers along.
    @Test func aLaterUpdateTakesOver() async throws {
        let mac = Mac()
        mac.runs = 0.2...20
        var next = mac.attempt
        next.id = UUID()
        mac.happens = [(5, { try? $0.records.write(next) })]
        #expect(await mac.watch() == .left(.superseded))
        #expect(mac.leftAlone)
        #expect(mac.records.attempt == next)
        #expect(mac.deletions == 1)
    }

    /// A record that's gone or can't be read changes nothing.
    @Test func aDamagedRecordChangesNothing() async {
        let mac = Mac()
        mac.runs = 0.2...1
        mac.happens = [(0.5, { try? Data("{".utf8).write(to: $0.folder.url.appendingPathComponent("attempt.json")) })]
        #expect(await mac.watch() == .left(.superseded))
        #expect(mac.leftAlone)
        #expect(mac.deletions == 0)
    }

    /// Nothing is opened, nor any time counted, before the old copy has quit.
    @Test func itWaitsForTheOldCopy() async {
        let mac = Mac()
        (mac.oldQuits, mac.reports) = (300, [(10.5, .started)])
        #expect(await mac.watch() == .accepted)
        #expect(mac.time > 310)

        let stuck = Mac()
        stuck.oldQuits = .infinity
        #expect(await stuck.watch() == .left(.oldStayed))
        #expect(stuck.opened.isEmpty)
    }
}

/// The new version's side, and what the next launch finds.
@MainActor
struct UpdateArrivalTests {
    /// Two small "apps" on the disk, and a record of one having replaced the other.
    @MainActor
    private final class Disk {
        let folder = OwnFolder("UpdateArrivalTests")
        let app: URL, kept: URL, lasting: URL
        let records: UpdateRecords
        let name = "UpdateArrivalTests-\(UUID().uuidString)"
        lazy var defaults = UserDefaults(suiteName: name)!
        deinit { UserDefaults.standard.removePersistentDomain(forName: name) }

        init() throws {
            app = folder.url.appendingPathComponent("Applications/App.app")
            kept = folder.url.appendingPathComponent("kept")
            lasting = folder.url.appendingPathComponent("lasting")
            records = UpdateRecords(folder: folder.url.appendingPathComponent("records"))
            try Self.make(app, build: 1)
            try Self.make(kept.appendingPathComponent("App.app"), build: 2)
        }

        static func make(_ app: URL, build: Int) throws {
            let programs = app.appendingPathComponent("Contents/MacOS")
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            try Data("\(build)".utf8).write(to: programs.appendingPathComponent("App"))
            let info: [String: Any] = ["CFBundleExecutable": "App", "CFBundleVersion": "\(build)", "CFBundleShortVersionString": "\(build).0"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
        }

        func place(_ moves: UpdateInstaller.Moves = .live) throws -> UpdateAttempt {
            try UpdateInstaller.place(kept.appendingPathComponent("App.app"), at: app, in: kept, records: records, moves: moves,
                                      lasting: lasting)
        }

        func begin(isWatched: Bool = false) -> UpdateArrival? {
            UpdateArrival.begin(records: records, app: app, defaults: defaults) { _ in isWatched }
        }

        var build: Int? { SingleInstance.build(at: app) }
        var notice: UpdateNotice? { UpdateNotice.take(from: defaults, current: AppVersion("1.0")) }
    }

    private static func renames(failing: Set<Int> = []) -> UpdateInstaller.Moves {
        var count = 0
        return UpdateInstaller.Moves(exchange: { _, _ in throw UpdateInstaller.Moves.Unsupported() }, rename: { a, b in
            count += 1
            if failing.contains(count) { throw UpdateInstaller.Failure.swap }
            try FileManager.default.moveItem(at: a, to: b)
        })
    }

    /// Either way of putting it in place, the record says where the previous version really is,
    /// and it can go back the same way.
    @Test(arguments: [true, false]) func theRecordKnowsWhereThePreviousVersionIs(_ exchanges: Bool) throws {
        let disk = try Disk()
        let moves = exchanges ? UpdateInstaller.Moves.live : Self.renames()
        let attempt = try disk.place(moves)
        #expect(disk.build == 2)
        #expect(attempt.isIntact)
        #expect(SingleInstance.build(at: attempt.previousURL) == 1)
        #expect(disk.records.attempt == attempt)
        #expect(attempt.phase == .placed)

        _ = try UpdateInstaller.putInPlace(attempt.previousURL, at: disk.app, backup: disk.kept.appendingPathComponent("failed"), moves: moves)
        #expect(disk.build == 1)
        #expect(ProgramFile(of: disk.app) == attempt.old.program)
        attempt.deleteKept()
        #expect(!FileManager.default.fileExists(atPath: disk.kept.path))
        #expect(disk.build == 1)
    }

    @Test func aFailedExchangeLeavesNoRecord() throws {
        let disk = try Disk()
        #expect(throws: UpdateInstaller.Failure.swap) { try disk.place(Self.renames(failing: [2])) }
        #expect(disk.build == 1)
        #expect(disk.records.attempt == nil)
    }

    /// Neither fits any more: the previous version ends up where it stays, and is named.
    @Test func aStrandedVersionIsKeptForGood() throws {
        let disk = try Disk()
        let place = disk.lasting.appendingPathComponent(UpdateInstaller.appName)
        // One from an earlier time makes way.
        try Disk.make(place, build: 0)
        #expect(throws: UpdateInstaller.Failure.stranded(place.path)) { try disk.place(Self.renames(failing: [2, 3])) }
        #expect(SingleInstance.build(at: place) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.lasting.path) == [UpdateInstaller.appName])
        // From there it says to be put in Applications, rather than update itself.
        #expect(UpdateInstaller.obstacle(UpdateWatcher.lastingFolder.appendingPathComponent(UpdateInstaller.appName)) == .notInstalled)
    }

    /// The one from an earlier time can't be removed: this one is kept beside it, and named.
    @Test func aStrandedVersionIsKeptBesideOneThatStays() throws {
        let disk = try Disk()
        let earlier = disk.lasting.appendingPathComponent(UpdateInstaller.appName)
        try Disk.make(earlier, build: 0)
        #expect(chflags(earlier.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(earlier.path, 0) }
        let error = #expect(throws: UpdateInstaller.Failure.self) { try disk.place(Self.renames(failing: [2, 3])) }
        guard case .stranded(let path) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(path != earlier.path && path.hasSuffix(".app"))
        #expect(SingleInstance.build(at: URL(fileURLWithPath: path)) == 1)
    }

    /// It can't be moved there either: it stays where it is, and that's what is said.
    @Test func aStrandedVersionThatCantBeMovedStays() throws {
        let disk = try Disk()
        try Data().write(to: disk.lasting)
        let old = disk.kept.appendingPathComponent("old/App.app")
        #expect(throws: UpdateInstaller.Failure.stranded(old.path)) { try disk.place(Self.renames(failing: [2, 3])) }
        #expect(SingleInstance.build(at: old) == 1)
    }

    /// A previous version kept for good isn't needed once an update has started.
    @Test func aStartedUpdateNeedsNoOtherVersion() async throws {
        let disk = try Disk()
        _ = try disk.place()
        try Disk.make(disk.lasting.appendingPathComponent(UpdateInstaller.appName), build: 1)
        try #require(disk.begin()).didLaunch(proof: .milliseconds(1), grace: .milliseconds(1), lasting: disk.lasting) { _ in false }
        #expect(try await eventually { !FileManager.default.fileExists(atPath: disk.lasting.path) })
    }

    /// Only a folder that says it belongs to the attempt is deleted.
    @Test func aRecordAloneDeletesNothing() throws {
        let disk = try Disk()
        var attempt = try disk.place()
        attempt.id = UUID()
        attempt.deleteKept()
        #expect(attempt.isIntact)
    }

    @Test func theNewVersionReportsThatItStarted() async throws {
        let disk = try Disk()
        let attempt = try disk.place()
        let arrival = try #require(disk.begin(isWatched: true))
        #expect(disk.records.report(on: attempt) == nil)
        arrival.didLaunch(proof: .milliseconds(20), grace: .milliseconds(1), lasting: disk.lasting) { _ in true }
        #expect(try await eventually { disk.records.report(on: attempt) == .started })
        // Quitting later is no news.
        arrival.willQuit()
        #expect(disk.records.report(on: attempt) == .started)
        // Tidying up is the watcher's.
        #expect(disk.records.attempt == attempt)
        #expect(attempt.isIntact)
    }

    @Test func withoutAWatcherItTidiesUpItself() async throws {
        let disk = try Disk()
        let attempt = try disk.place()
        try #require(disk.begin()).didLaunch(proof: .milliseconds(1), grace: .milliseconds(1), lasting: disk.lasting) { _ in false }
        #expect(try await eventually { disk.records.attempt == nil })
        #expect(!attempt.isIntact)
        #expect(disk.build == 2)
    }

    @Test func quittingIsToldApartFromGivingWay() throws {
        let disk = try Disk()
        let attempt = try disk.place()
        try #require(disk.begin()).willQuit()
        #expect(disk.records.report(on: attempt) == .gaveWay)
        disk.records.clearReport()
        let arrival = try #require(disk.begin())
        arrival.didLaunch(proof: .seconds(600), lasting: disk.lasting)
        arrival.willQuit()
        #expect(disk.records.report(on: attempt) == .quit)
    }

    /// The watcher was ended between the exchange and the notice.
    @Test func anInterruptedReturnIsStillExplained() throws {
        let disk = try Disk()
        var attempt = try disk.place()
        attempt.phase = .restoring
        try disk.records.write(attempt)
        _ = try UpdateInstaller.putInPlace(attempt.previousURL, at: disk.app, backup: disk.kept)
        // While it's still at work, it's left to that.
        #expect(disk.begin(isWatched: true) == nil)
        #expect(disk.records.attempt == attempt)

        #expect(disk.begin() == nil)
        #expect(disk.notice == UpdateNotice(failed: AppVersion("2.0")!))
        #expect(disk.notice == nil)
        #expect(disk.records.attempt == nil)
        #expect(!FileManager.default.fileExists(atPath: disk.kept.path))
        #expect(disk.build == 1)
    }

    /// Another copy than the one installed, of whatever build: the leftovers go, nothing is said.
    @Test func aCopyPutThereByHandHasNothingToAnswerFor() throws {
        let disk = try Disk()
        _ = try disk.place()
        try FileManager.default.removeItem(at: disk.app)
        try Disk.make(disk.app, build: 2)
        #expect(disk.begin() == nil)
        #expect(disk.records.attempt == nil)
        #expect(disk.notice == nil)
        #expect(disk.build == 2)
    }

    /// One that runs from elsewhere leaves it all alone.
    @Test func aCopyElsewhereLeavesItAlone() throws {
        let disk = try Disk()
        let attempt = try disk.place()
        #expect(UpdateArrival.begin(records: disk.records, app: URL(fileURLWithPath: "/Elsewhere/App.app"), defaults: disk.defaults) == nil)
        #expect(disk.records.attempt == attempt)
        #expect(attempt.isIntact)
    }

    @Test func aNoticeIsForAnEarlierVersionOnly() throws {
        let disk = try Disk()
        UpdateNotice(failed: AppVersion("2.0")!).save(in: disk.defaults)
        #expect(UpdateNotice.take(from: disk.defaults, current: AppVersion("2.0")) == nil)
        #expect(disk.notice == nil)
    }

    /// What the kernel says runs: this test does, a made-up app doesn't.
    @Test func knowsWhatRuns() throws {
        let disk = try Disk()
        #expect(!UpdateWatcher.isRunning(disk.app))
        #expect(!UpdateWatcher.isRunning(URL(fileURLWithPath: "/nowhere/App.app")))
        // An app of our own making, whose program is a copy of `sleep`.
        let program = disk.app.appendingPathComponent("Contents/MacOS/App")
        try FileManager.default.removeItem(at: program)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: program)
        let process = Process()
        process.executableURL = program
        process.arguments = ["600"]
        try process.run()
        #expect(UpdateWatcher.isRunning(disk.app))
        process.terminate()
        process.waitUntilExit()
        #expect(!UpdateWatcher.isRunning(disk.app))
    }
}
