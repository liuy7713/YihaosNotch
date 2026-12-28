import SwiftUI

/// Three short pages shown on first launch: what the app is, how to open it, and the
/// permissions it can use, each asked for on its own with a reason.
struct WelcomeView: View {
    let settings: AppSettings
    let calendar: CalendarService
    let mediaKeys: MediaKeyController
    let permissions: WelcomePermissions
    let onFinish: () -> Void
    /// Where the welcome is, so a first welcome put away can resume there.
    var onPageChange: (Int) -> Void = { _ in }

    @State private var page: Int
    @State private var forward = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pageCount = 3

    init(settings: AppSettings, calendar: CalendarService, mediaKeys: MediaKeyController,
         permissions: WelcomePermissions, onFinish: @escaping () -> Void,
         onPageChange: @escaping (Int) -> Void = { _ in }, startPage: Int = 0) {
        self.settings = settings
        self.calendar = calendar
        self.mediaKeys = mediaKeys
        self.permissions = permissions
        self.onFinish = onFinish
        self.onPageChange = onPageChange
        _page = State(initialValue: min(max(startPage, 0), 2))
    }

    /// Tall enough for the tour's nine tips around its demo, and short enough, with its
    /// title bar, for a 720-point screen with the Dock showing.
    static let size = NSSize(width: 640, height: 570)

    /// Development aid: `--preview-welcome N` opens the welcome screen at page N (0–2).
    static var previewPage: Int {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--preview-welcome"), index + 1 < arguments.count,
              let page = Int(arguments[index + 1]) else { return 0 }
        return min(max(page, 0), 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch page {
                case 0: HelloPage()
                case 1: HowToPage(returning: !settings.isFirstRun)
                default: PermissionsPage(settings: settings, calendar: calendar,
                                         mediaKeys: mediaKeys, permissions: permissions)
                }
            }
            .id(page)
            .transition(pageTransition)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onChange(of: page) { _, page in onPageChange(page) }
    }

    private var isLastPage: Bool { page == pageCount - 1 }

    private var footer: some View {
        HStack(spacing: 6) {
            ForEach(0..<pageCount, id: \.self) { index in
                Capsule()
                    .fill(index == page ? Theme.primary : Theme.fillStrong)
                    .frame(width: index == page ? 18 : 6, height: 6)
            }
            .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: page)
            .accessibilityHidden(true)

            Spacer()

            if page > 0 {
                Button("Back") { go(to: page - 1) }
                    .buttonStyle(WelcomeTextButtonStyle())
            }
            // Reopened from Settings, it's just being looked at again.
            let finishTitle = settings.isFirstRun ? "Start Using Yihao's Notch" : "Done"
            Button(isLastPage ? finishTitle : "Continue") {
                if isLastPage { onFinish() } else { go(to: page + 1) }
            }
            .buttonStyle(WelcomePrimaryButtonStyle())
            // Return moves on, but never finishes: a Return typed into another app just
            // as this window takes focus mustn't skip the permissions.
            .keyboardShortcut(isLastPage ? nil : .defaultAction)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .padding(.top, 8)
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let shift: CGFloat = forward ? 28 : -28
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: shift)).animation(Theme.swap.delay(0.06)),
            removal: .opacity.combined(with: .offset(x: -shift)).animation(.easeOut(duration: 0.14))
        )
    }

    private func go(to newPage: Int) {
        forward = newPage > page
        withAnimation(Theme.swapAnimation(reduceMotion: reduceMotion)) { page = newPage }
    }
}

// MARK: Pages

private struct HelloPage: View {
    private var problem: (title: String, detail: String)? {
        if WelcomePermissions.isRunningFromDiskImage {
            return ("Move it to Applications first",
                    "It's running from the disk image, so it would disappear when that's ejected. Quit it, drag Yihao's Notch into Applications and open it from there.")
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                .accessibilityHidden(true)
            Text("Yihao's Notch")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .padding(.top, 18)
            Text("What's playing in Music or Spotify, your next meeting\nand a timer, "
                + (ScreenLocator.host?.geometry.isDrawn == true ? "at the top of your screen." : "right in the notch."))
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 8)

            if let problem {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.yellow.opacity(0.9))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(problem.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.primary)
                        Text(problem.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        // ⌘Q closes windows rather than quitting, and Esc can't skip the
                        // first welcome, so quitting gets a button of its own here.
                        if WelcomePermissions.isRunningFromDiskImage {
                            Button("Quit") { NSApp.terminate(nil) }
                                .controlSize(.small)
                                .padding(.top, 6)
                        }
                    }
                }
                .padding(14)
                .frame(width: 420, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))
                .padding(.top, 26)
            }
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .padding(.top, 40)
    }
}

private struct HowToPage: View {
    /// Someone updating: show what's new first.
    let returning: Bool
    @State private var activeTip = 0
    /// The app is on a screen without a notch.
    @State private var isDrawn = Self.isDrawnNow
    private static var isDrawnNow: Bool { ScreenLocator.host?.geometry.isDrawn ?? false }
    /// This Mac has Apple's AI, so there's asking to show.
    private let canAsk = if #available(macOS 26, *) { AppleModel.current != nil } else { false }

    /// In the order of the demo's scenes.
    private var tips: [(symbol: String, title: String, detail: String)] {
        [("bell", "It speaks up on its own",
          "What's playing, your next meeting" + (BatteryService.isLaptop ? ", a running timer or your charger." : " or a running timer.")
              + " Click to go to it."),
         ("cursorarrow", "Rest the pointer on it to open",
          "Or swipe down on it with two fingers. Move away to close."),
         ("cursorarrow.rays", "Click around the panel",
          "The clock is a timer, the cup keeps your Mac awake, and the camera is a mirror."),
         ("arrow.down.doc", "Drop files on it",
          (canAsk ? "Convert them, pick a PDF's pages, or ask about them." : "Convert them or pick a PDF's pages.")
              + " The last result waits in the tray."),
         ("keyboard", "Clean the keyboard",
          "Right-click the gear. Keys and \(PointingDevice.name) turn off while you wipe."),
         ("tray.full", "Collect files, then merge them",
          "It holds what you drop while you find the rest. Drag them into order."),
         ("terminal", "Keep up with your agents",
          "Click to go to the one that needs you. Turn it on in Settings."),
         ("repeat", "Focus in rounds",
          "Click the clock, then Pomodoro: 25 minutes on, 5 off, until you stop it."),
         ("display", "It works without a notch too",
          "Your main display gets a small black lip, which pops out as you drag a file.")]
    }

    private func tip(_ index: Int) -> some View {
        Tip(symbol: tips[index].symbol, title: tips[index].title, detail: tips[index].detail,
            isActive: activeTip == index)
    }

    var body: some View {
        VStack(spacing: 0) {
            PageTitle(isDrawn ? "It lives at the top of the screen" : "It lives in the notch",
                      subtitle: "Quiet until something's happening. Open it whenever you like.")
            HStack(alignment: .top, spacing: 30) {
                // The first tips go under the demo, so nine fit without a taller window
                // than a small screen has room for.
                VStack(alignment: .leading, spacing: 9) {
                    NotchDemo(activeTip: $activeTip, startsWithNew: returning, isDrawnHere: isDrawn, canAsk: canAsk)
                        .padding(.bottom, 9)
                    ForEach(tips.indices.prefix(3), id: \.self, content: tip)
                }
                .frame(width: 280, alignment: .leading)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(tips.indices.dropFirst(3), id: \.self, content: tip)
                }
                .frame(width: 250, alignment: .leading)
            }
            .padding(.top, 26)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 36)
        .padding(.top, 36)
        // The lid was opened or closed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            isDrawn = Self.isDrawnNow
        }
    }
}

private struct PermissionsPage: View {
    @Bindable var settings: AppSettings
    let calendar: CalendarService
    let mediaKeys: MediaKeyController
    let permissions: WelcomePermissions

    var body: some View {
        VStack(spacing: 0) {
            PageTitle("Choose what it can use",
                      subtitle: "Your calendar and camera never leave this Mac. You can change any of this later in Settings.")
            VStack(spacing: 0) {
                PermissionRow(symbol: "calendar", title: "Calendar",
                              detail: "Your events, with one click to join Zoom, Teams, Meet or Webex.") {
                    PermissionControl(name: "Calendar", state: permissions.calendar,
                                      allow: { permissions.requestCalendar(using: calendar) },
                                      openSettings: { WelcomePermissions.openPrivacySettings("Privacy_Calendars") })
                }
                Divider().overlay(Theme.hairline)
                PermissionRow(symbol: "music.note", title: musicTitle,
                              detail: musicDetail) {
                    if permissions.askingMusic {
                        ProgressView().controlSize(.small)
                    } else {
                        PermissionControl(name: musicTitle, state: permissions.music,
                                          allow: { permissions.requestMusic() },
                                          openSettings: { WelcomePermissions.openPrivacySettings("Privacy_Automation") })
                    }
                }
                Divider().overlay(Theme.hairline)
                PermissionRow(symbol: "camera", title: "Camera mirror",
                              detail: permissions.camera == .notRunning
                                  ? "No camera is connected now. Asked the first time you use the mirror with one."
                                  : "A quick look before a call. Only on while the mirror is open.") {
                    PermissionControl(name: "Camera", state: permissions.camera,
                                      allow: { permissions.requestCamera() },
                                      openSettings: { WelcomePermissions.openPrivacySettings("Privacy_Camera") })
                }
                Divider().overlay(Theme.hairline)
                // Brightness is only for a built-in screen (see MediaKeyController).
                PermissionRow(symbol: "speaker.wave.2",
                              title: ScreenLocator.builtInScreen == nil ? "Volume" : "Volume and brightness",
                              detail: "Instead of the big pop-up. Needs “\(ControlPermission.name)” (an admin).") {
                    hudControl
                }
                Divider().overlay(Theme.hairline)
                PermissionRow(symbol: "power", title: "Open at login",
                              detail: "Keeps it in your notch after a restart.") {
                    // Applied when the welcome closes (see WelcomePermissions).
                    Toggle("Open at login", isOn: Binding(get: { permissions.wantsLaunchAtLogin },
                                             set: { permissions.wantsLaunchAtLogin = $0 }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.fill))
            .padding(.top, 22)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 44)
        .padding(.top, 36)
        // Statuses are only watched while they're on screen; the window controller also
        // stops this when the window closes.
        .onAppear { permissions.startWatching() }
        .onDisappear { permissions.stopWatching() }
    }

    private var musicTitle: String {
        let names = permissions.installedPlayers.map(\.appName)
        return names.isEmpty ? "Music" : names.joined(separator: " and ")
    }

    private var musicDetail: String {
        permissions.music == .notRunning
            ? "What's playing, with controls. Asked the first time you play music."
            : "What's playing, with controls and lyrics, found on LRCLIB by track name. Lyrics can be turned off in Settings."
    }

    /// A switch, so it can be turned off again here; while it's on but Accessibility
    /// hasn't been allowed yet, a button leads to the setting.
    @ViewBuilder private var hudControl: some View {
        HStack(spacing: 10) {
            if settings.replaceSystemHUD, !mediaKeys.isRunning, !mediaKeys.isPaused {
                Button("Open Settings…") {
                    mediaKeys.refreshPermission()
                    mediaKeys.openAccessibilitySettings()
                }
                .buttonStyle(WelcomeSmallButtonStyle())
            }
            Toggle("Volume and brightness in the notch", isOn: Binding(
                get: { settings.replaceSystemHUD },
                set: { enabled in
                    settings.replaceSystemHUD = enabled
                    if enabled { mediaKeys.enable(prompt: true) } else { mediaKeys.disable() }
                }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

// MARK: Pieces

private struct PageTitle: View {
    let title: String
    let subtitle: String

    init(_ title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Theme.primary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
    }
}

private struct Tip: View {
    let symbol: String
    let title: String
    let detail: String
    let isActive: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isActive ? Theme.primary : Theme.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isActive ? Theme.primary : Theme.secondary)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(.easeOut(duration: 0.25), value: isActive)
    }
}

private struct PermissionRow<Control: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                // Up to two lines: a wider control (Open Settings…) leaves less room,
                // and what a permission is for is worth reading in full.
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control()
                .frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
    }
}

private struct PermissionControl: View {
    /// For VoiceOver: "Allow Calendar" rather than a row of identical "Allow" buttons.
    let name: String
    let state: PermissionState
    let allow: () -> Void
    let openSettings: () -> Void

    var body: some View {
        ZStack(alignment: .trailing) {
            switch state {
            case .allowed:
                AllowedLabel()
            case .denied:
                Button("Open Settings…", action: openSettings)
                    .buttonStyle(WelcomeSmallButtonStyle())
                    .accessibilityLabel("Open Settings to allow \(name)")
            case .notAsked:
                Button("Allow", action: allow)
                    .buttonStyle(WelcomeSmallButtonStyle())
                    .accessibilityLabel("Allow \(name)")
            case .notRunning:
                // Nothing to press yet; the row's description says when it's asked.
                EmptyView()
            }
        }
        .animation(.easeOut(duration: 0.2), value: state)
    }
}

private struct AllowedLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Label("Allowed", systemImage: "checkmark")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.charge)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
    }
}

// MARK: Button styles

/// With Reduce Motion a press only dims, as `PressableStyle`.
private struct WelcomePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Primary(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct Primary: View {
        let label: Configuration.Label
        let isPressed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .frame(height: 32)
                .background(Capsule().fill(Color.white.opacity(isPressed ? 0.75 : 0.94)))
                .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.2, dampingFraction: 0.7),
                           value: isPressed)
        }
    }
}

private struct WelcomeTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Theme.primary : Theme.secondary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: 16)
    }
}

private struct WelcomeSmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.primary)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(Capsule().fill(configuration.isPressed ? Theme.fill : Theme.fillStrong))
    }
}
