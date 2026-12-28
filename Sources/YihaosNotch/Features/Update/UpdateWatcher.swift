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
        /// Whether a process of this user runs the app at this place.
        var isRunning: (URL) -> Bool
        /// Whether any other copy of the app is running.
        var othersRun: () -> Bool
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
        /// `hasPID` is false when macOS named no process. That alone says nothing about whether it
        /// runs; `isTerminated` is macOS's own word that it ran and has ended.
        case opened(hasPID: Bool, isTerminated: () -> Bool)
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
        guard world.program(attempt.appURL) == attempt.new.program else {
            // Somebody put another copy there meanwhile: opened, but not looked after.
            _ = await open(attempt.appURL)
            return .left(.replaced)
        }
        attempt.phase = .opening
        try? records.write(attempt)
        // One from before the restart: the new version opened by hand while this one was busy.
        records.clearReport()

        var opened: Opened?
        world.open(attempt.appURL) { opened = $0 }
        let start = world.now()
        /// The new version was seen running.
        var seen = false
        /// It left the running to another copy, which may open it later: never put back.
        var gaveWay = false
        var goneSince: Double?
        while true {
            guard records.attempt?.id == attempt.id else { return superseded() }
            let isRunning = world.isRunning(attempt.appURL)
            if isRunning { seen = true }
            let othersRun = !isRunning && world.othersRun()
            // Read after looking at what runs: a report made just before it ended is found.
            switch records.report(on: attempt) {
            case .started:
                settle()
                return .accepted
            case .quit: return .left(.quit)
            case .gaveWay: gaveWay = true
            case nil: break
            }
            let elapsed = world.now() - start
            guard elapsed < Self.observation else { return .left(.stillWaiting) }

            var didEnd = false
            if !isRunning, !othersRun, !gaveWay {
                switch opened {
                case .refused: didEnd = true
                case .opened(let hasPID, let isTerminated): didEnd = seen || hasPID || isTerminated()
                case nil: didEnd = seen
                }
                if !didEnd, elapsed > Self.answer { return .left(.unknown) }
            }
            if didEnd {
                let since = goneSince ?? world.now()
                goneSince = since
                if world.now() - since >= Self.settling { return await putBack() }
            } else {
                goneSince = nil
            }
            await world.pause(elapsed < 30 ? 0.25 : 1)
        }
    }

    private func putBack() async -> Ending {
        // Both are looked at again: this is the only step that can't be left for later.
        guard world.program(attempt.appURL) == attempt.new.program,
              world.program(attempt.previousURL) == attempt.old.program else { return .left(.replaced) }
        log.error("version \(self.attempt.new.version, privacy: .public) didn't start; putting \(self.attempt.old.version, privacy: .public) back")
        attempt.phase = .restoring
        try? records.write(attempt)
        let failed = AppVersion(attempt.new.version)
        do {
            try world.putBack(attempt)
        } catch {
            log.fault("couldn't put it back: \(String(describing: error), privacy: .public)")
            // Where it was kept is only temporary.
            let place = (try? world.keepForGood(attempt)) ?? attempt.previousURL
            if let failed { world.note(UpdateNotice(failed: failed, keptAt: place.path)) }
            records.clear()
            if place != attempt.previousURL { world.deleteKept(attempt) }
            _ = await open(place)
            return .runsFrom(place.path)
        }
        if let failed { world.note(UpdateNotice(failed: failed)) }
        settle()
        _ = await open(attempt.appURL)
        return .restored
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
        records.clear()
    }
}

// MARK: - The process

extension UpdateWatcher {
    /// Followed by the attempt's identifier, and any development flags to open the app with.
    nonisolated static let flag = "--watch-update"
    private nonisolated static let ready: UInt8 = 0x2B

    static var isAsked: Bool { CommandLine.arguments.dropFirst().first == flag }

    /// Starts the watcher from where the previous version is kept, and waits until it says it's
    /// ready. False if it doesn't: then this copy mustn't quit.
    static func start(_ attempt: UpdateAttempt, arguments: [String]) -> Bool {
        guard attempt.isIntact, let program = ProgramFile.path(in: attempt.previousURL) else {
            log.error("the previous version is gone; nothing to watch the restart with")
            return false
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
            return false
        }
        // Usually a few hundredths of a second.
        var waiting = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&waiting, 1, 5_000) == 1, read(waiting.fd, &byte, 1) == 1, byte == ready else {
            log.error("the watcher didn't get ready")
            // It does nothing before this copy quits, so it can be ended at any point.
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return false
        }
        return true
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

    /// Whether the watcher of `attempt` is at work: it runs from where the previous version is.
    nonisolated static func isRunning(_ attempt: UpdateAttempt) -> Bool { isRunning(attempt.previousURL) }

    /// Whether a process of this user runs the app at `bundle`, as the kernel has it.
    nonisolated static func isRunning(_ bundle: URL) -> Bool {
        guard let path = ProgramFile.path(in: bundle), let real = realpath(path, nil) else { return false }
        defer { free(real) }
        let wanted = String(cString: real)
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(max(0, found))).contains { pid in
            guard pid > 0, pid != getpid(), proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
                  strcmp(buffer, wanted) == 0 else { return false }
            // Someone else's copy, or one that has ended and is still listed, doesn't count.
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
                && info.pbi_uid == getuid() && info.pbi_status != UInt32(SZOMB)
        }
    }

    /// Where a previous version goes that couldn't be put back.
    nonisolated static let lastingFolder = URL.applicationSupportDirectory
        .appending(path: "YihaosNotch/Previous Version", directoryHint: .isDirectory)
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
                    if let error { log.error("opening the app: \(error.localizedDescription, privacy: .public)") }
                    Task { @MainActor in
                        guard error == nil, let copy else { return done(.refused) }
                        done(.opened(hasPID: copy.processIdentifier > 0, isTerminated: { copy.isTerminated }))
                    }
                }
            },
            isRunning: { UpdateWatcher.isRunning($0) },
            othersRun: {
                NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                    .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
            },
            program: { ProgramFile(of: $0) },
            putBack: { attempt in
                _ = try UpdateInstaller.putInPlace(attempt.previousURL, at: attempt.appURL,
                                                   backup: URL(fileURLWithPath: attempt.folder).appendingPathComponent("failed"))
                LSRegisterURL(attempt.appURL as CFURL, true)
            },
            keepForGood: { try UpdateInstaller.keepForGood($0.previousURL) },
            deleteKept: { $0.deleteKept() },
            note: { $0.save(in: .standard) },
            now: { ProcessInfo.processInfo.systemUptime },
            pause: { try? await Task.sleep(for: .seconds($0)) })
    }
}
