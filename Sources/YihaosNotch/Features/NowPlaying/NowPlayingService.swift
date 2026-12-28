import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

/// Play/pause transitions and the music wings retiring; states only, never track names.
private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "NowPlaying")

enum MusicSource: String, CaseIterable, Sendable {
    case music, spotify

    var bundleID: String {
        switch self {
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        }
    }

    var appName: String {
        switch self {
        case .music: "Music"
        case .spotify: "Spotify"
        }
    }

    /// Both players broadcast a distributed notification on every play/pause/track
    /// change, so no polling is needed.
    var notificationName: Notification.Name {
        switch self {
        case .music: Notification.Name("com.apple.Music.playerInfo")
        case .spotify: Notification.Name("com.spotify.client.PlaybackStateChanged")
        }
    }

    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// The player's app icon, looked up once.
    @MainActor var icon: NSImage? {
        if let cached = Self.iconCache[self] { return cached }
        let icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
        Self.iconCache[self] = icon
        return icon
    }

    @MainActor private static var iconCache: [MusicSource: NSImage?] = [:]

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Wraps `body` in a `tell` that only runs if the player is already running. The
    /// check happens inside the script, so a player that quits in the meantime is never
    /// relaunched. `trailer` runs afterwards, outside the `tell`.
    func script(_ body: String, trailer: String = "", timeout: Int = 3) -> String {
        """
        if application id "\(bundleID)" is running then
            tell application id "\(bundleID)"
                with timeout of \(timeout) seconds
                    \(body)
                end timeout
            end tell
            \(trailer)
        end if
        """
    }
}

struct Track: Equatable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String
    /// Seconds. 0 for streams and radio, which have no fixed length.
    var duration: Double
}

/// Where playback was at a moment, and so where it is at any other.
struct Playhead: Equatable, Sendable {
    var anchor: Double = 0
    var date = Date()
    var isPlaying = false
    /// The track's. 0 for streams, which have no end.
    var duration: Double = 0

    /// Elapsed playback time, extrapolated from the last known position.
    func position(at date: Date) -> Double {
        let elapsed = max(isPlaying ? anchor + date.timeIntervalSince(self.date) : anchor, 0)
        return duration > 0 ? min(elapsed, duration) : elapsed
    }

    /// When it gets to `seconds`; nil if it doesn't, being paused or over by then.
    func reaches(_ seconds: Double) -> Date? {
        guard isPlaying, duration <= 0 || seconds < duration else { return nil }
        return date.addingTimeInterval(seconds - anchor)
    }
}

/// One player's reported state, from a notification or a script query.
struct PlayerUpdate: Sendable {
    var state: String
    var track: Track?
    var position: Double?
    var artworkURL: String?

    /// Music reports "fast forwarding" and "rewinding" while scanning: still playing.
    var isPlaying: Bool { ["playing", "fast forwarding", "rewinding"].contains(state.lowercased()) }
    var isStopped: Bool { state.lowercased() == "stopped" }

    /// Any process on the Mac can post these notifications, so every field is treated
    /// as untrusted: numbers must be finite and in range, strings are length-capped.
    static func fromNotification(_ info: [AnyHashable: Any], source: MusicSource) -> PlayerUpdate {
        let state = text(info["Player State"]) ?? "Stopped"
        guard let name = text(info["Name"]) else {
            return PlayerUpdate(state: state)
        }
        let duration: Double
        let id: String
        switch source {
        case .music:
            duration = seconds(info["Total Time"], scale: 1000) ?? 0
            id = musicTrackID(info["PersistentID"] ?? info["Persistent ID"]) ?? name
        case .spotify:
            duration = seconds(info["Duration"], scale: 1000) ?? 0
            id = text(info["Track ID"]) ?? name
        }
        let track = Track(id: id, title: name,
                          artist: text(info["Artist"]) ?? "",
                          album: text(info["Album"]) ?? "",
                          duration: duration)
        return PlayerUpdate(state: state, track: track, position: seconds(info["Playback Position"], scale: 1))
    }

    /// Separates fields in script output; never appears in track metadata.
    static let fieldSeparator = "\u{1F}"

    /// Parses `statusScript`'s output: the state alone when stopped, otherwise state,
    /// title, artist, album, duration, position, track ID and (Spotify) artwork URL.
    /// Spotify gives durations in milliseconds, Music in seconds. Nil for no output.
    static func fromScriptOutput(_ output: String, source: MusicSource) -> PlayerUpdate? {
        guard !output.isEmpty else { return nil }
        let fields = output.components(separatedBy: fieldSeparator)
        guard fields.count >= 7 else { return PlayerUpdate(state: text(fields[0], limit: 40) ?? "stopped") }
        let duration = seconds(fields[4], scale: source == .spotify ? 1000 : 1) ?? 0
        // Capped like notification fields: the strings come from track metadata.
        let id = (source == .music ? musicTrackID(fields[6]) : nil) ?? text(fields[6]) ?? ""
        let track = Track(id: id, title: text(fields[1]) ?? "", artist: text(fields[2]) ?? "",
                          album: text(fields[3]) ?? "", duration: duration)
        return PlayerUpdate(state: text(fields[0], limit: 40) ?? "stopped", track: track,
                            position: seconds(fields[5], scale: 1),
                            artworkURL: fields.count > 7 ? text(fields[7], limit: 2000) : nil)
    }

    /// The longest track or position accepted: a day. Anything outside is dropped.
    static let maxSeconds: Double = 86_400

    /// A finite, in-range number of seconds, or nil.
    static func seconds(_ value: Any?, scale: Double) -> Double? {
        let raw: Double? = switch value {
        case let number as NSNumber: number.doubleValue
        case let string as String: Osascript.number(string)
        default: nil
        }
        guard let raw, raw.isFinite else { return nil }
        let result = raw / scale
        return (0...maxSeconds).contains(result) ? result : nil
    }

    /// A string, capped so a hostile value can't bloat the UI or lyrics requests.
    static func text(_ value: Any?, limit: Int = 500) -> String? {
        guard let string = value as? String else { return nil }
        return String(string.prefix(limit))
    }

    /// Music's notifications carry the persistent ID as a signed 64-bit number, while
    /// AppleScript returns it as 16 hex digits. Normalise both to uppercase hex so the
    /// same track is recognised from either source.
    static func musicTrackID(_ raw: Any?) -> String? {
        switch raw {
        case let number as NSNumber:
            String(format: "%016llX", UInt64(bitPattern: number.int64Value))
        case let string as String:
            text(string)?.uppercased()
        default:
            nil
        }
    }
}

/// Tracks what's playing in Music or Spotify and controls playback.
@MainActor
@Observable
final class NowPlayingService {
    private(set) var source: MusicSource?
    private(set) var track: Track?
    private(set) var isPlaying = false
    /// True while playing and for `idleDelay` after it pauses; the closed notch only
    /// shows music while this holds, so a paused track doesn't keep the wings out over
    /// the menu bar. A quick pause doesn't make them flicker.
    private(set) var isRecentlyActive = false
    private(set) var artwork: NSImage?
    /// A colour pulled from the artwork, used for the visualizer and lyrics.
    private(set) var accent: Color = Theme.primary
    /// Synced lyrics for the current track, when LRCLIB has them.
    private(set) var lyrics: Lyrics?
    /// Off: nothing is looked up, and nothing leaves the Mac.
    @ObservationIgnored var lyricsEnabled = true {
        didSet {
            guard lyricsEnabled != oldValue else { return }
            if lyricsEnabled, let track {
                loadLyrics(for: track)
            } else {
                lyricsTask?.cancel()
                lyrics = nil
            }
        }
    }

    private var positionAnchor: Double = 0
    private var anchorDate = Date()

    @ObservationIgnored private var players: [MusicSource: (update: PlayerUpdate, at: Date)] = [:]
    /// Counts player reports, so a failed command can tell whether one arrived meanwhile.
    @ObservationIgnored private var updatesApplied = 0
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var staleArtworkTask: Task<Void, Never>?
    /// The music stopped since, so the picture isn't kept for what plays next.
    @ObservationIgnored private var artworkIsOver = false
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    /// How long paused music stays in the closed notch. Development aid:
    /// `--music-idle-seconds N` shortens it for testing.
    static let idleDelay: Duration = {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--music-idle-seconds"), index + 1 < arguments.count,
           let seconds = Int(arguments[index + 1]), seconds > 0 {
            return .seconds(seconds)
        }
        return .seconds(120)
    }()
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private var positionRefresh: Task<Void, Never>?
    /// Keyed by track ID; nil entries remember tracks LRCLIB has no synced lyrics for.
    /// Failed lookups (offline, timeouts) are not cached, so they're retried next time.
    @ObservationIgnored private var lyricsCache: [String: Lyrics?] = [:]
    @ObservationIgnored private var lyricsCacheOrder: [String] = []
    /// The lookup for the current track failed (offline, say). Opening the panel tries again.
    @ObservationIgnored private var lyricsFailed = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private static let lyricsCacheLimit = 200

    /// Runs a player's script; nil if it failed. Tests pass a fake: the real one sends the
    /// player Apple events, which prompts.
    typealias Runner = @Sendable (String) async -> String?
    @ObservationIgnored private let run: Runner
    @ObservationIgnored private let isRunning: (MusicSource) -> Bool

    /// Has macOS ask whether this app may control the player, if it hasn't yet, and waits for
    /// the answer; false if there's none (the player isn't open).
    typealias Consent = @Sendable (MusicSource) async -> Bool
    @ObservationIgnored private let askConsent: Consent
    @ObservationIgnored private let fetchLyrics: @Sendable (Track) async -> LyricsFetcher.Result
    /// Players the user has answered about since launch, and the questions still open.
    @ObservationIgnored private var answered: Set<MusicSource> = []
    @ObservationIgnored private var asking: [MusicSource: Task<Bool, Never>] = [:]

    init() {
        run = { await Osascript.run($0) }
        isRunning = { $0.isRunning }
        askConsent = Self.liveConsent
        fetchLyrics = { await LyricsFetcher.fetch(for: $0) }
    }

    /// For tests, which must never send an Apple event.
    init(run: @escaping Runner, isRunning: @escaping (MusicSource) -> Bool,
         askConsent: @escaping Consent = { _ in true },
         fetchLyrics: @escaping @Sendable (Track) async -> LyricsFetcher.Result = { _ in .notFound }) {
        self.run = run
        self.isRunning = isRunning
        self.askConsent = askConsent
        self.fetchLyrics = fetchLyrics
    }

    private nonisolated static let liveConsent: Consent = { source in
        await withCheckedContinuation { done in
            // Blocks until the user answers, so not on a thread Swift's tasks share.
            DispatchQueue.global(qos: .userInitiated).async {
                let state = Automation.state(of: source.bundleID, ask: true)
                done.resume(returning: state == .allowed || state == .denied)
            }
        }
    }

    /// Before each script. The first one makes macOS ask the user, and a script is stopped
    /// after a few seconds: whoever took longer to answer would have had no artwork, position
    /// or button press for that song, even after clicking Allow.
    private func waitForConsent(_ source: MusicSource) async {
        guard !answered.contains(source) else { return }
        let question = asking[source] ?? Task { [askConsent] in await askConsent(source) }
        asking[source] = question
        if await question.value { answered.insert(source) }
        asking[source] = nil
    }

    /// Safe to call again: a second set of observers would run every script twice.
    func start() {
        guard observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for source in MusicSource.allCases {
            observers.append(center.addObserver(forName: source.notificationName, object: nil, queue: .main) { note in
                let update = PlayerUpdate.fromNotification(note.userInfo ?? [:], source: source)
                MainActor.assumeIsolated { self.apply(update, from: source) }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let source = MusicSource.allCases.first(where: { $0.bundleID == app?.bundleIdentifier })
            else { return }
            MainActor.assumeIsolated { self.apply(PlayerUpdate(state: "Stopped"), from: source) }
        })
        Task { await syncRunningPlayers() }
    }

    /// Development aid for `--demo`: shows a made-up track with no player behind it, so
    /// screenshots never show what's really playing. Nothing is looked up or sent, and
    /// `start` is never called alongside it.
    func showDemo(_ track: Track, artwork: NSImage, lyrics: Lyrics?, position: Double, playing: Bool) {
        self.track = track
        self.artwork = artwork
        if let image = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let accent = ArtworkColor.accent(from: image) {
            self.accent = accent
        }
        self.lyrics = lyrics
        anchor(at: position)
        isPlaying = playing
        isRecentlyActive = true
    }

    /// Changes when a player says where it is, on a seek, and as it plays or pauses.
    var playhead: Playhead {
        guard let track else { return Playhead(date: anchorDate) }
        return Playhead(anchor: positionAnchor, date: anchorDate, isPlaying: isPlaying, duration: track.duration)
    }

    /// Elapsed playback time, extrapolated from the last known position.
    func position(at date: Date) -> Double { playhead.position(at: date) }

    // MARK: Controls

    func playPause() {
        let wasPlaying = isPlaying
        let updatesBefore = updatesApplied
        setPlaying(!wasPlaying)
        // If the command never reached the player, take back the state shown in advance,
        // unless the player has reported something real since.
        send("playpause") { [weak self] in
            guard let self, self.updatesApplied == updatesBefore else { return }
            self.setPlaying(wasPlaying)
        }
    }

    func nextTrack() { send("next track") }
    func previousTrack() { send("previous track") }

    func seek(to seconds: Double) {
        guard let track, track.duration > 0 else { return }
        anchor(at: seconds)
        send("set player position to \(String(format: "%.2f", seconds))")
    }

    func openPlayer(_ source: MusicSource? = nil) {
        guard let url = (source ?? self.source)?.appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Re-reads the exact position from the player (notifications from Music don't include it).
    func refreshPosition() {
        if lyricsFailed, let track { loadLyrics(for: track) }
        // One at a time: a flood of (possibly spoofed) notifications mustn't spawn a
        // flood of osascript processes.
        guard positionRefresh == nil, let source, let trackID = track?.id, isRunning(source) else { return }
        positionRefresh = Task {
            defer {
                positionRefresh = nil
                // A refresh asked for while this one ran (a new track) was dropped; do it now.
                if track?.id != trackID { refreshPosition() }
            }
            await waitForConsent(source)
            guard let text = await run(source.script("return player position")),
                  let value = PlayerUpdate.seconds(text, scale: 1),
                  // Ignore the answer if the track changed while the script ran.
                  source == self.source, trackID == track?.id
            else { return }
            anchor(at: value)
        }
    }

    // MARK: State

    func apply(_ update: PlayerUpdate, from origin: MusicSource) {
        updatesApplied += 1
        if update.isStopped {
            players[origin] = nil
        } else {
            var update = update
            if update.track == nil { update.track = players[origin]?.update.track }
            players[origin] = (update, .now)
        }

        // Prefer whichever player is playing; otherwise the one touched most recently.
        let active = players
            .filter { $0.value.update.track != nil }
            .max { ($0.value.update.isPlaying ? 1 : 0, $0.value.at) < ($1.value.update.isPlaying ? 1 : 0, $1.value.at) }

        guard let (activeSource, entry) = active, let newTrack = entry.update.track else {
            artworkTask?.cancel()
            staleArtworkTask?.cancel()
            artworkIsOver = true
            lyricsTask?.cancel()
            self.source = nil
            track = nil
            isPlaying = false
            idleTask?.cancel()
            isRecentlyActive = false
            artwork = nil
            accent = Theme.primary
            lyrics = nil
            return
        }

        let sourceChanged = activeSource != self.source
        // A radio station can keep one id while its songs go by.
        let trackChanged = newTrack.id != track?.id || newTrack.title != track?.title || sourceChanged
        self.source = activeSource
        if newTrack != track { track = newTrack }
        if trackChanged {
            anchor(at: entry.update.position ?? 0)
            loadArtwork(for: activeSource, track: newTrack, url: entry.update.artworkURL)
            loadLyrics(for: newTrack)
        }
        setPlaying(entry.update.isPlaying)
        // Another player taking over while paused (the one playing quit, say) wasn't
        // just paused by the user: its track has no claim on the menu bar.
        if sourceChanged, !entry.update.isPlaying, isRecentlyActive {
            idleTask?.cancel()
            isRecentlyActive = false
            log.info("paused player took over; music wings retired")
        }
        if origin == activeSource {
            if let position = update.position { anchor(at: position) } else { refreshPosition() }
        }
    }

    private func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        anchor(at: position(at: .now))
        isPlaying = playing
        idleTask?.cancel()
        log.info("playing=\(playing)")
        if playing {
            isRecentlyActive = true
        } else {
            idleTask = Task { [weak self] in
                // A tight tolerance: otherwise a two-minute sleep can be stretched by
                // ten seconds or more to save energy.
                try? await Task.sleep(for: Self.idleDelay, tolerance: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.isRecentlyActive = false
                log.info("paused for \(Self.idleDelay, privacy: .public); music wings retired")
            }
        }
    }

    private func anchor(at seconds: Double) {
        positionAnchor = seconds
        anchorDate = .now
    }

    /// Sends a command, then reads the player's real state a second later. A player
    /// only notifies on a change, so a command that didn't take (a slow or hung player)
    /// would otherwise leave the app's guess, such as the paused state `playPause` sets
    /// straight away, standing while music plays on. A command that failed outright
    /// (most often because Automation is denied, when reading the state fails too)
    /// calls `failed` instead.
    private func send(_ command: String, failed: (() -> Void)? = nil) {
        guard let source, isRunning(source) else {
            failed?()
            return
        }
        Task {
            await waitForConsent(source)
            guard await run(source.script(command)) != nil else {
                log.error("\(source.rawValue, privacy: .public) didn't accept a command; Automation may be denied")
                failed?()
                return
            }
            try? await Task.sleep(for: .seconds(1))
            await sync(source)
        }
    }

    /// Notifications only fire on changes, so ask running players directly at launch.
    private func syncRunningPlayers() async {
        for source in MusicSource.allCases where isRunning(source) {
            await sync(source)
        }
    }

    private func sync(_ source: MusicSource) async {
        guard isRunning(source) else { return }
        await waitForConsent(source)
        guard let output = await run(Self.statusScript(for: source)),
              let update = PlayerUpdate.fromScriptOutput(output, source: source)
        else { return }
        apply(update, from: source)
    }

    /// Fields come back joined by `PlayerUpdate.fieldSeparator`, in the order
    /// `PlayerUpdate.fromScriptOutput` reads them.
    private static func statusScript(for source: MusicSource) -> String {
        let idProperty = source == .music ? "persistent ID" : "id"
        let artwork = source == .spotify ? " & sep & (artwork url of t)" : ""
        return source.script("""
            set sep to character id 31
            set s to player state as string
            if s is "stopped" then return s
            set t to current track
            return s & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & (duration of t) & sep & (player position) & sep & (\(idProperty) of t)\(artwork)
            """)
    }

    // MARK: Lyrics

    private func loadLyrics(for track: Track) {
        lyricsTask?.cancel()
        lyricsFailed = false
        guard lyricsEnabled else {
            lyrics = nil
            return
        }
        let key = track.id + "\n" + track.title
        if let cached = lyricsCache[key] {
            lyrics = cached
            return
        }
        lyrics = nil
        lyricsTask = Task {
            let result = await fetchLyrics(track)
            guard !Task.isCancelled else { return }
            let found: Lyrics?
            switch result {
            case .found(let fetched): found = fetched
            case .notFound: found = nil
            case .failed:
                lyricsFailed = true
                return
            }
            cacheLyrics(found, for: key)
            lyrics = found
        }
    }

    private func cacheLyrics(_ lyrics: Lyrics?, for key: String) {
        if lyricsCache.updateValue(lyrics, forKey: key) == nil { lyricsCacheOrder.append(key) }
        if lyricsCacheOrder.count > Self.lyricsCacheLimit {
            lyricsCache[lyricsCacheOrder.removeFirst()] = nil
        }
    }

    // MARK: Artwork

    private func loadArtwork(for source: MusicSource, track: Track, url: String?) {
        artworkTask?.cancel()
        staleArtworkTask?.cancel()
        if artworkIsOver {
            artwork = nil
            accent = Theme.primary
            artworkIsOver = false
        }
        // The last picture stays until the next is here, which is usually quick, rather than
        // blinking to a grey note in between. It doesn't stay for a slow one.
        staleArtworkTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            artwork = nil
            accent = Theme.primary
        }
        artworkTask = Task { [run] in
            // Fetched, decoded and sampled off the main thread, which is busy animating
            // the new track in.
            await waitForConsent(source)
            let image = source == .spotify
                ? await Self.spotifyArtwork(knownURL: url, run)
                : await Self.musicArtwork(run)
            let accent = await Self.accent(of: image)
            guard !Task.isCancelled, self.track?.id == track.id else { return }
            staleArtworkTask?.cancel()
            artwork = image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            self.accent = accent ?? Theme.primary
        }
    }

    private nonisolated static func accent(of image: CGImage?) async -> Color? {
        image.flatMap(ArtworkColor.accent(from:))
    }

    private nonisolated static func spotifyArtwork(knownURL: String?, _ run: Runner) async -> CGImage? {
        var urlString = knownURL
        if urlString == nil || urlString?.isEmpty == true {
            urlString = await run(MusicSource.spotify.script("return artwork url of current track"))
        }
        guard let urlString, let url = URL(string: urlString), isSpotifyArtwork(url),
              let (data, _) = try? await Network.data(for: URLRequest(url: url), limit: 8_000_000)
        else { return nil }
        return downsampled(data)
    }

    /// Only https URLs on Spotify's image CDNs are fetched; anything else the player
    /// reports (file://, other hosts) is ignored.
    private nonisolated static func isSpotifyArtwork(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return ["scdn.co", "spotifycdn.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Artwork is shown at 112 pt at most, but Music's originals can be 3000 px
    /// (tens of MB once decoded). Decode straight to a small thumbnail instead.
    ///
    /// Image decoders are a classic attack surface, and this process holds Camera and
    /// Accessibility, so only the formats album art actually uses are decoded, and only
    /// up to a sane size.
    private nonisolated static func downsampled(_ data: Data, maxPixels: Int = 320) -> CGImage? {
        let allowedTypes = [UTType.jpeg.identifier, UTType.png.identifier]
        guard data.count <= 8_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Music only hands artwork over as raw data, so the script writes it to a file.
    /// Each request gets its own file, so overlapping requests can't mix up images.
    private nonisolated static func musicArtwork(_ run: Runner) async -> CGImage? {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("yihaosnotch-artwork-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let script = MusicSource.music.script("""
            try
                set d to raw data of artwork 1 of current track
            on error
                return "none"
            end try
            """, trailer: """
            set f to open for access (POSIX file "\(file.path)") with write permission
            write d to f
            close access f
            return "ok"
            """)
        guard await run(script) == "ok", let data = try? Data(contentsOf: file) else { return nil }
        return downsampled(data)
    }
}
