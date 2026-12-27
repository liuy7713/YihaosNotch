import AppKit
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// Quitting an app a conversion launched, when a stop comes before it opened
/// anything: only that very run of it, and only when nothing shows in it.
extension IWorkAutomation {
    /// One run of an app: a pid can be reused, a pid and its start time can't.
    struct Instance: Equatable {
        let pid: pid_t
        let started: Date?
    }

    /// What `quitIfUntouched` looks at and does; tests pass fakes.
    struct Leaving {
        /// The app's running processes.
        var running: (ConvertApp) -> [Instance]
        /// Whether the process has a window (a document, an open panel); nil if that
        /// can't be told.
        var hasWindows: (pid_t) -> Bool?
        /// Whether the process has finished launching. Until then it can't take a quit
        /// (it isn't answering Apple events yet) and the hide it was launched with may
        /// not have happened.
        var finishedLaunching: (pid_t) -> Bool = { _ in true }
        /// Asks that very run to quit; whether the request went out.
        var terminate: (Instance) -> Bool
        /// Between looks while waiting for the app; not cut short by cancellation.
        var pause: () async -> Void = {}
        /// Opens the app, without activating it; the run it reached, if known.
        var launch: (URL) async -> Instance? = { _ in nil }
        var now: () -> Date = { .now }

        static var live: Leaving {
            Leaving(
                running: { app in
                    app.bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
                        .filter { !$0.isTerminated }
                        .map { Instance(pid: $0.processIdentifier, started: $0.launchDate) }
                },
                hasWindows: { pid in
                    // Still hidden as it was started: nothing shows, whatever it has
                    // (iWork apps open a document chooser when launched). Someone who
                    // opened a document in it meanwhile brought it to the front.
                    if NSRunningApplication(processIdentifier: pid)?.isHidden == true { return false }
                    // Reading the window list needs no permission (only titles would).
                    guard let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]
                    else { return nil }
                    return windows.contains { window in
                        guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                              (window[kCGWindowLayer as String] as? Int) == 0,
                              let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
                        else { return false }
                        // Not the tiny helper windows some apps keep offscreen.
                        return (bounds["Width"] ?? 0) >= 100 && (bounds["Height"] ?? 0) >= 100
                    }
                },
                finishedLaunching: { pid in
                    NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == true
                },
                terminate: { instance in
                    guard let running = NSRunningApplication(processIdentifier: instance.pid),
                          running.launchDate == instance.started
                    else { return false }
                    return running.terminate()
                },
                pause: {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { done.resume() }
                    }
                },
                launch: { url in
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = false
                    configuration.hides = true
                    configuration.addsToRecentItems = false
                    configuration.createsNewApplicationInstance = false
                    guard let running = try? await NSWorkspace.shared.openApplication(at: url,
                                                                                    configuration: configuration)
                    else { return nil }
                    return Instance(pid: running.processIdentifier, started: running.launchDate)
                })
        }
    }

    /// Launches the app and returns the run this launch started. Nil when ownership
    /// is uncertain: the launch failed, or reached a run that had started before it
    /// (the user opened the app just before), so nothing is ever quit for it.
    nonisolated(nonsending) static func launchOwned(at appURL: URL, leaving: Leaving = .live) async -> Instance? {
        let asked = leaving.now()
        guard let instance = await leaving.launch(appURL), let started = instance.started, started >= asked
        else { return nil }
        return instance
    }

    /// Quits the run of the app this conversion launched, before it opened anything for
    /// it, when nothing shows in it: no document someone opened while macOS asked to
    /// allow control. Only that very process: if it has gone, or the app running now
    /// is another run of it (quit and reopened meanwhile), or its windows can't be
    /// told, it's left alone. Looks without Apple events, which may be what was
    /// refused. A Stop can come before the app has finished launching, when it can't
    /// take a quit yet: it waits for that (looking again each time), up to
    /// `quitTries` looks, and asks once the request can go out. Returns whether it
    /// asked.
    @discardableResult
    nonisolated(nonsending) static func quitIfUntouched(_ app: ConvertApp, launched: Instance,
                                                        leaving: Leaving = .live) async -> Bool {
        for attempt in 0..<quitTries {
            if attempt > 0 { await leaving.pause() }
            guard await ConvertApp.isSeen(pause: leaving.pause, { leaving.running(app).contains(launched) }) else {
                log.notice("\(app.name, privacy: .public) launched for converting has gone")
                return false
            }
            guard leaving.hasWindows(launched.pid) == false else {
                log.notice("\(app.name, privacy: .public) launched for converting shows a window: left open")
                return false
            }
            if leaving.finishedLaunching(launched.pid), leaving.terminate(launched) {
                log.notice("\(app.name, privacy: .public) launched for converting asked to quit (look \(attempt + 1))")
                return true
            }
        }
        log.error("\(app.name, privacy: .public) launched for converting didn't take a quit")
        return false
    }

    /// Looks while waiting for a launching app to take a quit: 30 s at the live pause.
    static let quitTries = 120
}
