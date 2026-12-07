import Foundation
import Testing
@testable import YihaosNotch

/// Which copy carries on when another is already running at launch.
@MainActor
struct ClaimDecisionTests {
    typealias Copy = SingleInstance.Copy
    typealias Rank = SingleInstance.Rank

    private static let launch = Date(timeIntervalSince1970: 1_000_000)

    private static func copy(_ pid: pid_t, installed: Bool = true, build: Int = 10,
                             launched: Date? = ClaimDecisionTests.launch, url: String? = nil) -> Copy {
        Copy(pid: pid, rank: Rank(installed: installed, build: build), launched: launched,
             bundleURL: URL(fileURLWithPath: url ?? "/Applications/Copy\(pid).app"))
    }

    @Test func startsWhenNothingElseRuns() {
        #expect(SingleInstance.decide(me: Self.copy(100), others: []) == .start)
    }

    @Test func givesWayToANewerBuild() {
        let newer = Self.copy(200, build: 11)
        #expect(SingleInstance.decide(me: Self.copy(100), others: [newer]) == .deferTo(newer.bundleURL!))
    }

    @Test func takesOverFromAnOlderBuild() {
        let older = Self.copy(200, build: 9)
        #expect(SingleInstance.decide(me: Self.copy(100), others: [older]) == .succeed([200]))
    }

    /// A copy on a disk image disappears when it's ejected, so it loses whatever its build.
    @Test func anInstalledCopyTakesOverFromADiskImageWhateverTheBuild() {
        let me = Self.copy(100, build: 1)
        let fromImage = Self.copy(200, installed: false, build: 99, url: "/Volumes/Yihao's Notch/Yihao's Notch.app")
        #expect(SingleInstance.decide(me: me, others: [fromImage]) == .succeed([200]))
        #expect(SingleInstance.decide(me: fromImage, others: [me]) == .deferTo(me.bundleURL!))
    }

    /// Opening the app again shows the running copy's Settings: the copy that started
    /// first carries on, and the later one bows out without asking anyone to quit.
    @Test func aTieGoesToTheCopyThatStartedFirst() {
        let first = Self.copy(300, launched: Self.launch)
        let second = Self.copy(100, launched: Self.launch.addingTimeInterval(5))
        #expect(SingleInstance.decide(me: second, others: [first]) == .deferTo(first.bundleURL!))
        #expect(SingleInstance.decide(me: first, others: [second]) == .start)
    }

    /// Two copies launched at the same moment: exactly one carries on (the lower pid).
    @Test(arguments: [Date(timeIntervalSince1970: 1_000_000), nil] as [Date?])
    func copiesStartedTogetherNeverBothBowOut(launched: Date?) {
        let low = Self.copy(100, launched: launched)
        let high = Self.copy(200, launched: launched)
        #expect(SingleInstance.decide(me: low, others: [high]) == .start)
        #expect(SingleInstance.decide(me: high, others: [low]) == .deferTo(low.bundleURL!))
    }

    /// Older copies are taken over from; a tie that started later bows out by itself
    /// and so isn't asked.
    @Test func takesOverOnlyFromOlderCopies() {
        let me = Self.copy(100, build: 10, launched: Self.launch)
        let tieLater = Self.copy(200, build: 10, launched: Self.launch.addingTimeInterval(1))
        let older = Self.copy(300, build: 9)
        let fromImage = Self.copy(400, installed: false, build: 50)
        #expect(SingleInstance.decide(me: me, others: [tieLater, older, fromImage]) == .succeed([300, 400]))
    }

    /// Any one copy that outranks this one is enough to give way, even among older ones.
    @Test func givesWayIfAnyCopyOutranksIt() {
        let older = Self.copy(200, build: 9)
        let newer = Self.copy(300, build: 12)
        #expect(SingleInstance.decide(me: Self.copy(100), others: [older, newer]) == .deferTo(newer.bundleURL!))
    }

    /// A copy whose bundle can't be found can't be opened to hand over to.
    @Test func doesntGiveWayToACopyWithNoBundle() {
        let ghost = Copy(pid: 200, rank: Rank(installed: true, build: 11), launched: Self.launch, bundleURL: nil)
        #expect(SingleInstance.decide(me: Self.copy(100), others: [ghost]) == .start)
    }

    /// The first copy that outranks this one has no bundle, but a later one does: give
    /// way to that one rather than starting beside it.
    @Test func givesWayToTheNextCopyIfTheFirstHasNoBundle() {
        let ghost = Copy(pid: 200, rank: Rank(installed: true, build: 12), launched: Self.launch, bundleURL: nil)
        let newer = Self.copy(300, build: 11)
        #expect(SingleInstance.decide(me: Self.copy(100), others: [ghost, newer]) == .deferTo(newer.bundleURL!))
    }
}

/// The build numbers read from bundles on disk, which decide who's newer.
@MainActor
struct BuildOnDiskTests {
    /// A bare bundle in a fresh temporary folder, with `version` as its CFBundleVersion
    /// (no Info.plist when nil).
    private static func bundle(version: Any?) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SingleInstanceTests-\(UUID().uuidString)/Copy.app")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        if let version {
            let plist = NSDictionary(dictionary: ["CFBundleVersion": version, "CFBundleShortVersionString": "1.2.3"])
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        return url
    }

    private static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func readsTheBuildNumber() throws {
        let url = try Self.bundle(version: "42")
        defer { Self.remove(url) }
        #expect(SingleInstance.build(at: url) == 42)
    }

    @Test(arguments: [nil, "1.2", "abc"] as [String?])
    func noBuildWithoutAWholeNumber(_ version: String?) throws {
        let url = try Self.bundle(version: version)
        defer { Self.remove(url) }
        #expect(SingleInstance.build(at: url) == nil)
    }

    /// Read fresh each time, so an update dragged over a running copy shows.
    @Test func seesABundleReplacedOnDisk() throws {
        let url = try Self.bundle(version: "41")
        defer { Self.remove(url) }
        #expect(SingleInstance.build(at: url) == 41)
        let plist = NSDictionary(dictionary: ["CFBundleVersion": "42"])
        try plist.write(to: url.appendingPathComponent("Contents/Info.plist"))
        #expect(SingleInstance.build(at: url) == 42)
    }

    @Test func ranksACopyByItsBundle() throws {
        let url = try Self.bundle(version: "42")
        defer { Self.remove(url) }
        #expect(SingleInstance.rank(of: url, build: nil) == SingleInstance.Rank(installed: true, build: 42))
        // The running copy's own build is passed in: the bundle may have been replaced.
        #expect(SingleInstance.rank(of: url, build: 7) == SingleInstance.Rank(installed: true, build: 7))
        let image = URL(fileURLWithPath: "/Volumes/Yihao's Notch/Yihao's Notch.app")
        #expect(SingleInstance.rank(of: image, build: 99) == SingleInstance.Rank(installed: false, build: 99))
        #expect(SingleInstance.rank(of: nil, build: nil) == SingleInstance.Rank(installed: false, build: 0))
    }
}

/// The newer copy's side with several older copies, or ones that behave badly.
@MainActor
struct SuccessionTests {
    @MainActor
    private final class Peers {
        /// What each copy answers when asked; none: too old to answer (1.10.4 and before).
        var replies: [pid_t: Succession.Answer] = [:]
        /// What copies answer while the user is being asked about silent ones.
        var lateReplies: [pid_t: Succession.Answer] = [:]
        var obeysLegacyQuit = true
        var userAgrees = true
        /// Gone at the next pause.
        var leaving: Set<pid_t> = []
        var gone: Set<pid_t> = []
        var requests: [pid_t] = []
        var legacyQuits: [pid_t] = []
        var forced: [pid_t] = []
        var asked = 0
        var pauses = 0

        lazy var succession: Succession = Succession(world: Succession.World(
            request: { pid in
                self.requests.append(pid)
                guard let answer = self.replies[pid] else { return }
                self.succession.heard(answer, from: pid)
                if answer == .quitting { self.leaving.insert(pid) }
            },
            legacyQuit: { pid in
                self.legacyQuits.append(pid)
                if self.obeysLegacyQuit { self.leaving.insert(pid) }
            },
            forceTerminate: { pid in
                self.forced.append(pid)
                self.gone.insert(pid)
            },
            isTerminated: { self.gone.contains($0) },
            confirmLegacy: {
                self.asked += 1
                for (pid, answer) in self.lateReplies { self.succession.heard(answer, from: pid) }
                return self.userAgrees
            },
            pause: {
                self.pauses += 1
                self.gone.formUnion(self.leaving)
            }))
    }

    @Test func startsOnceEveryOlderCopyHasGone() async {
        let peers = Peers()
        peers.replies = [1: .quitting, 2: .quitting]
        #expect(await peers.succession.run([1, 2]))
        #expect(peers.requests == [1, 2])
        #expect(peers.gone == [1, 2])
        #expect(peers.forced.isEmpty)
        #expect(peers.asked == 0)
    }

    /// One busy copy is enough: it opens the newer copy itself when done.
    @Test func quitsIfAnyOlderCopyIsBusy() async {
        let peers = Peers()
        peers.replies = [1: .quitting, 2: .busy]
        #expect(await !peers.succession.run([1, 2]))
        #expect(peers.forced.isEmpty)
        #expect(peers.legacyQuits.isEmpty)
        #expect(peers.asked == 0)
    }

    /// A copy that went (the user quit it) before answering needs no answer and no question.
    @Test func aCopyThatHasAlreadyGoneNeedsNoAnswer() async {
        let peers = Peers()
        peers.gone = [1]
        #expect(await peers.succession.run([1]))
        #expect(peers.pauses == 0)
        #expect(peers.asked == 0)
        #expect(peers.legacyQuits.isEmpty)
    }

    /// A busy copy that has since gone no longer holds the newer copy back.
    @Test func aBusyCopyThatHasGoneDoesntHoldItBack() async {
        let peers = Peers()
        peers.replies = [1: .busy]
        peers.gone = [1]
        #expect(await peers.succession.run([1]))
    }

    /// An old copy that ignores the quit request is ended by force, but only after
    /// the user agreed and it had its grace period.
    @Test func anOldCopyThatWontQuitIsEndedAfterItsGrace() async {
        let peers = Peers()
        peers.obeysLegacyQuit = false
        #expect(await peers.succession.run([1]))
        #expect(peers.asked == 1)
        #expect(peers.legacyQuits == [1])
        #expect(peers.forced == [1])
        #expect(peers.pauses == Succession.answerWait + Succession.legacyGrace)
    }

    /// It answered "busy" while the user was being asked: nothing is quit, and the newer
    /// copy bows out.
    @Test func anAnswerWhileTheUserIsAskedStillCounts() async {
        let peers = Peers()
        peers.lateReplies = [1: .busy]
        #expect(await !peers.succession.run([1]))
        #expect(peers.legacyQuits.isEmpty)
        #expect(peers.forced.isEmpty)
    }

    /// Only the silent copy is told to quit the old way; the one that answered isn't.
    @Test func onlySilentCopiesGetTheOldQuitRequest() async {
        let peers = Peers()
        peers.replies = [1: .quitting]
        #expect(await peers.succession.run([1, 2]))
        #expect(peers.asked == 1)
        #expect(peers.legacyQuits == [2])
        #expect(peers.forced.isEmpty)
        #expect(peers.gone == [1, 2])
    }

    /// The user said no to quitting the silent copy: the newer one quits, and the copy
    /// that was already quitting isn't stopped from doing so.
    @Test func decliningLeavesTheSilentCopyRunning() async {
        let peers = Peers()
        peers.replies = [1: .quitting]
        peers.userAgrees = false
        #expect(await !peers.succession.run([1, 2]))
        #expect(peers.legacyQuits.isEmpty)
        #expect(peers.forced.isEmpty)
    }
}

/// The older copy's side, beyond what HandOverTests covers.
@MainActor
struct HandOverRequestTests {
    @MainActor
    private final class Older {
        var successors: [pid_t: URL] = [:]
        var holding = false
        var events: [String] = []
        var opened: [URL] = []

        lazy var handOver: HandOver = HandOver(
            successor: { self.successors[$0] },
            stillOutranks: { _ in true },
            holds: { self.holding },
            reply: { pid, answer in self.events.append("reply \(pid) \(answer.rawValue)") },
            quit: { self.events.append("quit") },
            quitAndOpen: { url in
                self.opened.append(url)
                return true
            },
            recheck: nil)
    }

    private static let first = URL(fileURLWithPath: "/Applications/First.app")
    private static let second = URL(fileURLWithPath: "/Applications/Second.app")

    /// It answers before it quits, so the newer copy knows to wait for it.
    @Test func answersBeforeQuitting() {
        let older = Older()
        older.successors = [7: Self.first]
        older.handOver.requested(by: 7)
        #expect(older.events == ["reply 7 quitting", "quit"])
        #expect(older.handOver.pending == nil)
    }

    /// A second newer copy asks while it's still busy: both are told "busy", and the
    /// latest is the one opened, once.
    @Test func theLatestCopyToAskIsTheOneOpened() {
        let older = Older()
        older.successors = [7: Self.first, 8: Self.second]
        older.holding = true
        older.handOver.requested(by: 7)
        older.handOver.requested(by: 8)
        #expect(older.events == ["reply 7 busy", "reply 8 busy"])
        #expect(older.handOver.pending == Self.second)

        older.holding = false
        older.handOver.tick()
        older.handOver.tick()
        #expect(older.opened == [Self.second])
        #expect(!older.events.contains("quit"))
    }

    /// Once its work is done it no longer waits: a later request quits it at once.
    @Test func afterHandingOverANewRequestIsAnsweredAfresh() {
        let older = Older()
        older.successors = [7: Self.first]
        older.holding = true
        older.handOver.requested(by: 7)
        older.holding = false
        older.handOver.tick()
        older.handOver.requested(by: 7)
        #expect(older.events == ["reply 7 busy", "reply 7 quitting", "quit"])
    }

    @Test func doesNothingWithNothingPending() {
        let older = Older()
        older.handOver.tick()
        #expect(older.opened.isEmpty)
        #expect(older.events.isEmpty)
    }
}
