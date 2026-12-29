import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Updater")

/// Looks for a newer release on GitHub once a day (or when asked), and installs it
/// when the user clicks Update. Checking is one request to GitHub's API; nothing about
/// the user is sent.
@MainActor
@Observable
final class UpdateService {
    enum State: Equatable {
        /// Not checked since launch.
        case idle
        case checking
        case upToDate
        case available(Release)
        case installing
        /// Installed; the restart waits for what's going on (`waitingFor`).
        case waitingToRestart(AppVersion)
        /// Installed, but the copy that restarts it couldn't be started: Settings
        /// offers to try again.
        case restartFailed(AppVersion)
        /// A check the user asked for couldn't reach GitHub.
        /// `answered` when GitHub did, but not with a release: it's limiting requests, say.
        case checkFailed(answered: Bool)
        /// The install stopped; Settings says why, and what can be done about it.
        case installFailed(Release, UpdateInstaller.Failure)
        /// This version is back after a later one didn't start (see `UpdateWatcher`); `keptAt`
        /// when it couldn't be put back in its place, and runs from there.
        case didntStart(AppVersion, keptAt: String?)
    }

    /// The buttons Settings shows beside the state, in order.
    enum Action: Hashable {
        case whatsNew, update, tryAgain, downloadPage, privacySettings, checkNow, restart
        /// The previous version, kept at this path.
        case showInFinder(String)
    }

    var actions: [Action] {
        switch state {
        case .checking, .installing, .waitingToRestart: []
        case .idle, .upToDate, .checkFailed: [.checkNow]
        case .available: [.whatsNew, .update]
        case .restartFailed: [.restart]
        case .didntStart(_, let keptAt): keptAt.map { [.showInFinder($0), .downloadPage] } ?? [.tryAgain]
        case .installFailed(_, let reason):
            switch reason {
            // Only another release can help.
            case .needsSystem, .otherProcessor, .unknownSystem, .notNewer: [.checkNow]
            case .signature, .noApp, .notWritable, .notInstalled: [.downloadPage, .checkNow]
            case .appManagement: [.privacySettings, .tryAgain]
            case .stranded(let path): [.showInFinder(path), .downloadPage]
            case .download, .checksum, .mount, .swap, .tooSlow, .noSpace, .unexpected: [.downloadPage, .tryAgain]
            }
        }
    }

    private(set) var state: State = .idle
    /// When GitHub last answered, for "Checked at …" in Settings.
    private(set) var lastChecked: Date?

    /// A newer version worth pointing out (the dot on the gear), also after an install that
    /// failed for a reason of this Mac's or the network's.
    var available: Release? {
        switch state {
        case .available(let release): release
        case .installFailed(let release, let reason): reason.isAboutTheRelease ? nil : release
        default: nil
        }
    }

    /// True while an update mustn't start (Clean Keyboard is running).
    @ObservationIgnored var isBusy: () -> Bool = { false }
    /// True while something mustn't be interrupted by the restart that finishes an
    /// update (Clean Keyboard, a conversion or its cleanup), or would be lost with it (what went
    /// wrong with one); the restart waits for it.
    @ObservationIgnored var holdsRestart: () -> Hold? = { nil }

    enum Hold: Equatable {
        case cleanKeyboard, conversion
        /// Only what a Stop or Undo left to do.
        case cleanup
        /// Files that couldn't be converted are still held, or what a conversion said is still to be read.
        case failedFiles, message

        var text: String {
            switch self {
            case .cleanKeyboard: "It restarts once Clean Keyboard is done."
            case .conversion: "It restarts once the conversion is done."
            case .cleanup: "It restarts after file cleanup."
            case .failedFiles: "The notch still holds files that couldn't be converted. It restarts once they're converted or taken out."
            case .message: "The notch has something to say about the last conversion. It restarts once you've closed that."
            }
        }
    }
    /// What the installed update's restart waits for now.
    private(set) var waitingFor: Hold?

    /// Between clicking Update and the restart: nothing else should start a restart
    /// of its own, nor treat the old version as current.
    var isUpdating: Bool {
        switch state {
        case .installing, .waitingToRestart, .restartFailed: true
        default: false
        }
    }

    /// How an update is put in place and the app restarted; tests pass fakes.
    struct Installing {
        /// Why this copy can't replace itself; nil if it can.
        var obstacle: @MainActor () -> UpdateInstaller.Failure?
        /// Returns what the restart is watched with.
        var install: @MainActor (Release) async throws -> UpdateAttempt?
        /// Gets ready what looks after the restart, and returns what calls it off again; nil if
        /// that couldn't be arranged.
        var watch: @MainActor (UpdateAttempt) async -> (@Sendable () -> Void)? = { _ in {} }
        /// Quits and starts the new version; false if that couldn't be arranged. Nil for an
        /// update that was dragged over this copy: there's no previous version to go back to.
        var relaunch: @MainActor (UpdateAttempt?) -> Bool
        /// How often a held restart looks again.
        var recheck: Duration = .seconds(1)
        /// The version of a newer build that has replaced this one on disk (an update
        /// dragged over it); nil if none has.
        var replacedOnDisk: @MainActor () -> AppVersion? = { nil }

        static var live: Installing {
            Installing(
                obstacle: { UpdateInstaller.obstacle() },
                install: { try await UpdateInstaller.install(from: $0.download, sha256: $0.sha256) },
                // A test copy keeps its development flags, so it stays beside the
                // installed app; a normal copy has none.
                watch: { attempt in
                    try? UpdateRecords.standard.write(attempt)
                    return await UpdateWatcher.start(attempt, arguments: Array(CommandLine.arguments.dropFirst()))
                },
                relaunch: { attempt in
                    guard attempt != nil else { return SingleInstance.relaunch(arguments: Array(CommandLine.arguments.dropFirst())) }
                    NSApp.terminate(nil)
                    return true
                },
                replacedOnDisk: { SingleInstance.replacedVersion() })
        }
    }

    @ObservationIgnored private let installing: Installing
    /// Asks GitHub (or the test feed) for the latest release; tests pass a fake.
    typealias Fetch = @MainActor (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private let fetch: Fetch
    /// The update being installed or waiting to restart (tests wait for it). Every
    /// restart goes through `restartWhenFree`, and only one waits at a time.
    @ObservationIgnored private(set) var installTask: Task<Void, Never>?
    /// The installed update, however long its restart waits.
    @ObservationIgnored private var attempt: UpdateAttempt?

    /// Daily checks; follows the setting.
    var automatic = false {
        didSet { automatic ? schedule() : unschedule() }
    }

    static let currentVersion = AppVersion(
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")

    /// Development aid: `--update-feed URL` reads a release description from URL (a
    /// local copy of GitHub's JSON, say) instead of GitHub, accepts its download from
    /// anywhere (the signature check still applies), and checks right after launch.
    @ObservationIgnored private let feed: URL
    @ObservationIgnored private let testFeed: Bool
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    /// This copy's version and the system it's on; tests pass others.
    @ObservationIgnored private let current: AppVersion?
    @ObservationIgnored private let system: String

    private nonisolated static let interval: TimeInterval = 24 * 60 * 60
    private static let lastCheckKey = "lastUpdateCheck"
    /// The newer version the last check found. The release itself isn't kept, only that there
    /// was one, so that the next launch looks again rather than forget it for a day.
    private nonisolated static let foundKey = "updateFound"
    /// A release that turned out to be no good on this Mac, as "version" and the "system" it was
    /// tried on: not pointed out again, until there's another version of either.
    private nonisolated static let refusedKey = "updateRefused"

    private func isRefused(_ release: Release) -> Bool {
        guard let refused = defaults.dictionary(forKey: Self.refusedKey) as? [String: String] else { return false }
        return refused["version"].flatMap(AppVersion.init) == release.version && refused["system"] == system
    }

    nonisolated static func refuse(_ version: AppVersion, system: String, in defaults: UserDefaults) {
        defaults.set(["version": version.description, "system": system], forKey: refusedKey)
        // Nor looked for again at the next launch.
        defaults.removeObject(forKey: foundKey)
    }

    nonisolated static var system: String { ProcessInfo.processInfo.operatingSystemVersionString }

    /// A later version didn't start, and this one is back.
    func show(_ notice: UpdateNotice) {
        guard state == .idle else { return }
        state = .didntStart(notice.failed, keptAt: notice.keptAt)
    }

    /// Whether to look now: once a day, and after a launch when there was something newer.
    nonisolated static func isDue(now: Date, last: Date, justLaunched: Bool, found: String?, current: AppVersion?) -> Bool {
        // One dated ahead of now is from when the Mac's clock was wrong.
        let since = now.timeIntervalSince(last)
        if since < 0 || since >= interval { return true }
        guard justLaunched, let found = found.flatMap(AppVersion.init), let current else { return false }
        return current < found
    }

    init(installing: Installing = .live, offering release: Release? = nil,
         current: AppVersion? = UpdateService.currentVersion, defaults: UserDefaults = .standard,
         system: String = UpdateService.system,
         fetch: @escaping Fetch = { try await Network.data(for: $0, limit: 2_000_000) }) {
        self.installing = installing
        self.current = current
        self.defaults = defaults
        self.system = system
        self.fetch = fetch
        if let release { state = .available(release) }
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--update-feed"), arguments.indices.contains(index + 1),
           let url = URL(string: arguments[index + 1]) {
            feed = url
            testFeed = true
        } else {
            feed = Release.latestURL
            testFeed = false
        }
    }

    /// Checks now. Failures of a background check stay quiet: there'll be another
    /// tomorrow, and an offline Mac isn't news.
    func check(userInitiated: Bool = true) async {
        // Once installed, this copy's version is stale: it would offer the update again.
        if state == .checking || isUpdating { return }
        let previous = state
        state = .checking
        let started = ContinuousClock.now
        let answer = await latest()
        if userInitiated { await Self.holdUntil(started) }
        // Something else may have moved on while this waited (a newer copy dragged over
        // this one and opened, say, which waits to restart): that state stays.
        guard state == .checking else { return }
        switch answer {
        case .failed(let answered):
            state = userInitiated ? .checkFailed(answered: answered) : previous
        case .nothingNewer:
            // (Withdrawn, maybe because it doesn't start: that's still what happened here.)
            if !userInitiated, case .didntStart = previous { state = previous } else { state = .upToDate }
        case .newer(let release):
            if case .installFailed(let failed, _) = previous, failed.version == release.version {
                // What went wrong with it still stands.
                state = previous
            } else if case .didntStart(let failed, _) = previous, failed == release.version {
                state = previous
            } else if !userInitiated, isRefused(release) {
                state = previous
            } else {
                state = .available(release)
            }
        }
    }

    private enum Answer {
        /// `answered` as for `checkFailed`.
        case failed(answered: Bool)
        case nothingNewer
        case newer(Release)
    }

    /// Asks for the latest release, and notes when that was and whether it's newer.
    private func latest() async -> Answer {
        var request = URLRequest(url: feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Network.userAgent, forHTTPHeaderField: "User-Agent")
        let answer = try? await fetch(request)
        guard let (data, response) = answer,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = Release.parse(data, anyDownload: testFeed)
        else {
            log.error("update check failed")
            return .failed(answered: answer != nil)
        }
        lastChecked = .now
        defaults.set(Date.now, forKey: Self.lastCheckKey)
        guard let current, current < release.version else {
            defaults.removeObject(forKey: Self.foundKey)
            return .nothingNewer
        }
        log.info("version \(release.version.description, privacy: .public) is available")
        if isRefused(release) {
            defaults.removeObject(forKey: Self.foundKey)
        } else {
            defaults.set(release.version.description, forKey: Self.foundKey)
        }
        return .newer(release)
    }

    /// A check usually answers in a fraction of a second, too fast to see that
    /// anything happened; one the user asked for shows "Checking…" for a second.
    private static func holdUntil(_ start: ContinuousClock.Instant) async {
        try? await Task.sleep(until: start + .seconds(1), clock: .continuous)
    }

    /// Replaces this copy with the available release and restarts it, once nothing
    /// that mustn't be interrupted is running (a conversion started before or during
    /// the download, say). When this copy can't replace itself (run from the disk
    /// image, or a folder this account can't change), Settings says so instead.
    func install() {
        guard case .available(let release) = state, !isBusy() else { return }
        if let obstacle = installing.obstacle() { return failed(release, obstacle) }
        state = .installing
        installTask = Task { await install(release) }
    }

    /// Settings' Try Again, after an install that failed: with the latest release, which may be
    /// a newer one by now. Without an answer, the same one again.
    func tryAgain() {
        let release: Release?
        switch state {
        case .installFailed(let failed, _): release = failed
        // Known by its version only.
        case .didntStart: release = nil
        default: return
        }
        guard actions.contains(.tryAgain), !isBusy() else { return }
        if let release, let obstacle = installing.obstacle() { return failed(release, obstacle) }
        // Not `checking`: a check that ends meanwhile, or a reopen, mustn't come between.
        let previous = state
        state = .installing
        installTask = Task {
            switch await latest() {
            // Withdrawn: this copy is the latest after all.
            case .nothingNewer: state = .upToDate
            // Clean Keyboard began while GitHub was asked.
            case _ where isBusy(): state = previous
            case .newer(let latest):
                if let obstacle = installing.obstacle() { return failed(latest, obstacle) }
                await install(latest)
            case .failed(let answered):
                if let release { await install(release) } else { state = .checkFailed(answered: answered) }
            }
        }
    }

    private func install(_ release: Release) async {
        do {
            attempt = try await installing.install(release)
        } catch {
            log.error("update failed: \(String(describing: error), privacy: .public)")
            return failed(release, UpdateInstaller.Failure(error))
        }
        await restartWhenFree(release.version)
    }

    private func failed(_ release: Release, _ reason: UpdateInstaller.Failure) {
        if reason.isAboutTheRelease { Self.refuse(release.version, system: system, in: defaults) }
        state = .installFailed(release, reason)
    }

    /// Settings' Restart, after the automatic one couldn't be started.
    func restart() {
        guard case .restartFailed(let version) = state else { return }
        restartSoon(version)
    }

    /// The app was opened again (from Finder or Spotlight, say). If a newer version
    /// has replaced this one on disk, it restarts into it once nothing holds the
    /// restart, like an update installed from Settings. Returns true when it's
    /// quitting now; otherwise the reopen shows a window as usual.
    func reopened() -> Bool {
        switch state {
        case .installing, .waitingToRestart:
            // That update restarts by itself, once.
            return false
        case .restartFailed(let version):
            return restartSoon(version)
        default:
            guard let version = installing.replacedOnDisk() else { return false }
            log.info("version \(version.description, privacy: .public) replaced this copy on disk")
            return restartSoon(version)
        }
    }

    /// Restarts now if nothing holds it (true if it's quitting); otherwise waits, for that or
    /// until the restart is looked after.
    @discardableResult
    private func restartSoon(_ version: AppVersion) -> Bool {
        waitingFor = holdsRestart()
        if waitingFor == nil, attempt == nil { return restart(version) }
        // From now on, so another reopen can't start a second restart.
        state = waitingFor != nil ? .waitingToRestart(version) : .installing
        installTask = Task { await restartWhenFree(version) }
        return false
    }

    /// The one way an installed version gets started: once nothing holds the restart.
    private func restartWhenFree(_ version: AppVersion) async {
        while true {
            waitingFor = holdsRestart()
            if waitingFor != nil {
                log.info("installed; the restart waits for the work in progress")
                state = .waitingToRestart(version)
                while waitingFor != nil {
                    try? await Task.sleep(for: installing.recheck)
                    let now = holdsRestart()
                    if now != waitingFor { waitingFor = now }
                }
            }
            guard let attempt else { break }
            state = .installing
            guard let callOff = await installing.watch(attempt) else {
                couldntRestart(version)
                // Nothing left to go back to (macOS cleared it away, say): the next restart, which
                // somebody asks for, is a plain one.
                if !attempt.isIntact { self.attempt = nil }
                return
            }
            if holdsRestart() == nil { break }
            // Something began meanwhile.
            callOff()
        }
        restart(version)
    }

    @discardableResult
    private func restart(_ version: AppVersion) -> Bool {
        guard installing.relaunch(attempt) else {
            couldntRestart(version)
            return false
        }
        state = .installing
        return true
    }

    private func couldntRestart(_ version: AppVersion) {
        log.error("installed, but couldn't restart")
        state = .restartFailed(version)
    }

    /// One of the buttons in Settings.
    func perform(_ action: Action) {
        switch action {
        case .whatsNew, .downloadPage: openReleasePage()
        case .update: install()
        case .tryAgain: tryAgain()
        case .checkNow: Task { await check() }
        case .restart: restart()
        case .privacySettings: WelcomePermissions.openPrivacySettings("Privacy_AppBundles")
        case .showInFinder(let path): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    private func openReleasePage() {
        NSWorkspace.shared.open(Release.pageURL)
    }

    /// Checks when a day has passed since the last check (at the earliest a minute
    /// after launch, so it never competes with starting up), then daily. Rechecked
    /// hourly rather than slept through in one go, because a sleeping Mac pauses the
    /// countdown.
    private func schedule() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.testFeed == true ? 2 : 60))
            var justLaunched = true
            while !Task.isCancelled {
                guard let self else { return }
                let last = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
                if testFeed || Self.isDue(now: .now, last: last, justLaunched: justLaunched,
                                          found: defaults.string(forKey: Self.foundKey), current: current) {
                    await check(userInitiated: false)
                    if testFeed { return }
                }
                justLaunched = false
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    private func unschedule() {
        timer?.cancel()
        timer = nil
    }
}
