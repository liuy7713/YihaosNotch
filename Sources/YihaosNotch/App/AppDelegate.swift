import AppKit
import AVFoundation
import EventKit
import ServiceManagement
import SwiftUI
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private let nowPlaying = NowPlayingService()
    private let battery = BatteryService()
    private let calendar = CalendarService()
    private let camera = CameraController()
    private let mediaKeys = MediaKeyController()
    private let headphones = HeadphoneMonitor()
    private let updates = UpdateService()
    private let agents = AgentService()
    private lazy var agentSessions = AgentSessionsService(codexAsks: { [agents] in agents.asks(of: .codex) })
    private let codexUsage = CodexUsageService()
    /// Made-up content isn't remembered.
    private lazy var timer = TimerService(save: { [settings] in
        if !DemoContent.isOn { settings.timer = $0 }
    })
    private lazy var keepAwake = KeepAwakeService(save: { [settings] in
        if !DemoContent.isOn { settings.keepAwake = $0 }
    })
    private lazy var convert = ConvertService(settings: settings)
    private lazy var ask = AskService(findModel: { AskPreview.model ?? AskService.appleModel() })
    private lazy var cleaningSystem = LiveCleaningSystem(settings: settings, mediaKeys: mediaKeys, updates: updates)
    private lazy var cleaner = CleanKeyboardSession(system: cleaningSystem) { [settings] in
        settings.cleanKeyboardDuration
    }
    private var viewModel: NotchViewModel!
    private var controller: NotchController?

    /// Nothing runs until no other copy will (see `SingleInstance.claim`).
    private var launched = false
    /// This copy's report on how it started, if it's an update that was just installed.
    private var arrival: UpdateArrival?

    func applicationDidFinishLaunching(_ notification: Notification) {
        arrival = UpdateArrival.begin()
        Task {
            guard await SingleInstance.claim() else {
                NSApp.terminate(nil)
                return
            }
            launch()
        }
    }

    private func launch() {
        launched = true
        viewModel = NotchViewModel(settings: settings, nowPlaying: nowPlaying, calendar: calendar, timer: timer,
                                   convert: convert, agents: agents)
        SettingsWindowController.shared.configure(settings: settings, calendar: calendar, mediaKeys: mediaKeys,
                                                  updates: updates, agents: agents)
        WelcomeWindowController.shared.configure(settings: settings, calendar: calendar, mediaKeys: mediaKeys)
        WelcomeWindowController.shared.onFinish = { [weak self] in self?.welcomeFinished() }

        battery.onPowerEvent = { [viewModel, settings] event in
            guard settings.showBatteryActivity else { return }
            viewModel?.flash(event)
        }
        mediaKeys.onVolume = { [viewModel] level, muted in
            viewModel?.flash(.volume(level: level, muted: muted), seconds: 1.5)
        }
        mediaKeys.onBrightness = { [viewModel] level in
            viewModel?.flash(.brightness(level: level), seconds: 1.5)
        }
        headphones.onConnect = { [viewModel, settings] name, symbol in
            guard settings.showHeadphonesActivity else { return }
            viewModel?.flash(.headphones(name: name, symbol: symbol), seconds: 3)
        }
        keepAwake.onStart = { [viewModel] in viewModel?.awakeStarted() }
        keepAwake.onEnd = { [viewModel] in viewModel?.awakeEnded() }
        timer.onFinish = { [viewModel] in viewModel?.timerFinished() }
        timer.hapticsEnabled = { [settings] in settings.hapticsEnabled }
        // Finished out of sight: a moment in the wings (the panel shows it when open).
        convert.onFinish = { [viewModel] made, total, needsLook in
            guard let viewModel, viewModel.state != .open else { return }
            viewModel.flash(.converted(count: made, total: total, needsLook: needsLook), seconds: 3.5)
        }

        let root = NotchRootView()
            .environment(viewModel)
            .environment(settings)
            .environment(nowPlaying)
            .environment(battery)
            .environment(calendar)
            .environment(camera)
            .environment(timer)
            .environment(updates)
            .environment(convert)
            .environment(ask)
            .environment(cleaner)
            .environment(agents)
            .environment(agentSessions)
            .environment(codexUsage)
            .environment(keepAwake)

        let controller = NotchController(viewModel: viewModel, settings: settings, convert: convert, ask: ask,
                                         content: AnyView(root))
        convert.onFilesChanged = { [ask] in ask.filesChanged($0) }
        convert.onFilesReplaced = { [ask] in ask.fileReplaced() }
        ask.onShowPage = { [weak controller] in
            // Out of the way: the page opens beneath it.
            controller?.dismissPanel()
            PageWindowController.shared.show($0, in: $1)
        }
        ask.onFileReplaced = { PageWindowController.shared.fileReplaced($0) }
        // Not for a test copy to do in the real app's folders.
        if !SingleInstance.isTestCopy {
            Task(priority: .utility) {
                await WorkFolder.ask.sweep()
                await WorkFolder.convert.sweep()
                await ConvertApp.sweep()
            }
        }
        controller.onOpen = { [nowPlaying, calendar, convert, ask, codexUsage, agentSessions] in
            agentSessions.panelOpened()
            codexUsage.refresh()
            nowPlaying.refreshPosition()
            calendar.noteOpened()
            convert.panelOpened()
            ask.panelOpened()
        }
        controller.onLook = { [agents] in agents.panelLookedAt() }
        controller.onDismiss = { [agents] in agents.panelDismissed() }
        controller.onClose = { [convert, ask, cleaner, viewModel, agents, agentSessions] in
            agentSessions.panelClosed()
            ask.panelClosed()
            agents.panelClosed()
            convert.panelClosed()
            // What was just dropped is kept: shown for a moment even over music, which
            // otherwise keeps the wings.
            if convert.takeJustDropped() { viewModel?.flash(.holding(count: convert.files.count), seconds: 2.5) }
            cleaner.panelClosed()
        }
        controller.onUserLeft = { [camera] in camera.deactivate() }
        controller.onAgentClick = { [agents] in agents.openOnly() }
        controller.start()
        self.controller = controller
        SettingsWindowController.shared.onShow = { [weak controller] in controller?.dismissPanel() }
        NSApp.mainMenu = Self.makeMainMenu()
        mediaKeys.canShowHUD = { [weak controller] in (controller?.canShowLevelChange ?? false) && !SessionLock.isLocked }

        cleaningSystem.session = cleaner
        viewModel.cleanKeyboardShowing = { [cleaner] in cleaner.phase.isShowing }
        cleaningSystem.holdPanel = { [weak controller] hold in controller?.holdOpen(hold) }
        updates.isBusy = { [cleaner] in cleaner.phase.isRunning }
        updates.holdsRestart = { [cleaner, convert] in cleaner.phase.isRunning ? .cleanKeyboard : convert.holdsRestart }
        // A newer copy opened from elsewhere waits for the same things.
        SingleInstance.holdsQuit = { [updates] in updates.holdsRestart() != nil }

        follow({ [settings] in settings.panelLook }) { [viewModel] _ in viewModel?.updateLook() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [viewModel] _ in
            MainActor.assumeIsolated { viewModel?.updateLook() }
        }
        follow({ [settings] in settings.showLyrics }) { [nowPlaying] in nowPlaying.lyricsEnabled = $0 }
        follow({ [settings] in settings.hiddenCalendars }) { [calendar] in calendar.hiddenCalendars = $0 }

        // Until the welcome screen is done, nothing that would raise a permission prompt
        // runs: it asks for each one itself, with a reason. (Reading the players sends
        // them Apple events, which prompts.)
        // Someone who finished an earlier welcome has already been asked; they only see
        // the tour again.
        let welcoming = settings.isFirstRun
        battery.start()
        if !DemoContent.isOn {
            keepAwake.restore(settings.keepAwake)
            timer.restore(settings.timer)
        }
        if DemoContent.isOn {
            // Made-up content only: nothing real is read, so nothing personal shows.
            DemoContent.fill(nowPlaying: nowPlaying, calendar: calendar)
            codexUsage.showDemo()
        } else {
            if !welcoming {
                nowPlaying.start()
                followUpdateSetting()
            }
            // Never asks at launch (which is often login): the welcome, the notch's Connect
            // Calendar button and Settings ask, when the user is looking.
            if settings.calendarEnabled { calendar.start(requestingAccess: false) }
            headphones.start()
            // Only listens, and only once Connect in Settings has been used.
            agents.start()
            follow({ [settings] in settings.showAgentDone }) { [agents] in agents.showsDone = $0 }
            follow({ [settings] in settings.showCodexUsage }) { [codexUsage] in codexUsage.isOn = $0 }
            follow({ [settings] in settings.showAgentSessions }) { [agentSessions] in agentSessions.isOn = $0 }
            // Silent at launch: the permission prompt only ever comes from a toggle.
            if settings.replaceSystemHUD { mediaKeys.enable(prompt: false) }
        }
        if CommandLine.arguments.contains("--preview-welcome") {
            WelcomeWindowController.shared.show()
        } else if settings.needsWelcome {
            WelcomeWindowController.shared.show(page: welcoming ? 0 : 1)
        }
        // Development aid: `--preview-settings` opens Settings at launch.
        if CommandLine.arguments.contains("--preview-settings") { SettingsWindowController.shared.show() }
        runPreviewFlags()
        // A later version didn't start: said once, or the update would seem to have worked.
        if let notice = UpdateNotice.take(from: .standard, current: UpdateService.currentVersion) {
            updates.show(notice)
            if !settings.needsWelcome { SettingsWindowController.shared.show() }
        }
        arrival?.didLaunch()
    }

    /// Daily update checks start once the welcome is done, like everything else
    /// that reaches outside the Mac.
    private func followUpdateSetting() {
        follow({ [settings] in settings.checkForUpdates }) { [updates] in updates.automatic = $0 }
        // Development aid: with `--update-feed`, log what an update must keep working.
        if CommandLine.arguments.contains("--update-feed") {
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            // Reading these never prompts, and the camera stays off.
            Logger(subsystem: "com.yihao.YihaosNotch", category: "Updater").info("""
                running build \(build, privacy: .public) at \(Bundle.main.bundlePath, privacy: .public); \
                canReplace=\(UpdateInstaller.canReplace()) accessibility=\(AXIsProcessTrusted()) \
                calendar=\(EKEventStore.authorizationStatus(for: .event).rawValue) \
                camera=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) \
                loginItem=\(SMAppService.mainApp.status.rawValue)
                """)
        }
    }

    /// Hands the setting `read` returns to `apply` now and whenever it changes, so
    /// services follow Settings without the views having to tell them. Only `read` is
    /// tracked: whatever `apply` touches doesn't trigger another pass.
    private func follow<Value>(_ read: @escaping @MainActor () -> Value,
                               _ apply: @escaping @MainActor (Value) -> Void) {
        let value = withObservationTracking(read) { [weak self] in
            Task { @MainActor in self?.follow(read, apply) }
        }
        apply(value)
    }

    private func welcomeFinished() {
        guard settings.needsWelcome else { return }
        let firstRun = settings.isFirstRun
        settings.completeWelcome()
        if firstRun, !DemoContent.isOn {
            nowPlaying.start()
            followUpdateSetting()
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            self?.controller?.greet()
        }
    }

    /// Development aids for checking visuals without pressing keys or clicking:
    /// `--preview-timer` starts a 25-minute timer and shows the timer view when the panel
    /// opens; `--preview-swap` (below); `--preview-hud` cycles the volume, brightness, headphone and charging indicators
    /// (the charging one shows the real power state) with sample values (the real volume and brightness are never touched).
    /// `--preview-convert PATH…` shows the files as if they'd been dropped on the notch (with
    /// `--preview-open`, the panel stays open on it; with `--preview-convert-to FORMAT`,
    /// it's converted).
    private func runPreviewFlags() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--preview-convert"), index + 1 < arguments.count {
            let paths = arguments[(index + 1)...].prefix { !$0.hasPrefix("-") }
            convert.stage(paths.map { URL(fileURLWithPath: $0) })
            // `--preview-convert-to FORMAT` (a `ConvertTarget`, e.g. pdf or powerPoint)
            // then converts it, as a click on that format would.
            if let index = arguments.firstIndex(of: "--preview-convert-to"), index + 1 < arguments.count,
               let target = ConvertTarget(rawValue: arguments[index + 1]) {
                Task { [convert] in
                    try? await Task.sleep(for: .seconds(1))
                    convert.convert(to: target)
                }
            }
        }
        // `--preview-ask QUESTION` asks about that file, with a stand-in for Apple's AI
        // (`AskPreview`); "" only opens the box, and without a question it's summarised
        // or asked from the panel.
        if let index = arguments.firstIndex(of: "--preview-ask"), index + 1 < arguments.count,
           !arguments[index + 1].hasPrefix("-") {
            Task { [ask] in
                try? await Task.sleep(for: .seconds(1))
                ask.open()
                ask.draft = arguments[index + 1]
                ask.submit()
            }
        }
        // `--preview-battery` shows a made-up battery charging in the header.
        if arguments.contains("--preview-battery") { battery.showDemo() }
        // `--preview-agents` shows a made-up Claude Code session waiting.
        if arguments.contains("--preview-agents") { agents.showDemo() }
        // `--preview-agents-several` shows three, to choose from.
        if arguments.contains("--preview-agents-several") { agents.showDemo(several: true) }
        // `--preview-agent-done` shows one that finished something long.
        if arguments.contains("--preview-agent-done") { agents.showDemo(done: true) }
        // `--preview-sessions` lists made-up sessions in the panel.
        if arguments.contains("--preview-sessions") {
            agentSessions.showDemo()
            Task { [viewModel] in
                try? await Task.sleep(for: .seconds(0.5))
                viewModel?.showingAgents = true
            }
        }
        // `--preview-awake` turns Keep Awake on; `--preview-awake SECONDS` for that long.
        if let index = arguments.firstIndex(of: "--preview-awake") {
            if index + 1 < arguments.count, let seconds = Double(arguments[index + 1]) {
                keepAwake.turnOn(seconds: seconds)
            } else {
                keepAwake.turnOn()
            }
        }
        // `--preview-pomodoro` does what `--preview-timer` does, with a Pomodoro.
        if arguments.contains("--preview-timer") || arguments.contains("--preview-pomodoro") {
            if arguments.contains("--preview-pomodoro") { timer.startPomodoro() } else { timer.start(minutes: 25) }
            Task { [viewModel] in
                try? await Task.sleep(for: .seconds(0.5))
                viewModel?.showingTimer = true
            }
        }
        // `--preview-swap` flips the right column between calendar and timer every 2 s,
        // for checking the swap transition (the camera is deliberately left out).
        if arguments.contains("--preview-swap") {
            Task { [viewModel] in
                while true {
                    try? await Task.sleep(for: .seconds(2))
                    viewModel?.showingTimer.toggle()
                }
            }
        }
        if arguments.contains("--preview-hud") {
            Task { [viewModel] in
                let samples: [LiveActivity] = [
                    .volume(level: 0.5, muted: false),
                    .brightness(level: 0.75),
                    .headphones(name: "AirPods Pro", symbol: HeadphoneMonitor.symbol(for: "AirPods Pro")),
                    .charging(level: 0),
                ]
                while true {
                    for sample in samples {
                        try? await Task.sleep(for: .seconds(2))
                        viewModel?.flash(sample, seconds: 1.8)
                    }
                }
            }
        }
    }

    /// Shown only while Settings or the welcome is open (the app has a menu bar only
    /// then). It gives those windows the standard keys: ⌘, for Settings, ⌘W to close,
    /// and editing.
    ///
    /// ⌘Q closes the window rather than quitting: with a Dock icon showing, it's an
    /// easy way to dismiss Settings, but quitting would silently stop the notch until
    /// the next login. Quit is still in this menu, Settings and the Dock menu.
    private static func makeMainMenu() -> NSMenu {
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            items.forEach(submenu.addItem)
            item.submenu = submenu
            return item
        }
        let main = NSMenu()
        main.addItem(menu("Yihao's Notch", [
            NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ","),
            .separator(),
            NSMenuItem(title: "Quit Yihao's Notch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""),
            closeOnCommandQ,
        ]))
        main.addItem(menu("Edit", [
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ]))
        main.addItem(menu("Window", [
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ]))
        return main
    }

    private static var closeOnCommandQ: NSMenuItem {
        let item = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "q")
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    @objc private func showSettings() {
        SettingsWindowController.shared.show()
    }

    /// Quitting mid-clean (a newer copy taking over, say) gives the keyboard back
    /// first. (The session also hears this itself; ending twice does nothing.) Working
    /// copies of people's files go too; what that misses goes at the next launch.
    func applicationWillTerminate(_ notification: Notification) {
        arrival?.willQuit()
        guard launched else { return }
        cleaner.interrupt()
        convert.quitting()
        WorkFolder.convert.removeOwn()
        WorkFolder.ask.removeOwn()
    }

    // Opening the app again (e.g. from Finder or Spotlight) shows Settings, or the
    // welcome if it hasn't been finished.
    // An update dragged over the running copy reaches it here too, so that starts the
    // new version instead, through the updater: never in the middle of a conversion or
    // Clean Keyboard, and only once.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard launched else { return false }
        if updates.reopened() { return false }
        if settings.needsWelcome {
            WelcomeWindowController.shared.show()
        } else {
            SettingsWindowController.shared.show()
        }
        return false
    }
}
