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
    private static let quitRequest = Notification.Name("com.yihao.YihaosNotch.quitRequest")
    /// An older copy's answer to a quit request: it will quit once its work is done.
    private static let busyReply = Notification.Name("com.yihao.YihaosNotch.quitDeferred")

    /// The build this process was started from (the bundle on disk may since have been
    /// replaced by an update).
    private static let runningBuild = build(at: Bundle.main.bundleURL) ?? 0

    /// Call first thing at launch. Returns false if another copy should carry on
    /// instead, in which case this one has passed the launch on to it and must quit.
    ///
    /// A launch with arguments is a developer's test copy, which runs beside the
    /// installed app; Finder, the Dock and login never pass any.
    static func claim() -> Bool {
        _ = runningBuild
        listenForQuitRequests()
        guard CommandLine.arguments.count == 1, let bundleID = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
        guard !others.isEmpty else { return true }

        let ours = rank(of: Bundle.main.bundleURL, build: runningBuild)
        let me = NSRunningApplication.current
        // A tie goes to the copy that started first (opening the app again shows its
        // Settings, as it always has), and the lower pid if they started together, so
        // two copies launched at once never both bow out.
        func outranksUs(_ other: NSRunningApplication) -> Bool {
            let theirs = rank(of: other.bundleURL, build: nil)
            if theirs != ours { return theirs > ours }
            let (a, b) = (other.launchDate ?? .distantPast, me.launchDate ?? .distantPast)
            return a != b ? a < b : other.processIdentifier < me.processIdentifier
        }
        if let winner = others.first(where: outranksUs), let url = winner.bundleURL {
            log.info("another copy is running and is as new; handing over to it")
            // Opening the running copy's own bundle reaches that process (as a reopen).
            NSWorkspace.shared.open(url)
            return false
        }
        // Copies that tie with this one but started later bow out by themselves.
        for other in others where rank(of: other.bundleURL, build: nil) < ours { retire(other) }
        return true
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
    static func relaunch(arguments: [String] = []) -> Bool {
        // A shell waits for this process to exit, then opens the bundle. The pid, path
        // and arguments are passed as arguments, never pasted into the script.
        // `open -n`: LaunchServices still lists this copy as running for a moment after
        // it exits, and a plain `open` in that moment does nothing.
        let relauncher = Process()
        relauncher.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = #"pid="$1"; app="$2"; shift 2; while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done; "#
            + #"if [ $# -gt 0 ]; then exec /usr/bin/open -n "$app" --args "$@"; else exec /usr/bin/open -n "$app"; fi"#
        relauncher.arguments = ["-c", script, "sh", String(getpid()), Bundle.main.bundleURL.path] + arguments
        do {
            try relauncher.run()
        } catch {
            log.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        NSApp.terminate(nil)
        return true
    }

    /// What holds a quit requested by a newer copy (a conversion or its cleanup, Clean
    /// Keyboard): the same decision that holds an update's restart.
    static var holdsQuit: @MainActor () -> Bool = { false }

    /// Asks an older copy to quit, and makes sure it does: copies from before 1.3.2
    /// don't listen for the request. One that's finishing a conversion says so every
    /// second, and is left to quit when it's done.
    private static func retire(_ other: NSRunningApplication) {
        log.info("asking older copy \(other.processIdentifier) to quit")
        let watch = Retirement(isTerminated: { other.isTerminated }, forceTerminate: {
            log.info("older copy \(other.processIdentifier) didn't quit; ending it")
            other.forceTerminate()
        })
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: busyReply, object: String(other.processIdentifier), queue: .main
        ) { _ in
            MainActor.assumeIsolated { watch.heardBusy() }
        }
        DistributedNotificationCenter.default().postNotificationName(
            quitRequest, object: String(other.processIdentifier), userInfo: nil, deliverImmediately: true)
        Task {
            await watch.run()
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    private static var handOver: HandOver?

    private static func listenForQuitRequests() {
        let me = String(getpid())
        let handOver = HandOver(
            outranked: { outrankedByARunningCopy() },
            holds: { holdsQuit() },
            replyBusy: {
                DistributedNotificationCenter.default().postNotificationName(
                    busyReply, object: me, userInfo: nil, deliverImmediately: true)
            },
            quit: {
                log.info("a newer copy took over; quitting")
                NSApp.terminate(nil)
            })
        self.handOver = handOver
        DistributedNotificationCenter.default().addObserver(
            forName: quitRequest, object: me, queue: .main
        ) { _ in
            MainActor.assumeIsolated { handOver.requested() }
        }
    }

    /// True if a copy that this one should give way to is running. A quit request
    /// comes as a notification any process could post; only one that a newer copy
    /// could have sent is followed.
    private static func outrankedByARunningCopy() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let ours = rank(of: Bundle.main.bundleURL, build: runningBuild)
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains {
            $0.processIdentifier != getpid() && !$0.isTerminated && rank(of: $0.bundleURL, build: nil) > ours
        }
    }

    /// Orders copies: a copy on a disk image always loses (it disappears when the image
    /// is ejected), then the higher build wins.
    private static func rank(of url: URL?, build known: Int?) -> Rank {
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

/// The older copy's side of handing over to a newer one: it quits when asked, but only
/// if a copy that outranks it is really running, and not in the middle of something
/// that mustn't be cut short. Meanwhile it tells the newer copy it's busy, every
/// `recheck`, so that copy doesn't end it by force.
@MainActor
final class HandOver {
    private let outranked: () -> Bool
    private let holds: () -> Bool
    private let replyBusy: () -> Void
    private let quit: () -> Void
    /// nil: the caller calls `tick()` (tests).
    private let recheck: Duration?
    /// Asked, and waiting for the work in progress.
    private(set) var isWaiting = false

    init(outranked: @escaping () -> Bool, holds: @escaping () -> Bool, replyBusy: @escaping () -> Void,
         quit: @escaping () -> Void, recheck: Duration? = .seconds(1)) {
        self.outranked = outranked
        self.holds = holds
        self.replyBusy = replyBusy
        self.quit = quit
        self.recheck = recheck
    }

    func requested() {
        guard !isWaiting else { return }
        guard outranked() else {
            log.info("ignored a quit request: no newer copy is running")
            return
        }
        guard holds() else { return quit() }
        log.info("a newer copy took over; quitting once the work in progress is done")
        isWaiting = true
        replyBusy()
        guard let recheck else { return }
        Task {
            while isWaiting {
                try? await Task.sleep(for: recheck)
                tick()
            }
        }
    }

    /// Still busy: says so again. Done: quits, unless the newer copy has been quit
    /// meanwhile, in which case this one carries on.
    func tick() {
        guard isWaiting else { return }
        if holds() { return replyBusy() }
        isWaiting = false
        if outranked() { quit() }
    }
}

/// The newer copy's side: once it has asked an older copy to quit, it ends that copy
/// by force if it's still running and hasn't said it's busy for `grace` (copies from
/// before 1.3.2 never answer).
@MainActor
final class Retirement {
    private let isTerminated: () -> Bool
    private let forceTerminate: () -> Void
    private let grace: Duration
    private let now: () -> ContinuousClock.Instant
    private var lastHeard: ContinuousClock.Instant

    init(isTerminated: @escaping () -> Bool, forceTerminate: @escaping () -> Void,
         grace: Duration = .seconds(2), now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.isTerminated = isTerminated
        self.forceTerminate = forceTerminate
        self.grace = grace
        self.now = now
        lastHeard = now()
    }

    func heardBusy() { lastHeard = now() }

    /// True once the older copy has gone, or has been ended.
    func tick() -> Bool {
        if isTerminated() { return true }
        guard now() - lastHeard >= grace else { return false }
        forceTerminate()
        return true
    }

    func run(poll: Duration = .milliseconds(250)) async {
        while !tick() {
            try? await Task.sleep(for: poll)
        }
    }
}
