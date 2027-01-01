import ServiceManagement
import SwiftUI

/// The app's native controls, painted black to match the notch and the welcome
/// screen. Words follow the README: "the notch" is the closed state, "the panel" the
/// open one. Permission rows only appear when something is blocking a feature.
struct SettingsView: View {
    @Bindable var settings: AppSettings
    let calendar: CalendarService
    let mediaKeys: MediaKeyController
    let updates: UpdateService
    let agents: AgentService
    let blocked: BlockedPlayers

    @State private var loginItemStatus = SMAppService.mainApp.status
    @State private var choosingCalendars = false

    var body: some View {
        VStack(spacing: 0) {
            form
            footer
        }
        .frame(width: Self.width, height: Self.height)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Picks up an approval made in System Settings while this window was open.
            loginItemStatus = SMAppService.mainApp.status
            agents.refreshConnections()
            blocked.look()
        }
        .onAppear {
            agents.refreshConnections()
            blocked.look()
        }
    }

    private var form: some View {
        Form {
            Section("General") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Open the panel by", selection: $settings.openTrigger) {
                        Text("Hovering").tag(OpenTrigger.hover)
                        Text("Clicking").tag(OpenTrigger.click)
                    }
                    .pickerStyle(.segmented)
                    Caption("Or swipe down on the notch with two fingers.")
                }
                if settings.openTrigger == .hover {
                    LabeledContent("Hover delay") {
                        HStack(spacing: 10) {
                            // No step, so no tick marks; the value snaps to tenths instead.
                            Slider(value: Binding(get: { settings.hoverDelay },
                                                  set: { settings.hoverDelay = ($0 * 10).rounded() / 10 }),
                                   in: 0.2...1.2)
                                .frame(width: 160)
                            Text(String(format: "%.1f s", settings.hoverDelay))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                if PanelLook.offersGlass {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Look of the open panel", selection: $settings.panelLook) {
                            Text("Black").tag(PanelLook.black)
                            Text("Glass").tag(PanelLook.glass)
                        }
                        .pickerStyle(.segmented)
                        Caption(settings.panelLook == .glass && PanelLook.needsSolid
                            ? "Black for now: Reduce Transparency or Increase Contrast is on in System Settings."
                            : "Glass lets a little of what's behind it through. The closed notch stays black.")
                    }
                }
                // On a desktop Mac, off would leave the app with nowhere to be.
                if BatteryService.isLaptop {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Show on a screen without a notch", isOn: $settings.showWithoutNotch)
                        Caption("With the lid closed, say: a small black lip at the top of the main display. With it off, open the app again to get back here.")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Haptic feedback", isOn: $settings.hapticsEnabled)
                    Caption("When the panel opens, as you scroll through days, and when a timer ends.")
                }
                Toggle("Open at login", isOn: launchAtLogin)
                // macOS can accept the registration but hold it until the user approves
                // it in Login Items, so the switch alone would claim it's on.
                if loginItemStatus == .requiresApproval {
                    LabeledContent("Needs your approval in System Settings") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                UpdateRow(updates: updates)
                Toggle("Check for updates daily", isOn: $settings.checkForUpdates)
            }

            Section("Calendar") {
                Toggle("Show calendar in the panel", isOn: $settings.calendarEnabled)
                    .onChange(of: settings.calendarEnabled) { _, enabled in
                        // The user just switched it on, so asking now is in context.
                        if enabled { calendar.start(requestingAccess: true) } else { calendar.stop() }
                    }
                Picker("Countdown in the notch", selection: $settings.eventReminderMinutes) {
                    Text("Off").tag(0)
                    Text("2 min before").tag(2)
                    Text("5 min before").tag(5)
                    Text("10 min before").tag(10)
                }
                // The countdown comes from the calendar.
                .disabled(!settings.calendarEnabled)
                if settings.calendarEnabled, calendar.access == .granted, !calendar.calendars.isEmpty {
                    LabeledContent("Calendars") {
                        Button(calendarsSummary) { choosingCalendars = true }
                            .popover(isPresented: $choosingCalendars, arrowEdge: .trailing) {
                                CalendarPicker(calendars: calendar.calendars, hidden: $settings.hiddenCalendars)
                            }
                    }
                }
                if settings.calendarEnabled, calendar.access != .granted {
                    LabeledContent("Calendar access is off") {
                        if calendar.access == .notDetermined {
                            Button("Allow…") { calendar.requestAccess() }
                        } else {
                            Button("Open Privacy Settings…") { calendar.openPrivacySettings() }
                        }
                    }
                }
            }

            Section("Music") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Synced lyrics", isOn: $settings.showLyrics)
                    Caption("Looked up on LRCLIB using the track's title, artist, album and length.")
                }
                // Only when macOS was told no: otherwise the buttons do nothing, unexplained.
                ForEach(blocked.players, id: \.self) { player in
                    LabeledContent("Not allowed to control \(player.appName)") {
                        Button("Open Privacy Settings…") { WelcomePermissions.openPrivacySettings("Privacy_Automation") }
                    }
                }
            }

            Section {
                Toggle("Convert files dropped on the notch", isOn: $settings.convertDropEnabled)
                Picker("Save converted files to", selection: saveChoice) {
                    Text("Downloads").tag(SaveChoice.downloads)
                    Text("Same folder as the original").tag(SaveChoice.original)
                    if !settings.convertFolder.isEmpty {
                        Text(FileManager.default.displayName(atPath: settings.convertFolder)).tag(SaveChoice.folder)
                    }
                    Divider()
                    Text("Other Folder…").tag(SaveChoice.choose)
                }
                .disabled(!settings.convertDropEnabled)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Remove location from photos and videos", isOn: $settings.convertStripLocation)
                    Caption("The coordinates and, in photos, a written address too.")
                }
                .disabled(!settings.convertDropEnabled)
                // One switch for the app that lays documents out: Word, or Pages for Word
                // files without it.
                if ConvertApp.isInstalled(.word) {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Use Microsoft Word for documents", isOn: $settings.convertUseWord)
                        Caption("Word lays PDFs out exactly as it prints them. macOS and Word each ask once, the first time.")
                    }
                    .disabled(!settings.convertDropEnabled)
                } else if ConvertApp.isInstalled(.pages) {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Use Pages for Word documents", isOn: $settings.convertUseWord)
                        Caption("Pages keeps their pictures and layout in PDFs. macOS asks once, the first time.")
                    }
                    .disabled(!settings.convertDropEnabled)
                }
            } header: {
                Text("Converting")
            } footer: {
                Caption("Drop photos, PDFs, documents, slides, spreadsheets, video or audio on the notch. Conversion runs on your Mac. Some documents can cause apps like Word to download linked content. Only convert files you trust.")
                    .padding(.leading, 10)
            }

            Section("In the notch") {
                Toggle("Music while it's playing", isOn: $settings.showMusicActivity)
                if BatteryService.isLaptop {
                    Toggle("Charging and low battery", isOn: $settings.showBatteryActivity)
                }
                Toggle("Headphones connecting", isOn: $settings.showHeadphonesActivity)
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Sessions in the panel", isOn: $settings.showAgentSessions)
                    Caption("What Claude Code and Codex are doing on this Mac, and the tokens each session has used. Read from their own files, only while the panel is open. Codex has to be connected to show as waiting.")
                }
                ForEach(CodingAgent.allCases) { AgentRow(agent: $0, agents: agents) }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Say when a long task is done", isOn: $settings.showAgentDone)
                    Caption("After a minute or more of work. Only for a few seconds if you're already in its app.")
                }
                .disabled(agents.connected.isEmpty)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Codex limits in the panel", isOn: $settings.showCodexUsage)
                    Caption("How much of your plan's five hours and week is used, as Codex notes it on this Mac after each reply. Only those numbers are taken from its files.")
                }
            } header: {
                Text("Coding agents")
            } footer: {
                Caption("Connected, an agent shows in the notch when a session on this Mac is waiting for you. Click it to go there, or to choose when several are. Connect adds hooks to the agent's own settings and keeps a copy of the file. Only the project's folder and the time are noted, never what was said.")
                    .padding(.leading, 10)
            }

            Section {
                Toggle("Show in the notch", isOn: $settings.replaceSystemHUD)
                    .onChange(of: settings.replaceSystemHUD) { _, enabled in
                        if enabled { mediaKeys.enable(prompt: true) } else { mediaKeys.disable() }
                    }
                if settings.replaceSystemHUD && !mediaKeys.isRunning && !mediaKeys.isPaused {
                    LabeledContent("Needs “\(ControlPermission.name)”") {
                        Button("Open Privacy Settings…") {
                            mediaKeys.refreshPermission()
                            mediaKeys.openAccessibilitySettings()
                        }
                        .help(ControlPermission.byHand)
                    }
                }
            } header: {
                Text("Volume and brightness")
            } footer: {
                Caption("Replaces the macOS pop-up, without its sound. Brightness is for the built-in screen; for any other, macOS keeps its own. With an external keyboard, key presses are checked only for its brightness keys.")
                    .padding(.leading, 10)
            }

            Section {
                Picker("Keyboard and \(PointingDevice.name) stay off for", selection: $settings.cleanKeyboardSeconds) {
                    ForEach(AppSettings.cleanKeyboardChoices, id: \.self) { seconds in
                        Text(seconds == 60 ? "1 minute" : "\(seconds) seconds").tag(seconds)
                    }
                }
            } header: {
                Text("Clean Keyboard")
            } footer: {
                Caption("Right-click the gear in the panel and choose Clean Keyboard."
                    + (touchIDEndsCleaning ? " Only Touch ID ends it early, by locking the Mac." : " It ends on its own."))
                    .padding(.leading, 10)
            }

        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Outside the scrolling form, so Quit is always in view (the tour promises the
    /// gear leads to it).
    private var footer: some View {
        HStack(spacing: 12) {
            Text("Yihao's Notch \(Self.version)")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
                .textSelection(.enabled)
            Spacer()
            Button("Show Tour…") { WelcomeWindowController.shared.show(page: 1) }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondary)
            Button("Quit") { NSApp.terminate(nil) }
                .controlSize(.small)
                .help("Stops the notch until Yihao's Notch is opened again")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    static let width: CGFloat = 480

    private enum SaveChoice: Hashable { case downloads, original, folder, choose }

    private var saveChoice: Binding<SaveChoice> {
        Binding {
            switch settings.convertSaveLocation {
            case .downloads: .downloads
            case .original: .original
            case .folder: settings.convertFolder.isEmpty ? .downloads : .folder
            }
        } set: { choice in
            switch choice {
            case .downloads: settings.convertSaveLocation = .downloads
            case .original: settings.convertSaveLocation = .original
            case .folder: settings.convertSaveLocation = .folder
            case .choose: chooseFolder()
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where converted files are saved."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.convertFolder = url.path
        settings.convertSaveLocation = .folder
    }

    private var calendarsSummary: String {
        let shown = calendar.calendars.filter { !settings.hiddenCalendars.contains($0.id) }.count
        return shown == calendar.calendars.count ? "All" : "\(shown) of \(calendar.calendars.count)"
    }

    private var checked: String {
        guard let date = updates.lastChecked else { return "" }
        let time = Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month().hour().minute())
        return " Checked at \(time)."
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// As tall as fits, up to 900 pt: the form scrolls (it has more sections than fit
    /// on most screens), and Quit stays in the footer. At the largest text sizes a 13"
    /// MacBook Air has only about 640 points to spare.
    static var height: CGFloat {
        let available = (ScreenLocator.host?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        return max(360, min(900, available - 60))
    }

    private var launchAtLogin: Binding<Bool> {
        Binding {
            loginItemStatus == .enabled || loginItemStatus == .requiresApproval
        } set: { enabled in
            if enabled {
                try? SMAppService.mainApp.register()
            } else {
                try? SMAppService.mainApp.unregister()
            }
            loginItemStatus = SMAppService.mainApp.status
        }
    }
}

/// Where updates stand, and the one action that makes sense right now.
private struct UpdateRow: View {
    let updates: UpdateService

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if updates.state == .checking || updates.state == .installing {
                    ProgressView().controlSize(.small)
                }
                ForEach(updates.actions, id: \.self) { action in
                    if action == .whatsNew {
                        Button(title(action)) { updates.perform(action) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.secondary)
                    } else {
                        Button(title(action)) { updates.perform(action) }
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Updates")
                Caption(status)
            }
        }
    }

    private func title(_ action: UpdateService.Action) -> String {
        switch action {
        case .whatsNew: "What's New"
        case .update: "Update"
        case .tryAgain: "Try Again"
        case .downloadPage: "Download Page…"
        case .privacySettings: "Open Privacy Settings…"
        case .checkNow: "Check Now"
        case .restart: "Restart"
        case .showInFinder: "Show in Finder"
        }
    }

    private var status: String {
        switch updates.state {
        case .idle: "Version \(Self.version)"
        case .checking: "Checking…"
        case .upToDate: "Version \(Self.version) is the latest.\(checked)"
        case .available(let release): "Version \(release.version) is available."
        case .installing: "Downloading and installing; it restarts by itself."
        case .waitingToRestart(let version): "Version \(version) is installed. \((updates.waitingFor ?? .conversion).text)"
        case .restartFailed(let version): "Version \(version) is installed but couldn't restart by itself. Restart to use it."
        case .checkFailed(let answered):
            answered ? "GitHub didn't give a usable answer. Try again later." : "Couldn't reach GitHub. Check your connection."
        case .installFailed(_, let reason): reason.description
        case .didntStart(let version, nil): "Version \(version) didn't start, so version \(Self.version) is back."
        case .didntStart(let version, _): """
            Version \(version) didn't start, and version \(Self.version) couldn't be put back in its place. \
            It's running from another folder.
            """
        }
    }

    private var checked: String {
        guard let date = updates.lastChecked else { return "" }
        let time = Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month().hour().minute())
        return " Checked at \(time)."
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// One coding agent, connected or not.
private struct AgentRow: View {
    let agent: CodingAgent
    let agents: AgentService

    private var isConnected: Bool { agents.connected.contains(agent) }

    var body: some View {
        LabeledContent {
            if isConnected {
                Button("Disconnect") { agents.disconnect(agent) }
                    .disabled(agents.busy)
                    .accessibilityLabel("Disconnect \(agent.fullName)")
            } else {
                Button("Connect") { agents.connect(agent) }
                    .disabled(agents.busy || !agents.present.contains(agent))
                    .accessibilityLabel("Connect \(agent.fullName)")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.fullName)
                if let status { Caption(status) }
            }
        }
    }

    private var status: String? {
        if let problem = agents.problem, problem.agent == agent { return problem.text }
        guard isConnected else {
            return agents.present.contains(agent) ? nil : "Not found on this Mac."
        }
        switch agent {
        case .claude: return "Connected."
        // Until then Codex skips them without a word.
        case .codex: return "Connected. Codex runs new hooks only once you trust them: in Codex, open Settings › Hooks."
        }
    }
}

/// Which calendars the panel and the countdown use, grouped by account.
private struct CalendarPicker: View {
    let calendars: [CalendarSource]
    @Binding var hidden: Set<String>

    /// Account identifiers in list order.
    private var accounts: [String] {
        calendars.map(\.accountID).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(accounts, id: \.self) { account in
                    let members = calendars.filter { $0.accountID == account }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(members.first?.account ?? "")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                        ForEach(members) { source in
                            Toggle(isOn: shown(source.id)) {
                                HStack(spacing: 6) {
                                    Circle().fill(source.color).frame(width: 8, height: 8)
                                    Text(source.title).lineLimit(1)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
            .padding(16)
            .frame(width: 260, alignment: .leading)
        }
        .frame(maxHeight: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding {
            !hidden.contains(id)
        } set: { show in
            if show { hidden.remove(id) } else { hidden.insert(id) }
        }
    }
}

/// A short explanatory line under a control or section.
private struct Caption: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.tertiary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            // Section footers would otherwise sit at the trailing edge.
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
