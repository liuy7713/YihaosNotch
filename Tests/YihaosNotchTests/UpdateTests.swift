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
        for _ in 0..<2_000 where !condition() {
            try? await Task.sleep(for: .milliseconds(1))
        }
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

/// A newer copy opened from another place asks the running one to quit. The older copy
/// only goes if a newer one is really running, and not before a conversion or its
/// cleanup is done; meanwhile it says it's busy, so it isn't ended by force. Time is
/// a fake clock, moved on by the test.
@MainActor
struct HandOverTests {
    @MainActor
    private final class Copies {
        var newerRunning = true
        var cleaning = false
        var quits = 0
        var forced = 0
        var time = ContinuousClock.now
        var terminated: Bool { quits > 0 || forced > 0 }
        lazy var newer = Retirement(isTerminated: { self.terminated }, forceTerminate: { self.forced += 1 },
                                    now: { self.time })
        lazy var older = HandOver(
            outranked: { self.newerRunning }, holds: { self.cleaning },
            replyBusy: { self.newer.heardBusy() }, quit: { self.quits += 1 }, recheck: nil)

        /// A second passes: the older copy looks again, then the newer one.
        func second() -> Bool {
            time += .seconds(1)
            older.tick()
            return newer.tick()
        }
    }

    @Test func quitsAtOnceWhenNothingHoldsIt() {
        let copies = Copies()
        _ = copies.newer
        copies.older.requested()
        #expect(copies.newer.tick())
        #expect(copies.quits == 1)
        #expect(copies.forced == 0)
    }

    /// Well past the two seconds with cleanup still going: no forced end, then exactly
    /// one quit once cleanup is done.
    @Test func waitsForCleanupAndIsntEndedByForce() {
        let copies = Copies()
        _ = copies.newer
        copies.cleaning = true
        copies.older.requested()
        for _ in 0..<10 { #expect(!copies.second()) }
        #expect(copies.quits == 0)
        #expect(copies.forced == 0)
        // A second request doesn't start a second wait.
        copies.older.requested()

        copies.cleaning = false
        #expect(copies.second())
        #expect(copies.quits == 1)
        #expect(copies.forced == 0)
        #expect(!copies.older.isWaiting)
    }

    /// A copy from before 1.3.2 never answers: it's ended by force after two seconds.
    @Test func endsACopyThatNeverAnswers() {
        let copies = Copies()
        _ = copies.newer
        copies.time += .milliseconds(1900)
        #expect(!copies.newer.tick())
        copies.time += .milliseconds(200)
        #expect(copies.newer.tick())
        #expect(copies.forced == 1)
    }

    /// A request from some other process, with no newer copy running, is ignored.
    @Test func ignoresARequestWhenNoNewerCopyRuns() {
        let copies = Copies()
        copies.newerRunning = false
        copies.older.requested()
        #expect(copies.quits == 0)
        #expect(!copies.older.isWaiting)
    }

    /// The newer copy is quit while this one finishes its conversion: this one stays.
    @Test func staysIfTheNewerCopyWentAwayMeanwhile() {
        let copies = Copies()
        copies.cleaning = true
        copies.older.requested()
        copies.newerRunning = false
        copies.cleaning = false
        copies.older.tick()
        #expect(copies.quits == 0)
        #expect(!copies.older.isWaiting)
    }
}
