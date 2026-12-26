import AppKit
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "SingleInstance")

/// Keeps exactly one copy running, and makes sure it's the newest.
///
/// Two copies (one in Applications, one opened from the disk image, say) would draw two
/// notches over each other and both catch the volume keys. And opening an updated copy
/// that was dragged over the running one only reaches the old process, which would go
/// on running the old version.
@MainActor
enum SingleInstance {
    /// A launch with arguments is a developer's test copy. Finder, the Dock and login never
    /// pass any.
    static let isTestCopy = CommandLine.arguments.count > 1

    /// What copies up to 1.10.4 listen for: quit at once (object: the pid that should).
    /// Sent only when the user agrees, since it would cut a conversion short.
    private static let quitRequest = Notification.Name("com.yihao.YihaosNotch.quitRequest")
    /// From 1.10.5: a newer copy asks to take over. Object: the older copy's pid;
    /// "from": the newer copy's pid. Copies up to 1.10.4 don't answer.
    private static let handoverRequest = Notification.Name("com.yihao.YihaosNotch.handoverRequest")
    /// The older copy's answer. Object: its own pid; "to": the newer copy's pid;
    /// "answer": a `Succession.Answer`.
    private static let handoverReply = Notification.Name("com.yihao.YihaosNotch.handoverReply")

    /// The build this process was started from (the bundle on disk may since have been
    /// replaced by an update).
    private static let runningBuild = build(at: Bundle.main.bundleURL) ?? 0

    /// Call first thing at launch, before anything else starts. Returns false if
    /// another copy should carry on instead, in which case this one must quit.
    ///
    /// An older copy is asked to hand over, and this one starts only once it has gone;
    /// one that's busy (a conversion, its cleanup, Clean Keyboard) says so, finishes,
    /// and then opens this copy itself, so only one notch ever shows. A copy too old to
    /// answer is only quit if the user agrees.
    ///
    /// A test copy runs beside the installed app.
    static func claim() async -> Bool {
        _ = runningBuild
        listenForRequests()
        guard !isTestCopy, let bundleID = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
        guard !others.isEmpty else { return true }

        let me = NSRunningApplication.current
        let ours = Copy(pid: me.processIdentifier, rank: rank(of: Bundle.main.bundleURL, build: runningBuild),
                        launched: me.launchDate, bundleURL: Bundle.main.bundleURL)
        let theirs = others.map {
            Copy(pid: $0.processIdentifier, rank: rank(of: $0.bundleURL, build: nil),
                 launched: $0.launchDate, bundleURL: $0.bundleURL)
        }
        switch decide(me: ours, others: theirs) {
        case .start:
            return true
        case .deferTo(let url):
            log.info("another copy is running and is as new; handing over to it")
            // Opening the running copy's own bundle reaches that process (as a reopen).
            NSWorkspace.shared.open(url)
            return false
        case .succeed(let pids):
            let byPid = Set(pids)
            return await succeed(others.filter { byPid.contains($0.processIdentifier) })
        }
    }

    /// A running copy, as far as deciding which one carries on goes.
    struct Copy {
        let pid: pid_t
        let rank: Rank
        let launched: Date?
        let bundleURL: URL?
    }

    enum Claim: Equatable {
        /// Nothing else is running that this copy gives way to or takes over from.
        case start
        /// Another copy carries on: open its bundle (which reaches it) and quit.
        case deferTo(URL)
        /// Take over from these older copies first.
        case succeed([pid_t])
    }

    /// Which copy carries on.
    static func decide(me: Copy, others: [Copy]) -> Claim {
        // A tie goes to the copy that started first (opening the app again shows its
        // Settings, as it always has), and the lower pid if they started together, so
        // two copies launched at once never both bow out.
        func outranksUs(_ other: Copy) -> Bool {
            if other.rank != me.rank { return other.rank > me.rank }
            let (a, b) = (other.launched ?? .distantPast, me.launched ?? .distantPast)
            return a != b ? a < b : other.pid < me.pid
        }
        if let url = others.first(where: { $0.bundleURL != nil && outranksUs($0) })?.bundleURL {
            return .deferTo(url)
        }
        // Copies that tie with this one but started later bow out by themselves.
        let older = others.filter { $0.rank < me.rank }
        return older.isEmpty ? .start : .succeed(older.map(\.pid))
    }

    /// The version of a newer build that has replaced this one on disk since it
    /// started (an update dragged over it); nil if none has. The updater decides when
    /// to restart into it.
    static func replacedVersion() -> AppVersion? {
        let url = Bundle.main.bundleURL
        guard let onDisk = build(at: url), onDisk > runningBuild else { return nil }
        log.info("build \(onDisk) replaced running build \(runningBuild)")
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) ?? AppVersion("0")
    }

    /// Quits and starts the bundle on disk afresh, passing `arguments` to it. Returns
    /// false, and carries on running, if that can't be arranged.
    @discardableResult
    static func relaunch(arguments: [String] = [], opening bundle: URL = Bundle.main.bundleURL) -> Bool {
        // A shell waits for this process to exit, then opens the bundle. The pid, path
        // and arguments are passed as arguments, never pasted into the script.
        // `open -n`: LaunchServices still lists this copy as running for a moment after
        // it exits, and a plain `open` in that moment does nothing.
        let relauncher = Process()
        relauncher.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = #"pid="$1"; app="$2"; shift 2; while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done; "#
            + #"if [ $# -gt 0 ]; then exec /usr/bin/open -n "$app" --args "$@"; else exec /usr/bin/open -n "$app"; fi"#
        relauncher.arguments = ["-c", script, "sh", String(getpid()), bundle.path] + arguments
        do {
            try relauncher.run()
        } catch {
            log.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        NSApp.terminate(nil)
        return true
    }

    /// What holds a handover to a newer copy (a conversion or its cleanup, Clean
    /// Keyboard): the same decision that holds an update's restart.
    static var holdsQuit: @MainActor () -> Bool = { false }

    /// The newer copy's side: asks the older copies to hand over and waits for them.
    private static func succeed(_ older: [NSRunningApplication]) async -> Bool {
        let me = getpid()
        let byPid = Dictionary(older.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        let center = DistributedNotificationCenter.default()
        let succession = Succession(world: Succession.World(
            request: { pid in
                log.info("asking older copy \(pid) to hand over")
                center.postNotificationName(handoverRequest, object: String(pid), userInfo: ["from": String(me)],
                                            deliverImmediately: true)
            },
            legacyQuit: { pid in
                log.info("asking older copy \(pid) to quit")
                center.postNotificationName(quitRequest, object: String(pid), userInfo: nil, deliverImmediately: true)
            },
            forceTerminate: { pid in
                log.info("older copy \(pid) didn't quit; ending it")
                byPid[pid]?.forceTerminate()
            },
            isTerminated: { pid in byPid[pid]?.isTerminated ?? true },
            confirmLegacy: { confirmQuittingOlderCopy() },
            pause: { try? await Task.sleep(for: .milliseconds(100)) }))
        let observers = older.map { other in
            center.addObserver(forName: handoverReply, object: String(other.processIdentifier), queue: .main) { note in
                let to = note.userInfo?["to"] as? String
                let answer = (note.userInfo?["answer"] as? String).flatMap(Succession.Answer.init(rawValue:))
                let from = other.processIdentifier
                MainActor.assumeIsolated {
                    guard to == String(me), let answer else { return }
                    succession.heard(answer, from: from)
                }
            }
        }
        defer { observers.forEach(center.removeObserver) }
        return await succession.run(older.map(\.processIdentifier))
    }

    /// Only for an older copy that doesn't answer (1.10.4 and before): quitting it
    /// would stop whatever it's doing, so the user decides.
    private static func confirmQuittingOlderCopy() -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "An older copy of Yihao's Notch is running."
        alert.informativeText = "Quit it and open this version? Anything it's doing, such as a conversion, stops."
        alert.addButton(withTitle: "Quit Older Copy")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static var handOver: HandOver?

    /// The older copy's side.
    private static func listenForRequests() {
        let me = String(getpid())
        let center = DistributedNotificationCenter.default()
        let ours = rank(of: Bundle.main.bundleURL, build: runningBuild)
        let handOver = HandOver(
            successor: { pid in
                // Only a copy that's really running and newer: anything can post this.
                guard let other = NSRunningApplication(processIdentifier: pid), !other.isTerminated,
                      other.bundleIdentifier == Bundle.main.bundleIdentifier, let url = other.bundleURL,
                      rank(of: url, build: nil) > ours
                else { return nil }
                return url
            },
            stillOutranks: { url in rank(of: url, build: nil) > ours },
            holds: { holdsQuit() },
            reply: { pid, answer in
                center.postNotificationName(handoverReply, object: me,
                                            userInfo: ["to": String(pid), "answer": answer.rawValue],
                                            deliverImmediately: true)
            },
            quit: {
                log.info("a newer copy took over; quitting")
                NSApp.terminate(nil)
            },
            quitAndOpen: { url in
                log.info("done; handing over to the newer copy")
                // relaunch quits only once the helper that opens the newer copy is
                // running; otherwise this copy carries on, and tries again.
                return relaunch(opening: url)
            })
        self.handOver = handOver
        center.addObserver(forName: handoverRequest, object: me, queue: .main) { note in
            let from = (note.userInfo?["from"] as? String).flatMap { pid_t($0) }
            MainActor.assumeIsolated {
                guard let from else { return }
                handOver.requested(by: from)
            }
        }
        // The old request, sent only after the user agreed to quit this copy (it
        // didn't answer in time): quit, if a newer copy is really running.
        center.addObserver(forName: quitRequest, object: me, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard outrankedByARunningCopy() else {
                    log.info("ignored a quit request: no newer copy is running")
                    return
                }
                log.info("a newer copy took over; quitting")
                NSApp.terminate(nil)
            }
        }
    }

    /// True if a copy that this one should give way to is running.
    private static func outrankedByARunningCopy() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let ours = rank(of: Bundle.main.bundleURL, build: runningBuild)
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains {
            $0.processIdentifier != getpid() && !$0.isTerminated && rank(of: $0.bundleURL, build: nil) > ours
        }
    }

    /// Orders copies: a copy on a disk image always loses (it disappears when the image
    /// is ejected), then the higher build wins.
    static func rank(of url: URL?, build known: Int?) -> Rank {
        guard let url else { return Rank(installed: false, build: 0) }
        return Rank(installed: !WelcomePermissions.isDiskImagePath(url.path), build: known ?? build(at: url) ?? 0)
    }

    struct Rank: Comparable {
        let installed: Bool
        let build: Int

        static func < (a: Rank, b: Rank) -> Bool {
            a.installed != b.installed ? !a.installed : a.build < b.build
        }
    }

    /// CFBundleVersion as currently on disk, read fresh rather than from the cached
    /// bundle.
    nonisolated static func build(at bundleURL: URL) -> Int? {
        let plist = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) else { return nil }
        return (info["CFBundleVersion"] as? String).flatMap { Int($0) }
    }
}

/// The newer copy's side of taking over from older copies, before anything of its own
/// has started.
@MainActor
final class Succession {
    enum Answer: String {
        /// Quitting now; start once it has gone.
        case quitting
        /// Finishing a conversion or Clean Keyboard first; it opens the newer copy
        /// itself when done, so the newer copy quits.
        case busy
    }

    struct World {
        var request: (pid_t) -> Void
        /// The request copies up to 1.10.4 understand: quit at once.
        var legacyQuit: (pid_t) -> Void
        var forceTerminate: (pid_t) -> Void
        var isTerminated: (pid_t) -> Bool
        /// Asks the user whether to quit an older copy that doesn't answer.
        var confirmLegacy: @MainActor () async -> Bool
        /// A tenth of a second.
        var pause: @MainActor () async -> Void
    }

    /// In pauses: two seconds for an answer, and two for an old copy told to quit
    /// before it's ended by force (as before).
    static let answerWait = 20
    static let legacyGrace = 20

    private let world: World
    private(set) var answers: [pid_t: Answer] = [:]

    init(world: World) { self.world = world }

    func heard(_ answer: Answer, from pid: pid_t) { answers[pid] = answer }

    /// Returns true when this copy should start, false when it should quit.
    func run(_ peers: [pid_t]) async -> Bool {
        peers.forEach(world.request)
        for _ in 0..<Self.answerWait {
            if peers.allSatisfy({ answers[$0] != nil || world.isTerminated($0) }) { break }
            await world.pause()
        }
        if isBusy(peers) { return false }
        let silent = peers.filter { answers[$0] == nil && !world.isTerminated($0) }
        if !silent.isEmpty {
            guard await world.confirmLegacy() else { return false }
            // It may have answered while the question was up.
            if isBusy(peers) { return false }
            let stillSilent = silent.filter { answers[$0] == nil && !world.isTerminated($0) }
            stillSilent.forEach(world.legacyQuit)
            await waitForExit(stillSilent, pauses: Self.legacyGrace)
            for pid in stillSilent where !world.isTerminated(pid) { world.forceTerminate(pid) }
        }
        // Nothing starts while another copy is alive, however long it takes to go: two
        // notches would both catch the keys. A copy that said it's quitting is never
        // ended by force.
        await waitForExit(peers, pauses: nil)
        return true
    }

    private func isBusy(_ peers: [pid_t]) -> Bool {
        peers.contains { answers[$0] == .busy && !world.isTerminated($0) }
    }

    /// `pauses` nil: until they've all gone.
    private func waitForExit(_ peers: [pid_t], pauses: Int?) async {
        var paused = 0
        while !peers.allSatisfy(world.isTerminated) {
            if let pauses, paused >= pauses { return }
            if paused > 0, paused % 300 == 0 { log.info("still waiting for an older copy to quit") }
            await world.pause()
            paused += 1
        }
    }
}

/// The older copy's side: it hands over when asked, but only to a copy that really
/// outranks it, and not in the middle of something that mustn't be cut short. Busy,
/// it says so and, once done, quits and opens the newer copy itself, once.
@MainActor
final class HandOver {
    /// The requesting copy's bundle, if it's running and outranks this one.
    private let successor: (pid_t) -> URL?
    /// Whether a bundle still outranks this copy (it may have been deleted meanwhile).
    private let stillOutranks: (URL) -> Bool
    private let holds: () -> Bool
    private let reply: (pid_t, Succession.Answer) -> Void
    private let quit: () -> Void
    /// False if that couldn't be arranged (this copy is still running).
    private let quitAndOpen: (URL) -> Bool
    /// nil: the caller calls `tick()` (tests).
    private let recheck: Duration?
    /// The copy to open once the work in progress is done.
    private(set) var pending: URL?

    init(successor: @escaping (pid_t) -> URL?, stillOutranks: @escaping (URL) -> Bool,
         holds: @escaping () -> Bool, reply: @escaping (pid_t, Succession.Answer) -> Void,
         quit: @escaping () -> Void, quitAndOpen: @escaping (URL) -> Bool, recheck: Duration? = .seconds(1)) {
        self.successor = successor
        self.stillOutranks = stillOutranks
        self.holds = holds
        self.reply = reply
        self.quit = quit
        self.quitAndOpen = quitAndOpen
        self.recheck = recheck
    }

    func requested(by pid: pid_t) {
        guard let url = successor(pid) else {
            log.info("ignored a handover request: no newer copy is running")
            return
        }
        if pending != nil {
            // Already waiting: the latest copy to ask is the one opened.
            reply(pid, .busy)
            pending = url
            return
        }
        guard holds() else {
            reply(pid, .quitting)
            return quit()
        }
        log.info("a newer copy asked to take over; handing over once the work in progress is done")
        reply(pid, .busy)
        pending = url
        guard let recheck else { return }
        Task {
            while pending != nil {
                try? await Task.sleep(for: recheck)
                tick()
            }
        }
    }

    /// Rechecks to wait after a hand-over that couldn't be started: 30 s.
    static let retryAfter = 30
    private var waitBeforeRetry = 0

    func tick() {
        guard let url = pending, !holds() else { return }
        if waitBeforeRetry > 0 {
            waitBeforeRetry -= 1
            return
        }
        guard stillOutranks(url) else {
            pending = nil
            log.info("the newer copy has gone; carrying on")
            return
        }
        guard quitAndOpen(url) else {
            log.error("couldn't hand over to the newer copy; carrying on, and trying again shortly")
            waitBeforeRetry = Self.retryAfter
            return
        }
        pending = nil
    }
}
