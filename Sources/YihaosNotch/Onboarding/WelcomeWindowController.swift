import AppKit
import SwiftUI

/// How the welcome window was closed.
enum WelcomeClose { case finished, dismissed }

/// What closing the welcome does. Finishing it (its last button) completes it and
/// applies "Open at login". Closing a first welcome any other way (the red button)
/// only puts it away: nothing is set up, and it comes back where it was when the app
/// is opened again. A returning user's tour has nothing to set up, so it's done
/// either way.
struct WelcomeClosing {
    var applyLaunchAtLogin: () -> Void
    var complete: () -> Void

    /// Returns whether the welcome is now complete.
    @discardableResult
    func close(_ how: WelcomeClose, firstRun: Bool) -> Bool {
        guard how == .finished || !firstRun else { return false }
        applyLaunchAtLogin()
        complete()
        return true
    }
}

/// The permissions page of a welcome, the "Open at login" switch with it, kept from
/// one opening to the next until the welcome is completed: a first welcome put away
/// with the red button comes back as it was left.
@MainActor
final class WelcomeSession {
    private(set) var permissions: WelcomePermissions?
    private let make: (_ firstRun: Bool) -> WelcomePermissions

    init(make: @escaping (_ firstRun: Bool) -> WelcomePermissions = { WelcomePermissions(firstRun: $0) }) {
        self.make = make
    }

    /// The permissions to show: those of the welcome put away, if there is one.
    func open(firstRun: Bool) -> WelcomePermissions {
        if let permissions { return permissions }
        let made = make(firstRun)
        permissions = made
        return made
    }

    /// Returns whether the welcome is now complete (see `WelcomeClosing`); only then
    /// does the next opening start afresh.
    @discardableResult
    func close(_ how: WelcomeClose, firstRun: Bool, complete: @escaping () -> Void) -> Bool {
        permissions?.stopWatching()
        let closing = WelcomeClosing(applyLaunchAtLogin: { [permissions] in permissions?.applyLaunchAtLogin() },
                                     complete: complete)
        guard closing.close(how, firstRun: firstRun) else { return false }
        permissions = nil
        return true
    }
}

@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    static let shared = WelcomeWindowController()

    /// Called when the welcome is completed (see `WelcomeClosing`).
    var onFinish: (() -> Void)?

    private var window: NSWindow?
    private let session = WelcomeSession()
    private var settings: AppSettings?
    private var makeView: ((_ page: Int, _ permissions: WelcomePermissions, _ finish: @escaping () -> Void,
                            _ pageChanged: @escaping (Int) -> Void) -> WelcomeView)?
    /// Set by the welcome's last button just before it closes the window.
    private var finishing = false
    /// Where a first welcome closed with the red button was, to resume there.
    private var resumePage: Int?

    /// Whether any of it can be seen: not behind other windows or on another Space.
    var isSeen: Bool { window?.occlusionState.contains(.visible) ?? true }

    func configure(settings: AppSettings, calendar: CalendarService, mediaKeys: MediaKeyController) {
        self.settings = settings
        makeView = { page, permissions, finish, pageChanged in
            WelcomeView(settings: settings, calendar: calendar, mediaKeys: mediaKeys,
                        permissions: permissions, onFinish: finish, onPageChange: pageChanged, startPage: page)
        }
    }

    /// Opens the welcome at `page` (Settings' Help opens it at the tour, page 1), or
    /// where an unfinished welcome was put away. If it's already open, it's just
    /// brought forward where it is.
    func show(page: Int? = nil) {
        if window == nil, let makeView {
            let page = page ?? resumePage ?? WelcomeView.previewPage
            resumePage = page
            let permissions = session.open(firstRun: settings?.isFirstRun ?? true)
            let view = makeView(page, permissions, { [weak self] in
                self?.finishing = true
                self?.window?.close()
            }, { [weak self] in self?.resumePage = $0 })
            let hosting = NSHostingController(rootView: view)
            // Sized here, once, so it can be placed: sized by SwiftUI after it appears,
            // it was placed while tiny and then grew off to one side.
            hosting.sizingOptions = []
            let window = EscapeClosingWindow(contentViewController: hosting)
            window.closesFromKeyboard = !(settings?.isFirstRun ?? true)
            window.title = "Welcome to Yihao's Notch"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.backgroundColor = .black
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.delegate = self
            // Only the close button: the others would just sit there disabled.
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            // The view's size plus the transparent title bar it sits beneath, as Settings.
            let content = NSRect(origin: .zero, size: WelcomeView.size)
            window.setContentSize(NSWindow.frameRect(forContentRect: content, styleMask: [.titled, .closable]).size)
            window.placeUnderNotch()
            self.window = window
        }
        // A Dock icon while it's open: it can't be buried out of reach, and it gets the
        // keyboard (see DockPresence).
        DockPresence.shared.show(for: "welcome")
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if session.close(finishing ? .finished : .dismissed, firstRun: settings?.isFirstRun ?? true,
                         complete: { [weak self] in self?.onFinish?() }) {
            resumePage = nil
        }
        finishing = false
        window = nil
        DockPresence.shared.hide(for: "welcome")
    }
}
