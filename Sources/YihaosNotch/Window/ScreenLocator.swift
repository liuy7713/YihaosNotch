import AppKit

/// Picks the one screen the notch lives on: the MacBook's built-in display when its
/// notch is there, or else the main display (the one with the menu bar), where the app
/// draws its own.
@MainActor
enum ScreenLocator {
    struct Host {
        let screen: NSScreen
        let geometry: NotchGeometry

        var place: ScreenPlace { ScreenPlace(display: screen.displayID, frame: screen.frame) }
    }

    /// Development aid: `--simulate-notch 140x24` lays everything out as if the notch
    /// were that size in points, to check other MacBooks and display scalings (a 14"
    /// ranges from about 140×24 at "Larger Text" to 225×38 at "More Space").
    private static let simulatedNotch: CGSize? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--simulate-notch"), index + 1 < arguments.count
        else { return nil }
        let parts = arguments[index + 1].split(separator: "x").compactMap { Double($0) }
        // Only plausible sizes: anything else (nan, inf, 0, huge) would wreck the layout.
        guard parts.count == 2, (60...400).contains(parts[0]), (16...60).contains(parts[1]) else { return nil }
        return CGSize(width: parts[0], height: parts[1])
    }()
    /// Development aid: `--simulate-no-notch` treats a MacBook's screen as one without.
    private static let ignoresNotch = CommandLine.arguments.contains("--simulate-no-notch")

    /// Nil when there's nowhere for the notch: no screen has one, and it's switched off
    /// for screens without.
    static var host: Host? {
        // A simulated notch also works on a Mac without a built-in display (a Mac mini).
        if let simulatedNotch, let screen = builtInScreen ?? NSScreen.screens.first {
            return Host(screen: screen, geometry: .hardware(simulatedNotch))
        }
        if !ignoresNotch, let screen = builtInScreen, let notch = notchSize(on: screen) {
            return Host(screen: screen, geometry: .hardware(notch))
        }
        // The first is the one with the menu bar; `NSScreen.main` is wherever the
        // keyboard's focus is, and would have the notch hopping about.
        guard drawsNotch(setting: AppSettings.shared.showWithoutNotch, isLaptop: BatteryService.isLaptop),
              let screen = NSScreen.screens.first
        else { return nil }
        return Host(screen: screen,
                    geometry: .drawn(menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY))
    }

    /// The switch is only offered on laptops. A desktop Mac that got an "off" with settings
    /// copied from one would otherwise have no panel, and no switch to bring it back.
    nonisolated static func drawsNotch(setting: Bool, isLaptop: Bool) -> Bool { setting || !isLaptop }

    static var builtInScreen: NSScreen? {
        NSScreen.screens.first { screen in
            guard let id = screen.displayID else { return false }
            return CGDisplayIsBuiltin(id) != 0
        }
    }

    /// Size of the hardware notch, or nil if the screen has none.
    private static func notchSize(on screen: NSScreen) -> CGSize? {
        guard let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              screen.safeAreaInsets.top > 0
        else { return nil }
        return CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
    }
}

/// Which display, and where: two displays of the same size each have the same frame when
/// they're the main one, so the frame alone can't tell that one took over from the other.
struct ScreenPlace: Equatable {
    let display: CGDirectDisplayID?
    let frame: CGRect
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
