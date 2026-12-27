import Foundation
import Testing
@testable import YihaosNotch

/// What counts as a newer version, and which releases are offered at all.
struct AppVersionTests {
    @Test(arguments: [("1.5.3", "1.6.0"), ("1.9", "1.10"), ("v1.5.3", "1.5.4"), ("1.5", "1.5.1"), ("0.9.9", "1.0")])
    func ordering(_ older: String, _ newer: String) throws {
        #expect(try #require(AppVersion(older)) < #require(AppVersion(newer)))
        #expect(try !(#require(AppVersion(newer)) < #require(AppVersion(older))))
    }

    @Test func trailingZerosAreEqual() throws {
        #expect(try #require(AppVersion("1.5")) == #require(AppVersion("1.5.0")))
    }

    @Test(arguments: ["", "v", "1.6.0-beta", "1..2", "1.2.3.4.5", "-1.0", "latest"])
    func rejects(_ text: String) {
        #expect(AppVersion(text) == nil)
    }
}

struct ReleaseTests {
    private static let digest = String(repeating: "ab", count: 32)

    private static func payload(tag: String = "v1.6.0", draft: Bool = false, prerelease: Bool = false,
                                asset: String = "YihaosNotch.dmg",
                                url: String = "https://github.com/liuy7713/YihaosNotch/releases/download/v1.6.0/YihaosNotch.dmg",
                                digest: String? = "sha256:" + digest) -> Data {
        var assetJSON: [String: Any] = ["name": asset, "browser_download_url": url]
        if let digest { assetJSON["digest"] = digest }
        let json: [String: Any] = ["tag_name": tag, "draft": draft, "prerelease": prerelease,
                                   "body": "What's new", "assets": [assetJSON]]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    @Test func parsesTheLatestRelease() throws {
        let release = try #require(Release.parse(Self.payload()))
        #expect(release.version == AppVersion("1.6.0"))
        #expect(release.sha256 == Self.digest)
        #expect(release.notes == "What's new")
    }

    @Test func skipsDraftsAndPrereleases() {
        #expect(Release.parse(Self.payload(draft: true)) == nil)
        #expect(Release.parse(Self.payload(prerelease: true)) == nil)
        #expect(Release.parse(Self.payload(tag: "v1.6.0-beta")) == nil)
    }

    @Test func needsTheImageAndItsDigest() {
        #expect(Release.parse(Self.payload(asset: "Other.dmg")) == nil)
        #expect(Release.parse(Self.payload(digest: nil)) == nil)
        #expect(Release.parse(Self.payload(digest: "md5:abc")) == nil)
        #expect(Release.parse(Self.payload(digest: "sha256:xyz")) == nil)
    }

    @Test(arguments: [
        "http://github.com/liuy7713/YihaosNotch/releases/download/v1.6.0/YihaosNotch.dmg",
        "https://example.com/liuy7713/YihaosNotch/releases/download/v1.6.0/YihaosNotch.dmg",
        "https://github.com/someone/YihaosNotch/releases/download/v1.6.0/YihaosNotch.dmg",
        "https://github.com.evil.com/liuy7713/YihaosNotch/releases/download/v1.6.0/YihaosNotch.dmg",
    ])
    func refusesDownloadsFromElsewhere(_ url: String) {
        #expect(Release.parse(Self.payload(url: url)) == nil)
    }

    /// Only a development feed (`--update-feed`) takes a download from elsewhere.
    @Test func testFeedsMayServeTheImageLocally() {
        let local = Self.payload(url: "http://127.0.0.1:8765/YihaosNotch.dmg")
        #expect(Release.parse(local) == nil)
        #expect(Release.parse(local, anyDownload: true) != nil)
    }
}

/// Putting the new version in place never leaves the app missing: an exchange
/// changes both or neither, and the fallback keeps the old copy until it's back.
struct UpdateSwapTests {
    /// Disposable "bundles": folders holding a file that says which version they are.
    private final class Fixture {
        let root: URL
        let target: URL
        let new: URL
        let backup: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("UpdateSwapTests-\(UUID().uuidString)")
            target = root.appendingPathComponent("Applications/App.app")
            new = root.appendingPathComponent("staging/new/App.app")
            backup = root.appendingPathComponent("staging/old")
            try Self.bundle(at: target, version: "old")
            try Self.bundle(at: new, version: "new")
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        static func bundle(at url: URL, version: String) throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try version.write(to: url.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        }

        func version(at url: URL) -> String? {
            try? String(contentsOf: url.appendingPathComponent("version"), encoding: .utf8)
        }
    }

    /// Moves without exchange, failing the renames whose (1-based) numbers are given.
    private static func moves(failingRenames failing: Set<Int>) -> UpdateInstaller.Moves {
        var count = 0
        return UpdateInstaller.Moves(
            exchange: { _, _ in throw UpdateInstaller.Moves.Unsupported() },
            rename: { source, destination in
                count += 1
                if failing.contains(count) { throw UpdateInstaller.Failure.swap }
                try FileManager.default.moveItem(at: source, to: destination)
            })
    }

    @Test func exchangesInOneStep() throws {
        let fixture = try Fixture()
        try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup)
        #expect(fixture.version(at: fixture.target) == "new")
        #expect(fixture.version(at: fixture.new) == "old")
    }

    @Test func aFailedExchangeChangesNothing() throws {
        let fixture = try Fixture()
        let moves = UpdateInstaller.Moves(exchange: { _, _ in throw UpdateInstaller.Failure.appManagement },
                                          rename: { _, _ in Issue.record("no fallback after a real failure") })
        #expect(throws: UpdateInstaller.Failure.appManagement) {
            try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup, moves: moves)
        }
        #expect(fixture.version(at: fixture.target) == "old")
    }

    @Test func fallsBackToMovingWhenTheVolumeCantExchange() throws {
        let fixture = try Fixture()
        try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                       moves: Self.moves(failingRenames: []))
        #expect(fixture.version(at: fixture.target) == "new")
    }

    @Test func movingAsideFailsBeforeAnythingChanges() throws {
        let fixture = try Fixture()
        #expect(throws: UpdateInstaller.Failure.swap) {
            try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                           moves: Self.moves(failingRenames: [1]))
        }
        #expect(fixture.version(at: fixture.target) == "old")
    }

    @Test func theOldVersionGoesBackWhenTheNewOneCantMoveIn() throws {
        let fixture = try Fixture()
        #expect(throws: UpdateInstaller.Failure.swap) {
            try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                           moves: Self.moves(failingRenames: [2]))
        }
        #expect(fixture.version(at: fixture.target) == "old")
    }

    /// The case that used to delete the old app with the staging folder.
    @Test func aFailedRestoreKeepsTheOldVersionAndSaysWhere() throws {
        let fixture = try Fixture()
        let aside = fixture.backup.appendingPathComponent("App.app")
        #expect(throws: UpdateInstaller.Failure.stranded(aside.path)) {
            try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                           moves: Self.moves(failingRenames: [2, 3]))
        }
        #expect(fixture.version(at: aside) == "old")
        #expect(UpdateInstaller.Failure.stranded(aside.path).description.contains(aside.path))
    }
}

/// The download's size limit holds while it arrives, not after it's on disk.
struct UpdateDownloadTests {
    private static func destination() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("UpdateDownloadTests-\(UUID().uuidString).dmg")
    }

    /// A fake response body: `count` bytes, then optionally a dropped connection.
    /// `sent` counts what was actually read.
    private final class Body: @unchecked Sendable {
        var sent = 0
        private var remaining = 0
        func stream(_ count: Int, thenFail: Bool = false) -> AsyncThrowingStream<UInt8, Error> {
            remaining = count
            return AsyncThrowingStream {
                if self.remaining == 0 {
                    if thenFail { throw URLError(.networkConnectionLost) }
                    return nil
                }
                self.remaining -= 1
                self.sent += 1
                return 7
            }
        }
    }

    @Test func savesADownloadWithinTheLimit() async throws {
        let file = Self.destination()
        defer { try? FileManager.default.removeItem(at: file) }
        let size = try await UpdateInstaller.save(Body().stream(70_000), expectedLength: 70_000, to: file, limit: 100_000)
        #expect(size == 70_000)
        #expect(try Data(contentsOf: file).count == 70_000)
    }

    @Test func refusesAnAnnouncedOversizeDownloadWithoutReading() async {
        let body = Body()
        await #expect(throws: UpdateInstaller.Failure.download) {
            try await UpdateInstaller.save(body.stream(10), expectedLength: 2_000, to: Self.destination(), limit: 1_000)
        }
        #expect(body.sent == 0)
    }

    /// No length given: it stops one byte past the limit.
    @Test func stopsAnUnannouncedOversizeDownloadAsItArrives() async {
        let body = Body()
        let file = Self.destination()
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: UpdateInstaller.Failure.download) {
            try await UpdateInstaller.save(body.stream(1_000_000), expectedLength: -1, to: file, limit: 1_000)
        }
        #expect(body.sent == 1_001)
    }

    @Test func anInterruptedDownloadFails() async {
        let file = Self.destination()
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: URLError.self) {
            try await UpdateInstaller.save(Body().stream(500, thenFail: true), expectedLength: 1_000, to: file, limit: 1_000)
        }
    }

    @Test func anEmptyDownloadFails() async {
        let file = Self.destination()
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: UpdateInstaller.Failure.download) {
            try await UpdateInstaller.save(Body().stream(0), expectedLength: -1, to: file, limit: 1_000)
        }
    }
}

/// An update and a conversion, in either order: the restart waits for the
/// conversion, and a restart that can't be started is offered again in Settings.
@MainActor
struct UpdateRestartTests {
    private static let release = Release(version: AppVersion("99.0")!, notes: "", download: URL(string: "https://github.com/x.dmg")!,
                                         sha256: String(repeating: "ab", count: 32))

    /// A fake installer that finishes when told to, and a fake relauncher.
    @MainActor
    private final class Fakes {
        var converting = false
        /// A newer version dragged over this copy.
        var onDisk: AppVersion?
        var relaunches = 0
        var relaunchWorks = true
        /// A check's request, answered when the test says.
        private var answer: CheckedContinuation<(Data, URLResponse)?, Never>?
        private var installed: CheckedContinuation<Void, Never>?
        private var installStarted = false

        func service() -> UpdateService {
            let service = UpdateService(
                installing: UpdateService.Installing(
                    canReplace: { true },
                    install: { _ in
                        self.installStarted = true
                        await withCheckedContinuation { self.installed = $0 }
                    },
                    relaunch: {
                        self.relaunches += 1
                        return self.relaunchWorks
                    },
                    recheck: .milliseconds(5),
                    replacedOnDisk: { self.onDisk }),
                offering: UpdateRestartTests.release,
                fetch: { _ in
                    guard let reply = await withCheckedContinuation({ self.answer = $0 }) else {
                        throw URLError(.notConnectedToInternet)
                    }
                    return reply
                })
            service.holdsRestart = { self.converting }
            return service
        }

        /// Answers the pending check with a newer release, or fails it.
        func answerCheck(succeeding: Bool) async {
            while answer == nil { await Task.yield() }
            var reply: (Data, URLResponse)?
            if succeeding {
                let url = URL(string: "https://api.github.com/repos/liuy7713/YihaosNotch/releases/latest")!
                let json: [String: Any] = [
                    "tag_name": "v99.2", "draft": false, "prerelease": false, "body": "",
                    "assets": [["name": "YihaosNotch.dmg",
                                "browser_download_url": "https://github.com/liuy7713/YihaosNotch/releases/download/v99.2/YihaosNotch.dmg",
                                "digest": "sha256:" + String(repeating: "ab", count: 32)]],
                ]
                reply = (try! JSONSerialization.data(withJSONObject: json),
                         HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            answer?.resume(returning: reply)
            answer = nil
        }

        func finishInstalling() async {
            while installed == nil { await Task.yield() }
            installed?.resume()
            installed = nil
        }
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        _ = try? await eventually(condition)
    }

    @Test func restartsStraightAwayWhenNothingIsRunning() async {
        let fakes = Fakes()
        let updates = fakes.service()
        updates.install()
        await fakes.finishInstalling()
        await updates.installTask?.value
        #expect(fakes.relaunches == 1)
    }

    /// Update clicked while a conversion runs.
    @Test func waitsForAConversionThatWasAlreadyRunning() async {
        let fakes = Fakes()
        fakes.converting = true
        let updates = fakes.service()
        updates.install()
        await fakes.finishInstalling()
        await Self.waitUntil { updates.state == .waitingToRestart(Self.release.version) }
        #expect(updates.state == .waitingToRestart(Self.release.version))
        #expect(fakes.relaunches == 0)

        fakes.converting = false
        await updates.installTask?.value
        #expect(fakes.relaunches == 1)
    }

    /// Files dropped while the update downloads.
    @Test func waitsForAConversionStartedDuringTheDownload() async {
        let fakes = Fakes()
        let updates = fakes.service()
        updates.install()
        fakes.converting = true
        await fakes.finishInstalling()
        await Self.waitUntil { updates.state == .waitingToRestart(Self.release.version) }
        #expect(fakes.relaunches == 0)
        fakes.converting = false
        await updates.installTask?.value
        #expect(fakes.relaunches == 1)
    }

    /// Opened again from Finder while an installed update waits for a conversion: it
    /// still waits, then restarts once.
    @Test func reopeningDoesntCutAHeldRestartShort() async {
        let fakes = Fakes()
        fakes.converting = true
        let updates = fakes.service()
        updates.install()
        await fakes.finishInstalling()
        await Self.waitUntil { updates.state == .waitingToRestart(Self.release.version) }
        fakes.onDisk = Self.release.version
        #expect(!updates.reopened())
        #expect(!updates.reopened())
        #expect(fakes.relaunches == 0)

        fakes.converting = false
        await updates.installTask?.value
        #expect(fakes.relaunches == 1)
        #expect(!updates.reopened())
        #expect(fakes.relaunches == 1)
    }

    /// A newer copy dragged over the running one, then opened: the same decision.
    @Test func aDraggedOverUpdateWaitsForTheConversionToo() async {
        let fakes = Fakes()
        let updates = fakes.service()
        let newer = AppVersion("99.1")!
        fakes.onDisk = newer
        fakes.converting = true
        #expect(!updates.reopened())
        #expect(updates.state == .waitingToRestart(newer))
        #expect(updates.isUpdating)
        #expect(!updates.reopened())
        try? await Task.sleep(for: .milliseconds(30))
        #expect(fakes.relaunches == 0)

        fakes.converting = false
        await updates.installTask?.value
        #expect(fakes.relaunches == 1)
    }

    /// A background check that was under way when a dragged-over copy was opened
    /// mustn't wipe out the waiting restart, whatever GitHub answers.
    @Test(arguments: [true, false])
    func aCheckThatEndsLaterKeepsTheWaitingRestart(succeeding: Bool) async {
        let fakes = Fakes()
        let updates = fakes.service()
        let checking = Task { await updates.check(userInitiated: false) }
        await Self.waitUntil { updates.state == .checking }
        let newer = AppVersion("99.1")!
        fakes.onDisk = newer
        fakes.converting = true
        #expect(!updates.reopened())
        #expect(updates.state == .waitingToRestart(newer))

        await fakes.answerCheck(succeeding: succeeding)
        await checking.value
        #expect(updates.state == .waitingToRestart(newer))
        #expect(updates.isUpdating)
        // So a further reopen doesn't start a second wait.
        #expect(!updates.reopened())

        fakes.converting = false
        await updates.installTask?.value
        #expect(fakes.relaunches == 1)
    }

    /// Without anything happening meanwhile, a check still reports what it found.
    @Test func aCheckStillReportsWhatItFound() async {
        let fakes = Fakes()
        let updates = fakes.service()
        let checking = Task { await updates.check(userInitiated: false) }
        await fakes.answerCheck(succeeding: true)
        await checking.value
        // (The test runner has no version of its own, so anything counts as up to date.)
        #expect(updates.state == .upToDate)
        #expect(updates.lastChecked != nil)
    }

    @Test func aDraggedOverUpdateRestartsAtOnceWhenNothingRuns() {
        let fakes = Fakes()
        let updates = fakes.service()
        #expect(!updates.reopened())
        #expect(fakes.relaunches == 0)
        fakes.onDisk = AppVersion("99.1")
        #expect(updates.reopened())
        #expect(fakes.relaunches == 1)
    }

    @Test func offersARestartWhenItCantRestartByItself() async {
        let fakes = Fakes()
        fakes.relaunchWorks = false
        let updates = fakes.service()
        updates.install()
        await fakes.finishInstalling()
        await updates.installTask?.value
        #expect(updates.state == .restartFailed(Self.release.version))
        #expect(updates.isUpdating)

        // A check mustn't offer the installed version again.
        await updates.check()
        #expect(updates.state == .restartFailed(Self.release.version))

        fakes.relaunchWorks = true
        updates.restart()
        #expect(fakes.relaunches == 2)
    }
}

/// A newer copy (B) opened from another place while an older one (A) runs. B starts
/// nothing until A has gone. A hands over at once when free; busy, it says so, B quits,
/// and A opens B itself when done, once, never ended by force. A copy too old to answer
/// is only quit when the user agrees.
@MainActor
struct HandOverTests {
    private static let older: pid_t = 501
    private static let newerURL = URL(fileURLWithPath: "/Applications/Newer.app")

    @MainActor
    private final class Copies {
        var answers = true
        var newerOutranks = true
        var newerStillThere = true
        var cleaning = false
        var userAgrees = false
        var asked = 0
        var legacyQuitsWhenAsked = 0
        var quits = 0
        var legacyQuits = 0
        var forced = 0
        var opened: [URL] = []
        /// Whether the helper that opens the newer copy starts.
        var helperStarts = true
        var helperFailures = 0
        /// A copy that answered "quitting" but is slow to go: pauses before it's gone.
        var slowToQuit = 0
        var pauses = 0
        var quitDone: Bool { quits > 0 && pauses >= slowToQuit }
        var terminated: Bool { quitDone || forced > 0 || !opened.isEmpty || legacyQuits > 0 }

        lazy var a: HandOver = HandOver(
            successor: { _ in self.newerOutranks ? HandOverTests.newerURL : nil },
            stillOutranks: { _ in self.newerStillThere },
            holds: { self.cleaning },
            reply: { _, answer in self.b.heard(answer, from: HandOverTests.older) },
            quit: { self.quits += 1 },
            quitAndOpen: {
                guard self.helperStarts else {
                    self.helperFailures += 1
                    return false
                }
                self.opened.append($0)
                return true
            },
            recheck: nil)

        lazy var b: Succession = Succession(world: Succession.World(
            request: { _ in if self.answers { self.a.requested(by: 777) } },
            legacyQuit: { _ in self.legacyQuits += 1 },
            forceTerminate: { _ in self.forced += 1 },
            isTerminated: { _ in self.terminated },
            confirmLegacy: {
                self.asked += 1
                self.legacyQuitsWhenAsked = self.legacyQuits
                return self.userAgrees
            },
            // Time passes (a sleep/wake-sized jump changes nothing: no clock is read).
            pause: {
                self.pauses += 1
                self.a.tick()
            }))
    }

    @Test func aFreeCopyHandsOverOnce() async {
        let copies = Copies()
        #expect(await copies.b.run([Self.older]))
        #expect(copies.quits == 1)
        #expect(copies.forced == 0)
        #expect(copies.legacyQuits == 0)
        #expect(copies.asked == 0)
    }

    /// B quits at once; A finishes its cleanup, then opens B exactly once.
    @Test func aBusyCopyFinishesThenOpensTheNewerOne() async {
        let copies = Copies()
        copies.cleaning = true
        #expect(await !copies.b.run([Self.older]))
        #expect(copies.quits == 0)
        #expect(copies.forced == 0)
        // Hours of cleanup, as far as anything here can tell.
        for _ in 0..<1_000 { copies.a.tick() }
        #expect(copies.opened.isEmpty)

        copies.cleaning = false
        copies.a.tick()
        copies.a.tick()
        #expect(copies.opened == [Self.newerURL])
        #expect(copies.quits == 0)
        #expect(copies.forced == 0)
        #expect(copies.a.pending == nil)
    }

    /// A said it's quitting but is still alive well past the old 30 s: B starts nothing
    /// until it has gone, then starts once.
    @Test func startsOnlyOnceTheOlderCopyHasReallyGone() async {
        let copies = Copies()
        copies.slowToQuit = 1_000
        let started = await copies.b.run([Self.older])
        #expect(started)
        #expect(copies.pauses >= 1_000)
        #expect(copies.quits == 1)
        #expect(copies.forced == 0)
    }

    /// The helper that would open B couldn't start once A was done: A keeps running
    /// (it hasn't quit), tries again after a while, and hands over once.
    @Test func aFailedHandOverKeepsTheOlderCopyAndRetries() async {
        let copies = Copies()
        copies.cleaning = true
        #expect(await !copies.b.run([Self.older]))
        copies.cleaning = false
        copies.helperStarts = false
        copies.a.tick()
        #expect(copies.helperFailures == 1)
        #expect(copies.quits == 0)
        #expect(copies.opened.isEmpty)
        #expect(copies.a.pending == Self.newerURL)

        copies.helperStarts = true
        for _ in 0..<HandOver.retryAfter { copies.a.tick() }
        #expect(copies.opened.isEmpty)
        copies.a.tick()
        copies.a.tick()
        #expect(copies.opened == [Self.newerURL])
        #expect(copies.a.pending == nil)
        #expect(copies.helperFailures == 1)
    }

    /// The newer copy was deleted while A worked: A carries on.
    @Test func aBusyCopyCarriesOnIfTheNewerOneHasGone() async {
        let copies = Copies()
        copies.cleaning = true
        #expect(await !copies.b.run([Self.older]))
        copies.newerStillThere = false
        copies.cleaning = false
        copies.a.tick()
        #expect(copies.opened.isEmpty)
        #expect(copies.quits == 0)
    }

    /// A copy up to 1.10.4 doesn't answer: nothing is sent until the user chooses.
    @Test func anOldCopyIsOnlyQuitIfTheUserAgrees() async {
        let declined = Copies()
        declined.answers = false
        #expect(await !declined.b.run([Self.older]))
        #expect(declined.asked == 1)
        #expect(declined.legacyQuitsWhenAsked == 0)
        #expect(declined.legacyQuits == 0)
        #expect(declined.forced == 0)

        let agreed = Copies()
        agreed.answers = false
        agreed.userAgrees = true
        #expect(await agreed.b.run([Self.older]))
        #expect(agreed.legacyQuitsWhenAsked == 0)
        #expect(agreed.legacyQuits == 1)
    }

    /// A request from something that isn't a newer copy is ignored: no answer, no quit.
    @Test func ignoresARequestFromACopyThatDoesntOutrankIt() {
        let copies = Copies()
        copies.newerOutranks = false
        copies.a.requested(by: 777)
        #expect(copies.quits == 0)
        #expect(copies.b.answers.isEmpty)
        #expect(copies.a.pending == nil)
    }
}

/// A version this Mac can't run is turned down while the one that works is still in place.
struct UpdateRunsHereTests {
    /// A made-up app: what its Info.plist says, and the start of a program for each processor.
    private func withApp(minimum: Any?, processors: [cpu_type_t] = [CPU_TYPE_ARM64],
                         _ check: (URL) throws -> Void) throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateRunsHere-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let programs = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "com.example.made-up", "CFBundleExecutable": "App",
                                   "CFBundlePackageType": "APPL", "CFBundleVersion": "9"]
        info["LSMinimumSystemVersion"] = minimum
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        if !processors.isEmpty {
            try Self.program(for: processors).write(to: programs.appendingPathComponent("App"))
        }
        try check(app)
    }

    /// Only the headers: a universal file of Mach-O programs with nothing in them.
    private static func program(for processors: [cpu_type_t]) -> Data {
        func bytes(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        } }
        var file = bytes([0xCAFE_BABE, UInt32(processors.count)])
        for (index, processor) in processors.enumerated() {
            file += bytes([UInt32(processor), 0, UInt32((index + 1) * 16384), 32, 14])
        }
        for (index, processor) in processors.enumerated() {
            file += Data(count: (index + 1) * 16384 - file.count)
            for value in [0xFEED_FACF, UInt32(processor), 0, 2, 0, 0, 0, 0] as [UInt32] {
                withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
            }
        }
        return file
    }

    private let system = OperatingSystemVersion(majorVersion: 15, minorVersion: 6, patchVersion: 1)

    @Test(arguments: ["15.0", "15", "14.4.1", "15.6", "15.6.1"]) func oneForThisSystemIsFine(_ minimum: String) throws {
        try withApp(minimum: minimum) { app in
            try UpdateInstaller.checkRuns(app, system: system) { $0 == CPU_TYPE_ARM64 }
        }
    }

    @Test(arguments: [("15.6.2", "15.6.2"), ("15.7", "15.7"), ("16", "16"), ("26.0", "26"), ("99.0.0", "99")])
    func oneForALaterSystemSaysWhichItNeeds(_ minimum: String, _ named: String) throws {
        try withApp(minimum: minimum) { app in
            #expect(throws: UpdateInstaller.Failure.needsSystem(named)) {
                try UpdateInstaller.checkRuns(app, system: system) { _ in true }
            }
        }
        #expect("\(UpdateInstaller.Failure.needsSystem(named))" == "The new version needs macOS \(named).")
    }

    @Test func oneThatDoesntSayIsTurnedDown() throws {
        for minimum: Any? in [nil, "", "latest", "15.x", "15..1", "-1", "15.0.0.1", "+15", 15] {
            try withApp(minimum: minimum) { app in
                #expect(throws: UpdateInstaller.Failure.unknownSystem, "\(String(describing: minimum))") {
                    try UpdateInstaller.checkRuns(app, system: system) { _ in true }
                }
            }
        }
    }

    @Test func itHasToBeForThisProcessor() throws {
        func check(_ processors: [cpu_type_t]) throws {
            try withApp(minimum: "15.0", processors: processors) { app in
                try UpdateInstaller.checkRuns(app, system: system) { $0 == CPU_TYPE_ARM64 }
            }
        }
        try check([CPU_TYPE_X86_64, CPU_TYPE_ARM64])
        #expect(throws: UpdateInstaller.Failure.otherProcessor) { try check([CPU_TYPE_X86_64]) }
        // Nothing to run at all.
        #expect(throws: UpdateInstaller.Failure.otherProcessor) { try check([]) }
    }

    /// What this Mac really is.
    @Test func anAppOfThisMacsRuns() throws {
        try UpdateInstaller.checkRuns(URL(fileURLWithPath: "/System/Applications/Calculator.app"))
    }

    /// Who made it still comes first.
    @Test func theSignatureIsCheckedBefore() throws {
        try withApp(minimum: "99.0") { app in
            #expect(throws: UpdateInstaller.Failure.signature) {
                try UpdateInstaller.verify(app, newerThan: URL(fileURLWithPath: "/nowhere/App.app"))
            }
        }
    }

    /// Downloading it by hand is no help when it wouldn't run.
    @MainActor
    @Test(arguments: [(UpdateInstaller.Failure.needsSystem("26"), "The new version needs macOS 26."),
                      (.download, "The download didn't finish. You can download it instead.")])
    func settingsSaysWhatHelps(_ failure: UpdateInstaller.Failure, _ text: String) async throws {
        let release = Release(version: AppVersion("99.0")!, notes: "", download: URL(string: "https://github.com/x.dmg")!,
                              sha256: String(repeating: "ab", count: 32))
        let service = UpdateService(
            installing: .init(canReplace: { true }, install: { _ in throw failure }, relaunch: { false },
                              recheck: .milliseconds(5), replacedOnDisk: { nil }),
            offering: release, fetch: { _ in throw URLError(.notConnectedToInternet) })
        service.install()
        #expect(try await eventually { service.state == .installFailed(text) })
    }
}
