import AppKit
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Updater")

/// Looks after the first start of an update, and puts the previous version back if the new
/// one definitely didn't start.
///
/// It's the previous version's own program, run once more from where it's kept, without a
/// window or a notch (see `Main`). It opens the new version when the old copy has quit, waits
/// for its report, and ends. Time alone never makes it put anything back, and it does so once
/// at most: it doesn't look after the version it put back.
@MainActor
final class UpdateWatcher {
    /// What the watcher asks macOS and the disk; tests pass their own.
    struct World {
        /// The copy that installed the update.
        var oldIsRunning: () -> Bool
        /// Opens an app afresh, and says how that went, if macOS ever does.
        var open: (URL, @escaping @MainActor (Opened) -> Void) -> Void
        /// Which processes of this user run the app at this place; nil if that can't be told.
        var running: (URL) -> Set<Launch>?
        /// Whether any other copy of the app is running.
        var othersRun: () -> Bool
        /// Whether there's anything at this place.
        var isThere: (URL) -> Bool
        var program: (URL) -> ProgramFile?
        /// Exchanges the two versions.
        var putBack: (UpdateAttempt) throws -> Void
        /// Moves the previous version to a lasting place, and says where.
        var keepForGood: (UpdateAttempt) throws -> URL
        var deleteKept: (UpdateAttempt) -> Void
        var note: (UpdateNotice) -> Void
        /// Seconds, from any start.
        var now: () -> Double
        var pause: (Double) async -> Void
    }

    enum Opened {
        case refused
        /// `isTerminated` is macOS's own word that what it opened has ended. A process identifier
        /// says nothing about that, whether there is one or not.
        case opened(isTerminated: () -> Bool)
    }

    /// What there is to see at one moment.
    private struct Look {
        var running: Set<Launch>?
        var othersRun: Bool
        var reports: [Launch: UpdateReport.Outcome]

        /// Known for certain, not just that nothing was found.
        var isQuiet: Bool { running == [] && !othersRun }
        func has(_ outcome: UpdateReport.Outcome) -> Bool { reports.values.contains(outcome) }
        /// (One that couldn't tell when it started gives its number only.)
        func hasReport(from launch: Launch) -> Bool { reports[launch] != nil || reports[Launch(pid: launch.pid, started: 0)] != nil }
    }

    enum Ending: Equatable {
        case accepted
        case restored
        /// Couldn't be put back; it runs from this place.
        case runsFrom(String)
        case left(Reason)
    }

    /// Why the new version was left alone without having said it started.
    enum Reason: Equatable {
        /// It was quit, or never answered for all that time while it (or another copy) ran.
        case quit, stillWaiting
        /// macOS never said whether it opened, and nothing shows that it did.
        case unknown
        /// Something else is in its place, or a later update has begun.
        case replaced, superseded
        /// The old copy didn't quit.
        case oldStayed
    }

    /// In seconds. `observation` is the longest it stays; `answer` is how long macOS has to say
    /// that it opened the app; `settling` is how long the app must have been gone, for a last
    /// report to be found, or for a logout to end the watcher as well.
    static let observation: Double = 600
    static let answer: Double = 60
    static let settling: Double = 3

    private let records: UpdateRecords
    private var attempt: UpdateAttempt
    private let world: World
    /// Every process of the new version that was seen running, each with its own end.
    private var seen: Set<Launch> = []
    /// What macOS said about opening it.
    private var opened: Opened?

    init(_ attempt: UpdateAttempt, records: UpdateRecords, world: World) {
        self.attempt = attempt
        self.records = records
        self.world = world
    }

    func run() async -> Ending {
        let waiting = world.now()
        while world.oldIsRunning() {
            guard world.now() - waiting < Self.observation else { return .left(.oldStayed) }
            await world.pause(0.1)
        }
        guard records.attempt?.id == attempt.id else { return superseded() }
        let there = world.program(attempt.appURL)
        guard there == attempt.new.program else {
            // No program: it was taken away since it was put there.
            if there == nil { return await runKept() }
            // Somebody put another copy there meanwhile: opened, but not looked after.
            _ = await open(attempt.appURL)
            return .left(.replaced)
        }
        attempt.phase = .opening
        try? records.write(attempt)
        // Those from before the restart: the new version opened by hand while this one was busy.
        records.clearReports(on: attempt)

        world.open(attempt.appURL) { self.opened = $0 }
        let start = world.now()
        var goneSince: Double?
        while true {
            guard records.attempt?.id == attempt.id else { return superseded() }
            let now = look()
            if now.has(.started) {
                settle()
                return .accepted
            }
            if now.isQuiet, now.has(.quit) { return .left(.quit) }
            let elapsed = world.now() - start
            guard elapsed < Self.observation else { return .left(.stillWaiting) }

            if hasFailed(now) {
                let since = goneSince ?? world.now()
                goneSince = since
                if world.now() - since >= Self.settling {
                    if let ending = await putBack() { return ending }
                    goneSince = nil
                }
            } else {
                goneSince = nil
                if elapsed > Self.answer, !now.othersRun, seen.isEmpty, now.reports.isEmpty { return .left(.unknown) }
            }
            await world.pause(elapsed < 30 ? 0.25 : 1)
        }
    }

    /// Reports are read last: one made just before its process ended is found.
    private func look() -> Look {
        let running = world.running(attempt.appURL)
        seen.formUnion(running ?? [])
        return Look(running: running, othersRun: world.othersRun(), reports: records.reports(on: attempt))
    }

    /// Nothing runs, and one launch is known to have ended without a word, or never to have
    /// begun. One that gave way isn't such a launch, but the one it gave way to may be.
    private func hasFailed(_ now: Look) -> Bool {
        guard now.isQuiet, !now.has(.started), !now.has(.quit) else { return false }
        if seen.contains(where: { !now.hasReport(from: $0) }) { return true }
        // Too quick to be seen: then only macOS can tell, and only if no other launch was there
        // to be confused with it.
        guard seen.isEmpty, now.reports.isEmpty else { return false }
        return switch opened {
        case .refused: true
        case .opened(let isTerminated): isTerminated()
        case nil: false
        }
    }

    /// Nil if it turns out, at the last moment, that it isn't over.
    private func putBack() async -> Ending? {
        guard records.attempt?.id == attempt.id else { return superseded() }
        attempt.phase = .restoring
        try? records.write(attempt)
        // Everything is looked at again: this is the only step that can't be left for later.
        guard hasFailed(look()) else {
            attempt.phase = .opening
            try? records.write(attempt)
            return nil
        }
        let there = world.program(attempt.appURL)
        // (An app that's gone altogether was put in the Bin.)
        if there == nil, world.isThere(attempt.appURL) { return await runKept() }
        guard there == attempt.new.program, world.program(attempt.previousURL) == attempt.old.program else { return .left(.replaced) }
        log.error("version \(self.attempt.new.version, privacy: .public) didn't start; putting \(self.attempt.old.version, privacy: .public) back")
        do {
            try world.putBack(attempt)
        } catch {
            log.fault("couldn't put it back: \(String(describing: error), privacy: .public)")
            return await runKept()
        }
        if let failed = AppVersion(attempt.new.version) { world.note(UpdateNotice(failed: failed)) }
        settle()
        _ = await open(attempt.appURL)
        return .restored
    }

    /// Nothing is exchanged: the previous version runs from where it's kept, and says so.
    private func runKept() async -> Ending {
        guard world.program(attempt.previousURL) == attempt.old.program else { return .left(.replaced) }
        // Where it was kept is only temporary.
        let place = (try? world.keepForGood(attempt)) ?? attempt.previousURL
        log.error("version \(self.attempt.new.version, privacy: .public) can't be used; opening \(place.path, privacy: .public)")
        if let failed = AppVersion(attempt.new.version) { world.note(UpdateNotice(failed: failed, keptAt: place.path)) }
        records.clear(attempt)
        if place != attempt.previousURL { world.deleteKept(attempt) }
        _ = await open(place)
        return .runsFrom(place.path)
    }

    /// Opens an app and waits for macOS to say so, for a while.
    private func open(_ app: URL) async -> Opened? {
        var opened: Opened?
        world.open(app) { opened = $0 }
        let start = world.now()
        while opened == nil, world.now() - start < Self.answer { await world.pause(0.1) }
        if case .refused = opened { log.fault("macOS didn't open \(app.path, privacy: .public)") }
        return opened
    }

    /// Another attempt has begun, or this one was tidied up by the version it installed.
    private func superseded() -> Ending {
        if records.attempt != nil { world.deleteKept(attempt) }
        return .left(.superseded)
    }

    private func settle() {
        world.deleteKept(attempt)
        records.clear(attempt)
    }
}

// MARK: - The process

extension UpdateWatcher {
    /// Followed by the attempt's identifier, and any development flags to open the app with.
    nonisolated static let flag = "--watch-update"
    private nonisolated static let ready: UInt8 = 0x2B

    static var isAsked: Bool { CommandLine.arguments.dropFirst().first == flag }

    /// Starts the watcher from where the previous version is kept, and waits until it says it's
    /// ready, for `limit` seconds. Returns what ends it again, for a restart that's put off after
    /// all; nil if it didn't get ready: then this copy mustn't quit.
    ///
    /// None of it on the main thread, where Settings goes on.
    nonisolated static func start(_ attempt: UpdateAttempt, arguments: [String],
                                  limit: Double = 5) async -> (@Sendable () -> Void)? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: startAndWait(attempt, arguments: arguments, limit: limit))
            }
        }
    }

    private nonisolated static func startAndWait(_ attempt: UpdateAttempt, arguments: [String],
                                                 limit: Double) -> (@Sendable () -> Void)? {
        guard attempt.isIntact, let program = ProgramFile.path(in: attempt.previousURL) else {
            log.error("the previous version is gone; nothing to watch the restart with")
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = [flag, attempt.id.uuidString] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            log.error("the watcher didn't start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // It does nothing before this copy quits, so it can be ended at any point until then.
        let end: @Sendable () -> Void = { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        // Usually a few hundredths of a second.
        var waiting = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&waiting, 1, Int32(limit * 1000)) == 1, read(waiting.fd, &byte, 1) == 1, byte == ready else {
            log.error("the watcher didn't get ready")
            end()
            return nil
        }
        return end
    }

    /// The whole life of the watcher's process.
    static func main() -> Never {
        let old = getppid()
        let arguments = Array(CommandLine.arguments.dropFirst(3))
        let records = UpdateRecords.standard
        guard let attempt = records.attempt, attempt.id.uuidString == CommandLine.arguments.dropFirst(2).first,
              attempt.previousURL.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath(), old > 1
        else { exit(1) }
        withUnsafePointer(to: ready) { _ = write(STDOUT_FILENO, $0, 1) }
        close(STDOUT_FILENO)
        Task {
            let watcher = UpdateWatcher(attempt, records: records, world: .live(old: old, arguments: arguments))
            let ending = await watcher.run()
            log.info("watching the update ended: \(String(describing: ending), privacy: .public)")
            exit(0)
        }
        // A run loop: macOS's list of running apps is kept up to date by it.
        while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    /// Whether a process of this user runs the app at `bundle`, or that can't be told. (A
    /// watcher runs from where the previous version is kept.)
    nonisolated static func mayRun(_ bundle: URL) -> Bool { running(bundle)?.isEmpty != true }

    /// The processes of this user that run the app at `bundle`, as the kernel has it, and nil if
    /// it doesn't say, or not about all of them. `list` is all there are, but in tests.
    nonisolated static func running(_ bundle: URL, list: () -> [pid_t]? = allProcesses) -> Set<Launch>? {
        guard FileManager.default.fileExists(atPath: bundle.path) else { return [] }
        guard let path = ProgramFile.path(in: bundle) else { return nil }
        guard let real = realpath(path, nil) else { return errno == ENOENT ? [] : nil }
        defer { free(real) }
        guard let pids = list() else { return nil }
        var launches: Set<Launch> = []
        var isComplete = true
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids where pid > 0 && pid != getpid() {
            guard let info = Launch.info(pid) else {
                // Ended meanwhile, or somebody else's.
                if errno != ESRCH, errno != EPERM { isComplete = false }
                continue
            }
            // Someone else's copy, or one that has ended and is still listed, doesn't count.
            guard info.pbi_uid == getuid(), info.pbi_status != UInt32(SZOMB) else { continue }
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
                if strcmp(buffer, real) == 0 { launches.insert(Launch(pid: pid, started: Launch.began(info))) }
            } else if errno != ESRCH, errno != ENOENT {
                // (ENOENT: its program was deleted, and this one is there.)
                isComplete = false
            }
        }
        return launches.isEmpty && !isComplete ? nil : launches
    }

    nonisolated static func allProcesses() -> [pid_t]? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        // Some more, for any started between the two calls. All used: there may be others.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard found > 0, found < pids.count else { return nil }
        return Array(pids.prefix(Int(found)))
    }
}

extension UpdateWatcher.World {
    /// `old`: the copy that started the watcher, whose end makes this process an orphan.
    static func live(old: pid_t, arguments: [String]) -> Self {
        Self(
            oldIsRunning: { getppid() == old },
            open: { app, done in
                let configuration = NSWorkspace.OpenConfiguration()
                // macOS lists the old copy for a moment after it has quit; without this, opening
                // the app in that moment does nothing.
                configuration.createsNewApplicationInstance = true
                configuration.activates = false
                configuration.addsToRecentItems = false
                configuration.arguments = arguments
                NSWorkspace.shared.openApplication(at: app, configuration: configuration) { copy, error in
                    if let error { log.error("opening the app: \(String(describing: error), privacy: .public)") }
                    // Running out of time isn't a refusal: it may be on its way.
                    let isUnclear = error.map { Self.isTimeout($0 as NSError) } ?? (copy == nil)
                    Task { @MainActor in
                        if let copy { return done(.opened(isTerminated: { copy.isTerminated })) }
                        done(isUnclear ? .opened(isTerminated: { false }) : .refused)
                    }
                }
            },
            running: { UpdateWatcher.running($0) },
            othersRun: {
                NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                    .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
            },
            isThere: { FileManager.default.fileExists(atPath: $0.path) },
            program: { ProgramFile(of: $0) },
            putBack: { attempt in
                _ = try UpdateInstaller.putInPlace(attempt.previousURL, at: attempt.appURL,
                                                   backup: URL(fileURLWithPath: attempt.folder).appendingPathComponent("failed"))
                LSRegisterURL(attempt.appURL as CFURL, true)
            },
            keepForGood: { try KeptVersions.standard.keep($0.previousURL, of: $0) },
            deleteKept: { $0.deleteKept() },
            note: { $0.save(in: .standard) },
            now: { ProcessInfo.processInfo.systemUptime },
            pause: { try? await Task.sleep(for: .seconds($0)) })
    }

    nonisolated static func isTimeout(_ error: NSError) -> Bool {
        if error.domain == NSOSStatusErrorDomain, error.code == errAETimeout { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isTimeout) ?? false
    }
}
