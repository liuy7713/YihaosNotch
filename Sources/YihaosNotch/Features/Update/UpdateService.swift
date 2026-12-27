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
        /// Installed; the restart waits until the conversion running now is done.
        case waitingToRestart(AppVersion)
        /// Installed, but the copy that restarts it couldn't be started: Settings
        /// offers to try again.
        case restartFailed(AppVersion)
        /// A check the user asked for couldn't reach GitHub.
        /// `answered` when GitHub did, but not with a release: it's limiting requests, say.
        case checkFailed(answered: Bool)
        /// The install stopped; the reason is for Settings.
        case installFailed(String)
    }

    private(set) var state: State = .idle
    /// When GitHub last answered, for "Checked at …" in Settings.
    private(set) var lastChecked: Date?

    var available: Release? {
        if case .available(let release) = state { release } else { nil }
    }

    /// True while an update mustn't start (Clean Keyboard is running).
    @ObservationIgnored var isBusy: () -> Bool = { false }
    /// True while something mustn't be interrupted by the restart that finishes an
    /// update (Clean Keyboard, a conversion or its cleanup); the restart waits for it.
    @ObservationIgnored var holdsRestart: () -> Bool = { false }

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
        var canReplace: @MainActor () -> Bool
        var install: @MainActor (Release) async throws -> Void
        /// Quits and starts the new version; false if that couldn't be arranged.
        var relaunch: @MainActor () -> Bool
        /// How often a held restart looks again.
        var recheck: Duration = .seconds(1)
        /// The version of a newer build that has replaced this one on disk (an update
        /// dragged over it); nil if none has.
        var replacedOnDisk: @MainActor () -> AppVersion? = { nil }

        static var live: Installing {
            Installing(
                canReplace: { UpdateInstaller.canReplace() },
                install: { try await UpdateInstaller.install(from: $0.download, sha256: $0.sha256) },
                // A test copy keeps its development flags, so it stays beside the
                // installed app; a normal copy has none.
                relaunch: { SingleInstance.relaunch(arguments: Array(CommandLine.arguments.dropFirst())) },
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
    @ObservationIgnored private let defaults = UserDefaults.standard

    private nonisolated static let interval: TimeInterval = 24 * 60 * 60
    private static let lastCheckKey = "lastUpdateCheck"
    /// The newer version the last check found. The release itself isn't kept, only that there
    /// was one, so that the next launch looks again rather than forget it for a day.
    private static let foundKey = "updateFound"

    /// Whether to look now: once a day, and after a launch when there was something newer.
    nonisolated static func isDue(now: Date, last: Date, justLaunched: Bool, found: String?, current: AppVersion?) -> Bool {
        // One dated ahead of now is from when the Mac's clock was wrong.
        let since = now.timeIntervalSince(last)
        if since < 0 || since >= interval { return true }
        guard justLaunched, let found = found.flatMap(AppVersion.init), let current else { return false }
        return current < found
    }

    init(installing: Installing = .live, offering release: Release? = nil,
         fetch: @escaping Fetch = { try await Network.data(for: $0, limit: 2_000_000) }) {
        self.installing = installing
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
        var request = URLRequest(url: feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Network.userAgent, forHTTPHeaderField: "User-Agent")
        let answer = try? await fetch(request)
        if userInitiated { await Self.holdUntil(started) }
        // Something else may have moved on while this waited (a newer copy dragged over
        // this one and opened, say, which waits to restart): that state stays.
        guard state == .checking else { return }
        guard let (data, response) = answer,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = Release.parse(data, anyDownload: testFeed)
        else {
            log.error("update check failed")
            state = userInitiated ? .checkFailed(answered: answer != nil) : previous
            return
        }
        lastChecked = .now
        defaults.set(Date.now, forKey: Self.lastCheckKey)
        if let current = Self.currentVersion, current < release.version {
            log.info("version \(release.version.description, privacy: .public) is available")
            defaults.set(release.version.description, forKey: Self.foundKey)
            state = .available(release)
        } else {
            defaults.removeObject(forKey: Self.foundKey)
            state = .upToDate
        }
    }

    /// A check usually answers in a fraction of a second, too fast to see that
    /// anything happened; one the user asked for shows "Checking…" for a second.
    private static func holdUntil(_ start: ContinuousClock.Instant) async {
        try? await Task.sleep(until: start + .seconds(1), clock: .continuous)
    }

    /// Replaces this copy with the available release and restarts it, once nothing
    /// that mustn't be interrupted is running (a conversion started before or during
    /// the download, say). When this copy can't replace itself (run from the disk
    /// image or Downloads, or a folder this account can't change), the release page
    /// opens instead.
    func install() {
        guard let release = available, !isBusy() else { return }
        guard installing.canReplace() else {
            NSWorkspace.shared.open(Release.pageURL)
            return
        }
        state = .installing
        installTask = Task {
            do {
                try await installing.install(release)
            } catch {
                log.error("update failed: \(String(describing: error), privacy: .public)")
                let mayHelp = (error as? UpdateInstaller.Failure)?.downloadMayHelp ?? true
                state = .installFailed("\(error)" + (mayHelp ? " You can download it instead." : ""))
                return
            }
            await restartWhenFree(release.version)
        }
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

    /// Restarts now if nothing holds it (true if that's under way); otherwise waits.
    @discardableResult
    private func restartSoon(_ version: AppVersion) -> Bool {
        guard holdsRestart() else {
            restart(version)
            return state == .installing
        }
        // Waiting from now on, so another reopen can't start a second wait.
        state = .waitingToRestart(version)
        installTask = Task { await restartWhenFree(version) }
        return false
    }

    /// The one way an installed version gets started: once nothing holds the restart.
    private func restartWhenFree(_ version: AppVersion) async {
        if holdsRestart() {
            log.info("installed; the restart waits for the work in progress")
            state = .waitingToRestart(version)
            while holdsRestart() {
                try? await Task.sleep(for: installing.recheck)
            }
        }
        restart(version)
    }

    private func restart(_ version: AppVersion) {
        guard installing.relaunch() else {
            log.error("installed, but couldn't restart")
            state = .restartFailed(version)
            return
        }
        state = .installing
    }

    func openReleasePage() {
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
                                          found: defaults.string(forKey: Self.foundKey), current: Self.currentVersion) {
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
