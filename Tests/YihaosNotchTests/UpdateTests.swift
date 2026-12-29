import Foundation
import os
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
        _ = try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup)
        #expect(fixture.version(at: fixture.target) == "new")
        #expect(fixture.version(at: fixture.new) == "old")
    }

    @Test func aFailedExchangeChangesNothing() throws {
        let fixture = try Fixture()
        let moves = UpdateInstaller.Moves(exchange: { _, _ in throw UpdateInstaller.Failure.appManagement },
                                          rename: { _, _ in Issue.record("no fallback after a real failure") })
        #expect(throws: UpdateInstaller.Failure.appManagement) {
            _ = try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup, moves: moves)
        }
        #expect(fixture.version(at: fixture.target) == "old")
    }

    @Test func fallsBackToMovingWhenTheVolumeCantExchange() throws {
        let fixture = try Fixture()
        _ = try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                       moves: Self.moves(failingRenames: []))
        #expect(fixture.version(at: fixture.target) == "new")
    }

    @Test func movingAsideFailsBeforeAnythingChanges() throws {
        let fixture = try Fixture()
        #expect(throws: UpdateInstaller.Failure.swap) {
            _ = try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                           moves: Self.moves(failingRenames: [1]))
        }
        #expect(fixture.version(at: fixture.target) == "old")
    }

    @Test func theOldVersionGoesBackWhenTheNewOneCantMoveIn() throws {
        let fixture = try Fixture()
        #expect(throws: UpdateInstaller.Failure.swap) {
            _ = try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
                                           moves: Self.moves(failingRenames: [2]))
        }
        #expect(fixture.version(at: fixture.target) == "old")
    }

    /// The case that used to delete the old app with the staging folder.
    @Test func aFailedRestoreKeepsTheOldVersionAndSaysWhere() throws {
        let fixture = try Fixture()
        let aside = fixture.backup.appendingPathComponent("App.app")
        #expect(throws: UpdateInstaller.Failure.stranded(aside.path)) {
            _ = try UpdateInstaller.putInPlace(fixture.new, at: fixture.target, backup: fixture.backup,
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
                    obstacle: { nil },
                    install: { _ in
                        self.installStarted = true
                        await withCheckedContinuation { self.installed = $0 }
                        return nil
                    },
                    relaunch: { _ in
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
            service.holdsRestart = { self.converting ? .conversion : nil }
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

    /// Update clicked while a conversion runs, or files dropped while it downloads.
    @Test(arguments: [true, false]) func waitsForAConversion(alreadyRunning: Bool) async {
        let fakes = Fakes()
        fakes.converting = alreadyRunning
        let updates = fakes.service()
        updates.install()
        fakes.converting = true
        await fakes.finishInstalling()
        await Self.waitUntil { updates.state == .waitingToRestart(Self.release.version) }
        #expect(updates.state == .waitingToRestart(Self.release.version))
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
}

/// What Settings says and offers when an update stops, and what's pointed out later.
@MainActor
struct UpdateFailureTests {
    typealias Failure = UpdateInstaller.Failure

    /// GitHub, the installer and what's kept between launches, all made up.
    @MainActor
    private final class World {
        /// The latest release GitHub names; nil: no answer.
        var latest: String?
        /// What each install in turn throws; none left: it works.
        var failures: [Error] = []
        var obstacle: Failure?
        var installed: [String] = []
        var relaunches = 0
        var cleaning = false
        let name = "UpdateFailureTests-\(UUID().uuidString)"
        lazy var defaults = UserDefaults(suiteName: name)!

        deinit { UserDefaults.standard.removePersistentDomain(forName: name) }

        static func release(_ version: String) -> Release { Release.parse(payload(version))! }

        private static func payload(_ version: String) -> Data {
            let json: [String: Any] = [
                "tag_name": "v" + version, "draft": false, "prerelease": false, "body": "",
                "assets": [["name": "YihaosNotch.dmg",
                            "browser_download_url": "https://github.com/liuy7713/YihaosNotch/releases/download/v\(version)/YihaosNotch.dmg",
                            "digest": "sha256:" + String(repeating: "ab", count: 32)]],
            ]
            return try! JSONSerialization.data(withJSONObject: json)
        }

        /// A launch of version 1.0, on `system`.
        func launch(offering version: String? = nil, system: String = "15.6") -> UpdateService {
            let service = UpdateService(
                installing: .init(obstacle: { self.obstacle },
                                  install: {
                                      self.installed.append($0.version.description)
                                      if !self.failures.isEmpty { throw self.failures.removeFirst() }
                                      return nil
                                  },
                                  relaunch: { _ in
                                      self.relaunches += 1
                                      return true
                                  },
                                  recheck: .milliseconds(5)),
                offering: version.map(Self.release), current: AppVersion("1.0"), defaults: defaults, system: system,
                fetch: { _ in
                    guard let latest = self.latest else { throw URLError(.notConnectedToInternet) }
                    return (Self.payload(latest), HTTPURLResponse(url: Release.latestURL, statusCode: 200,
                                                                  httpVersion: nil, headerFields: nil)!)
                })
            service.isBusy = { self.cleaning }
            return service
        }

        /// 2.0 is out, and installing it fails with `error`.
        func failing(_ error: Error) async -> UpdateService {
            latest = "2.0"
            failures = [error]
            let service = launch(offering: "2.0")
            service.install()
            await service.installTask?.value
            return service
        }
    }

    /// Each reason, its buttons, and whether the dot stays.
    @Test(arguments: [
        (Failure.download, [UpdateService.Action.downloadPage, .tryAgain], true),
        (.checksum, [.downloadPage, .tryAgain], true),
        (.mount, [.downloadPage, .tryAgain], true),
        (.swap, [.downloadPage, .tryAgain], true),
        (.tooSlow, [.downloadPage, .tryAgain], true),
        (.noSpace, [.downloadPage, .tryAgain], true),
        (.unexpected, [.downloadPage, .tryAgain], true),
        (.appManagement, [.privacySettings, .tryAgain], true),
        (.notWritable, [.downloadPage, .checkNow], true),
        (.notInstalled, [.downloadPage, .checkNow], true),
        (.stranded("/kept/App.app"), [.showInFinder("/kept/App.app"), .downloadPage], true),
        (.signature, [.downloadPage, .checkNow], false),
        (.noApp, [.downloadPage, .checkNow], false),
        (.notNewer, [.checkNow], false),
        (.needsSystem("26"), [.checkNow], false),
        (.otherProcessor, [.checkNow], false),
        (.unknownSystem, [.checkNow], false),
    ])
    func eachReasonOffersWhatHelps(_ reason: Failure, _ actions: [UpdateService.Action], _ dot: Bool) async {
        let service = await World().failing(reason)
        #expect(service.state == .installFailed(World.release("2.0"), reason))
        #expect(service.actions == actions)
        #expect((service.available != nil) == dot)
        #expect(!service.isUpdating)
    }

    /// Never the system's own words for it.
    @Test func otherErrorsGetAPlainSentence() async {
        let odd = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: "raw system text"])
        #expect(await World().failing(odd).state == .installFailed(World.release("2.0"), .unexpected))
        let full = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                           userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(await World().failing(full).state == .installFailed(World.release("2.0"), .noSpace))
    }

    @Test func aCopyThatCantReplaceItselfSaysSoAndDownloadsNothing() async {
        let world = World()
        world.obstacle = .notInstalled
        let service = world.launch(offering: "2.0")
        service.install()
        #expect(service.state == .installFailed(World.release("2.0"), .notInstalled))
        #expect(world.installed.isEmpty)
    }

    @Test func tryingAgainInstallsTheSameRelease() async {
        let world = World()
        let service = await world.failing(Failure.download)
        service.tryAgain()
        #expect(service.isUpdating)
        // A second click changes nothing.
        service.tryAgain()
        await service.installTask?.value
        #expect(world.installed == ["2.0", "2.0"])
        #expect(world.relaunches == 1)
    }

    @Test func tryingAgainPrefersANewerRelease() async {
        let world = World()
        let service = await world.failing(Failure.checksum)
        world.latest = "2.1"
        service.tryAgain()
        await service.installTask?.value
        #expect(world.installed == ["2.0", "2.1"])
        #expect(world.relaunches == 1)
    }

    /// GitHub limits how often it's asked, but the download may still work.
    @Test func tryingAgainWithoutAnAnswerUsesTheSameRelease() async {
        let world = World()
        let service = await world.failing(Failure.download)
        world.latest = nil
        service.tryAgain()
        await service.installTask?.value
        #expect(world.installed == ["2.0", "2.0"])
    }

    @Test func aWithdrawnReleaseIsntTriedAgain() async {
        let world = World()
        let service = await world.failing(Failure.download)
        world.latest = "1.0"
        service.tryAgain()
        await service.installTask?.value
        #expect(service.state == .upToDate)
        #expect(world.installed == ["2.0"])
    }

    @Test func aSecondFailureCanBeTriedAgainToo() async {
        let world = World()
        let service = await world.failing(Failure.download)
        world.failures = [Failure.mount]
        service.tryAgain()
        await service.installTask?.value
        #expect(service.state == .installFailed(World.release("2.0"), .mount))
        service.tryAgain()
        await service.installTask?.value
        #expect(world.relaunches == 1)
    }

    @Test func nothingStartsWhileTheKeyboardIsCleaned() async {
        let world = World()
        let service = await world.failing(Failure.download)
        world.cleaning = true
        service.tryAgain()
        #expect(service.state == .installFailed(World.release("2.0"), .download))
        #expect(world.installed == ["2.0"])
    }

    /// The daily check, with or without an answer, leaves the reason standing, and never
    /// installs anything.
    @Test(arguments: [Failure.download, .needsSystem("26")], ["2.0", nil])
    func aDailyCheckKeepsTheReason(_ reason: Failure, _ latest: String?) async {
        let world = World()
        let service = await world.failing(reason)
        world.latest = latest
        await service.check(userInitiated: false)
        #expect(service.state == .installFailed(World.release("2.0"), reason))
        #expect(world.installed == ["2.0"])
    }

    @Test(arguments: [Failure.download, .needsSystem("26")])
    func aNewerReleaseIsOfferedInItsPlace(_ reason: Failure) async {
        let world = World()
        let service = await world.failing(reason)
        world.latest = "2.1"
        await service.check(userInitiated: false)
        #expect(service.state == .available(World.release("2.1")))
        #expect(world.installed == ["2.0"])
    }

    /// One that can't run here isn't pointed out after a restart either, nor looked for early;
    /// asking shows it, and so does a new macOS.
    @Test func aReleaseThatCantRunHereIsntPointedOutAgain() async {
        let world = World()
        _ = await world.failing(Failure.needsSystem("26"))
        let later = world.launch()
        await later.check(userInitiated: false)
        #expect(later.state == .idle)
        #expect(later.available == nil)
        #expect(world.defaults.string(forKey: "updateFound") == nil)

        await later.check()
        #expect(later.state == .available(World.release("2.0")))

        let updated = world.launch(system: "26.0")
        await updated.check(userInitiated: false)
        #expect(updated.state == .available(World.release("2.0")))

        world.latest = "2.1"
        let newer = world.launch()
        await newer.check(userInitiated: false)
        #expect(newer.state == .available(World.release("2.1")))
    }

    // MARK: This version is back

    /// The launch after 2.0 didn't start.
    private func back(_ world: World, keptAt: String? = nil) -> UpdateService {
        UpdateNotice(failed: AppVersion("2.0")!, keptAt: keptAt).save(in: world.defaults, system: "15.6")
        let service = world.launch()
        UpdateNotice.take(from: world.defaults, current: AppVersion("1.0")).map(service.show)
        return service
    }

    /// It says so, without a dot, and daily checks change that only for a newer release.
    @Test func afterGoingBackTheSameReleaseIsntOffered() async {
        let world = World()
        let service = back(world)
        let state = UpdateService.State.didntStart(AppVersion("2.0")!, keptAt: nil)
        #expect(service.state == state)
        #expect(service.actions == [.tryAgain])
        #expect(service.available == nil)
        // The same, none, and none newer than this one.
        for latest in ["2.0", nil, "1.0"] {
            world.latest = latest
            await service.check(userInitiated: false)
            #expect(service.state == state)
        }
        world.latest = "2.0"
        let later = world.launch()
        #expect(UpdateNotice.take(from: world.defaults, current: AppVersion("1.0")) == nil)
        await later.check(userInitiated: false)
        #expect(later.state == .idle)

        world.latest = "2.1"
        await service.check(userInitiated: false)
        #expect(service.state == .available(World.release("2.1")))
        #expect(world.installed.isEmpty)
    }

    @Test func tryingAgainAfterGoingBackTakesTheLatest() async {
        for latest in ["2.0", "2.1"] {
            let world = World()
            let service = back(world)
            world.latest = latest
            service.tryAgain()
            await service.installTask?.value
            #expect(world.installed == [latest])
        }
        let world = World()
        let service = back(world)
        service.tryAgain()
        await service.installTask?.value
        #expect(service.state == .checkFailed(answered: false))
        #expect(world.installed.isEmpty)
    }

    @Test func oneThatCouldntGoBackSaysWhereItIs() {
        #expect(back(World(), keptAt: "/Lasting/App.app").actions == [.showInFinder("/Lasting/App.app"), .downloadPage])
    }

    /// The same attempt goes through a restart that waits, fails, and is asked for again; when
    /// there's nothing left to go back to, that one is a plain restart.
    @Test(arguments: [true, false]) func aFailedRestartKeepsTheAttempt(_ isIntact: Bool) async throws {
        let folder = OwnFolder("UpdateFailureTests")
        let previous = folder.url.appendingPathComponent("App.app")
        try FileManager.default.createDirectory(at: previous.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: previous.appendingPathComponent("Contents/MacOS/App"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "App"], format: .xml, options: 0)
            .write(to: previous.appendingPathComponent("Contents/Info.plist"))
        let old = UpdateAttempt.Copy(version: "1.0", build: 1, program: try #require(ProgramFile(of: previous)))
        let new = UpdateAttempt.Copy(version: "2.0", build: 2, program: ProgramFile(inode: 1))
        let attempt = UpdateAttempt(old: old, new: new, app: "/A/App.app", folder: folder.url.path, previous: previous.path)
        if !isIntact { try FileManager.default.removeItem(at: previous) }

        var holds = true, watched: [UpdateAttempt] = [], restarts: [UpdateAttempt?] = []
        let service = UpdateService(
            installing: .init(obstacle: { nil }, install: { _ in attempt }, watch: {
                watched.append($0)
                if watched.count == 1 { return nil }
                return {}
            }, relaunch: {
                restarts.append($0)
                return true
            }, recheck: .milliseconds(1)),
            offering: World.release("2.0"), defaults: World().defaults, fetch: { _ in throw URLError(.timedOut) })
        service.holdsRestart = { holds ? .cleanKeyboard : nil }
        service.install()
        #expect(try await eventually { service.state == .waitingToRestart(AppVersion("2.0")!) })
        // Opened again from Finder meanwhile.
        #expect(!service.reopened())
        #expect(watched.isEmpty)
        holds = false
        await service.installTask?.value
        #expect(service.state == .restartFailed(AppVersion("2.0")!))
        #expect(service.actions == [.restart])
        #expect(restarts.isEmpty)
        service.perform(.restart)
        // (Once, however often it's asked for.)
        service.perform(.restart)
        #expect(!service.reopened())
        await service.installTask?.value
        #expect(restarts == [isIntact ? attempt : nil])
        #expect(watched == (isIntact ? [attempt, attempt] : [attempt]))
    }

    /// A conversion that begins while the restart is prepared puts it off once more.
    @Test func workThatBeginsMeanwhileIsWaitedFor() async throws {
        let copy = UpdateAttempt.Copy(version: "1.0", build: 1, program: ProgramFile(inode: 1))
        let attempt = UpdateAttempt(old: copy, new: copy, app: "/A/App.app", folder: "/T", previous: "/T/App.app")
        let calledOff = OSAllocatedUnfairLock(initialState: 0)
        var holds = false, watched = 0, restarts = 0
        let service = UpdateService(
            installing: .init(obstacle: { nil }, install: { _ in attempt }, watch: { _ in
                watched += 1
                await Task.yield()
                if watched == 1 { holds = true }
                return { calledOff.withLock { $0 += 1 } }
            }, relaunch: { _ in
                restarts += 1
                return true
            }, recheck: .milliseconds(1)),
            offering: World.release("2.0"), defaults: World().defaults, fetch: { _ in throw URLError(.timedOut) })
        service.holdsRestart = { holds ? .cleanKeyboard : nil }
        service.install()
        #expect(try await eventually { service.state == .waitingToRestart(AppVersion("2.0")!) })
        #expect(restarts == 0)
        #expect(calledOff.withLock { $0 } == 1)
        holds = false
        await service.installTask?.value
        #expect(restarts == 1 && watched == 2)
        #expect(calledOff.withLock { $0 } == 1)
    }

    /// A download that failed is offered afresh after a restart.
    @Test func aFailedDownloadIsPointedOutAgain() async {
        let world = World()
        _ = await world.failing(Failure.download)
        let later = world.launch()
        await later.check(userInitiated: false)
        #expect(later.available == World.release("2.0"))
        #expect(world.defaults.string(forKey: "updateFound") == "2.0")
    }
}

/// Opening, copying and ejecting the image: what's mounted is ejected however it ends, and
/// what might be isn't deleted. No image is opened here.
struct UpdateImageTests {
    /// Stand-ins for the tools, and one volume.
    private final class Mac: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [[String]] = []
        private var volume: String?
        private var looks = 0
        /// Looks at what's mounted before the volume turns up.
        let appearsAfter: Int
        let attach: Result<Data, Command.Failure>
        /// How many times the image is refused first.
        let refusals: Int
        let ditto: Command.Failure?
        /// How many tries at ejecting it takes.
        let ejectsAfter: Int
        /// Looks at what's mounted before that can't be told any more.
        let failsAfter: Int

        init(mounted: String? = nil, appearsAfter: Int = 0, attach: Result<Data, Command.Failure> = .success(Data()),
             refusals: Int = 0, ditto: Command.Failure? = nil, ejectsAfter: Int = 1, failsAfter: Int = .max) {
            volume = mounted
            self.appearsAfter = appearsAfter
            self.attach = attach
            self.refusals = refusals
            self.ditto = ditto
            self.ejectsAfter = ejectsAfter
            self.failsAfter = failsAfter
        }

        var ran: [[String]] { lock.withLock { calls } }

        var tools: UpdateInstaller.Tools {
            UpdateInstaller.Tools(
                run: { [self] tool, arguments, _ async throws(Command.Failure) in
                    func times(_ verb: String) -> Int { lock.withLock { calls.count { $0.dropFirst().first == verb } } }
                    lock.withLock { calls.append([URL(fileURLWithPath: tool).lastPathComponent] + arguments) }
                    if arguments.first == "attach" {
                        if times("attach") <= refusals { throw .status(1) }
                        return try attach.get()
                    }
                    if arguments.first == "detach" {
                        guard times("detach") >= ejectsAfter else { throw .status(16) }
                        lock.withLock { volume = nil }
                    } else if let ditto {
                        throw ditto
                    }
                    return Data()
                },
                mounted: { [self] _ in
                    lock.withLock {
                        looks += 1
                        if looks > failsAfter { return nil }
                        return looks > appearsAfter ? volume.map { [$0] } ?? [] : []
                    }
                },
                pause: .milliseconds(1))
        }
    }

    private let mounts = URL(fileURLWithPath: "/nowhere/mount")

    @Test func ejectsWhatIsMountedAndNothingElse() async {
        let mac = Mac(mounted: "/nowhere/mount/a")
        #expect(await UpdateInstaller.eject(under: mounts, tools: mac.tools))
        #expect(mac.ran == [["hdiutil", "detach", "/nowhere/mount/a", "-quiet"]])
        let empty = Mac()
        #expect(await UpdateInstaller.eject(under: mounts, tools: empty.tools))
        #expect(empty.ran.isEmpty)
    }

    @Test func forcesAVolumeThatWontGo() async {
        let mac = Mac(mounted: "/nowhere/mount/a", ejectsAfter: 2)
        #expect(await UpdateInstaller.eject(under: mounts, tools: mac.tools))
        #expect(mac.ran.last == ["hdiutil", "detach", "/nowhere/mount/a", "-force", "-quiet"])
    }

    @Test func saysWhenItCouldntEject() async {
        let mac = Mac(mounted: "/nowhere/mount/a", ejectsAfter: 9)
        #expect(await !UpdateInstaller.eject(under: mounts, tools: mac.tools))
    }

    /// Opening it was cut short: a volume that turns up a little later is still ejected, and
    /// if none does, its folder isn't safe to delete.
    @Test func waitsForAVolumeThatMayYetAppear() async {
        let late = Mac(mounted: "/nowhere/mount/a", appearsAfter: 2)
        #expect(await UpdateInstaller.eject(under: mounts, mayAppear: true, tools: late.tools, limit: 300))
        #expect(late.ran.count == 1)
        #expect(await !UpdateInstaller.eject(under: mounts, mayAppear: true, tools: Mac().tools, limit: 1))
    }

    /// A list that can't be read isn't an empty one.
    @Test func notKnowingWhatIsMountedIsntGone() async {
        for mayAppear in [true, false] {
            let blind = UpdateInstaller.Tools(run: { _, _, _ in Data() }, mounted: { _ in nil })
            #expect(await !UpdateInstaller.eject(under: mounts, mayAppear: mayAppear, tools: blind, limit: 1))
        }
        // Read before ejecting, but not after.
        let mac = Mac(mounted: "/nowhere/mount/a", failsAfter: 1)
        #expect(await !UpdateInstaller.eject(under: mounts, tools: mac.tools))
        #expect(mac.ran.count == 1)
    }

    /// Cancelled while the image is being opened (it turns up a moment later, or never does), or
    /// while the app is copied: it's ejected all the same, by programs that really run.
    @Test(arguments: [("attach", true), ("attach", false), ("ditto", true)])
    func cancellingStillEjects(_ stage: String, _ appears: Bool) async throws {
        let folder = OwnFolder("UpdateImageTests")
        let app = folder.url.appendingPathComponent("volume/\(UpdateInstaller.appName)")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let mounts = folder.url.appendingPathComponent("mount"), began = folder.url.appendingPathComponent("began")
        let ejected = folder.url.appendingPathComponent("ejected"), opened = image(at: app.deletingLastPathComponent())
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let tools = UpdateInstaller.Tools(
            run: { tool, arguments, deadline async throws(Command.Failure) in
                let verb = tool.hasSuffix("ditto") ? "ditto" : arguments[0]
                if verb == "attach", stage != verb { return opened }
                let script = verb == "detach" ? ": > '\(ejected.path)'" : ": > '\(began.path)'; exec sleep 600"
                return try await Command.run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], deadline: deadline)
            },
            mounted: { _ in
                let isThere = appears && looks.withLock { $0 += 1; return $0 > 2 || stage == "ditto" }
                return isThere && !FileManager.default.fileExists(atPath: ejected.path) ? ["/nowhere/mount/a"] : []
            })
        let task = Task {
            var stillMounted = false
            await #expect(throws: CancellationError.self) {
                try await UpdateInstaller.unpack(URL(fileURLWithPath: "/nowhere/update.dmg"), to: folder.url.appendingPathComponent("new"),
                                                 mounts: mounts, tools: tools, limit: appears ? 300 : 1, stillMounted: &stillMounted)
            }
            return stillMounted
        }
        #expect(try await eventually { FileManager.default.fileExists(atPath: began.path) })
        task.cancel()
        #expect(await task.value == !appears)
        #expect(FileManager.default.fileExists(atPath: ejected.path) == appears)
    }

    private func image(at volume: URL) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: ["system-entities": [[:], ["mount-point": volume.path]]],
                                            format: .xml, options: 0)
    }

    @Test func eachToolThatFailsHasItsReason() async throws {
        let folder = OwnFolder("UpdateImageTests")
        let app = folder.url.appendingPathComponent("volume/\(UpdateInstaller.appName)")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let good = image(at: app.deletingLastPathComponent())
        func copy(_ mac: Mac) async throws {
            try await UpdateInstaller.copyApp(from: URL(fileURLWithPath: "/nowhere/update.dmg"), to: folder.url.appendingPathComponent("new"),
                                              mounts: folder.url.appendingPathComponent("mount"), tools: mac.tools)
        }
        try await copy(Mac(attach: .success(good)))
        // Refused for a moment, then not.
        try await copy(Mac(attach: .success(good), refusals: 2))
        let refusing = Mac(attach: .failure(.status(1)))
        await #expect(throws: UpdateInstaller.Failure.mount) { try await copy(refusing) }
        #expect(refusing.ran.count == 3)
        // Out of time: not tried again.
        let slow = Mac(attach: .failure(.timedOut))
        await #expect(throws: UpdateInstaller.CutShort.self) { try await copy(slow) }
        #expect(slow.ran.count == 1)
        // Nothing said, or nothing mounted.
        await #expect(throws: UpdateInstaller.Failure.mount) { try await copy(Mac(attach: .success(Data()))) }
        await #expect(throws: UpdateInstaller.Failure.noApp) { try await copy(Mac(attach: .success(image(at: folder.url)))) }
        await #expect(throws: UpdateInstaller.Failure.tooSlow) { try await copy(Mac(attach: .success(good), ditto: .timedOut)) }
        await #expect(throws: UpdateInstaller.Failure.swap) { try await copy(Mac(attach: .success(good), ditto: .status(1))) }
    }

    /// The kernel's list, where the disk images of other apps are never touched.
    @Test func findsOnlyVolumesInsideTheFolder() {
        let empty = OwnFolder("UpdateImageTests")
        #expect(UpdateInstaller.mountPoints(under: URL(fileURLWithPath: "/System"))?.isEmpty == false)
        #expect(UpdateInstaller.mountPoints(under: empty.url) == [])
    }

    /// No such folder, no count, no list, or one with no room left, which may lack some.
    @Test func anUnreadableListIsToldApart() {
        let folder = OwnFolder("UpdateImageTests")
        #expect(UpdateInstaller.mountPoints(under: mounts) == nil)
        #expect(UpdateInstaller.mountPoints(under: folder.url) { _, _ in -1 } == nil)
        #expect(UpdateInstaller.mountPoints(under: folder.url) { buffer, _ in buffer == nil ? 3 : -1 } == nil)
        #expect(UpdateInstaller.mountPoints(under: folder.url) { buffer, _ in buffer == nil ? 3 : 11 } == nil)
        #expect(UpdateInstaller.mountPoints(under: folder.url) { _, _ in 3 } == [])
    }

    /// With macOS's own tools and a small image, also when opening it is cut short: nothing
    /// stays mounted, and the folder is only called safe to delete when that's so.
    /// (One at a time: macOS refuses some of several opened at once.)
    @Test(.enabled(if: everyCase)) func aRealImage() async throws {
        let folder = OwnFolder("UpdateImageTests")
        let app = folder.url.appendingPathComponent("source/\(UpdateInstaller.appName)")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: app.appendingPathComponent("file"))
        let image = folder.url.appendingPathComponent("update.dmg")
        _ = try await Command.run(URL(fileURLWithPath: "/usr/bin/hdiutil"),
                                  ["create", "-quiet", "-srcfolder", app.deletingLastPathComponent().path, image.path], deadline: 300)
        for limit in [120, 0.05, 0.2] { try await open(image, limit) }
    }

    private func open(_ image: URL, _ limit: Double) async throws {
        let folder = OwnFolder("UpdateImageTests")
        let mounts = folder.url.appendingPathComponent("mount"), new = folder.url.appendingPathComponent("new.app")
        try FileManager.default.createDirectory(at: mounts, withIntermediateDirectories: true)
        let tools = UpdateInstaller.Tools(
            run: { tool, arguments, deadline async throws(Command.Failure) in
                try await UpdateInstaller.Tools.live.run(tool, arguments, arguments.first == "attach" ? limit : deadline)
            },
            mounted: UpdateInstaller.Tools.live.mounted)
        var cutShort = false
        do {
            try await UpdateInstaller.copyApp(from: image, to: new, mounts: mounts, tools: tools)
            #expect(try String(contentsOf: new.appendingPathComponent("file"), encoding: .utf8) == "hello")
        } catch {
            cutShort = error is UpdateInstaller.CutShort
            #expect(limit < 1, "\(error)")
        }
        let isGone = await UpdateInstaller.eject(under: mounts, mayAppear: cutShort, tools: tools, limit: cutShort ? 10 : 30)
        #expect(isGone || cutShort)
        #expect(UpdateInstaller.mountPoints(under: mounts) == [])
    }
}
