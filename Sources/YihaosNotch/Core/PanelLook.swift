import AppKit

/// What the open panel is made of. The closed notch is black either way: it has to blend
/// with the camera housing.
enum PanelLook: String, CaseIterable, Identifiable {
    case black, glass
    var id: String { rawValue }

    /// Liquid Glass came with macOS 26.
    static var offersGlass: Bool {
        if #available(macOS 26, *) { true } else { false }
    }

    /// Accessibility settings that ask for a solid background.
    @MainActor static var needsSolid: Bool {
        let workspace = NSWorkspace.shared
        return workspace.accessibilityDisplayShouldReduceTransparency
            || workspace.accessibilityDisplayShouldIncreaseContrast
    }

    func usesGlass(offered: Bool, needsSolid: Bool) -> Bool { self == .glass && offered && !needsSolid }
}

/// Keeping text readable on glass, whatever window is behind it.
enum GlassLook {
    /// Black laid over the glass. What's behind can be pure white, so this alone decides
    /// how light the panel can get: a quarter of white at most.
    static let dim = 0.75
    static let lightest = 1 - dim

    /// `color`, mixed with white until it reads at 4.5:1 on the lightest the panel gets.
    /// The margin covers text drawn a touch see-through, as the lyrics are.
    static func readable(_ color: NSColor) -> NSColor {
        guard let color = color.usingColorSpace(.sRGB) else { return .white }
        for step in 0...20 {
            let lifted = mix(color, white: CGFloat(step) / 20)
            if contrast(lifted, onGrey: lightest) >= 5.2 { return lifted }
        }
        return .white
    }

    /// By hand: `NSColor.blended` goes through another colour space, which shifts it.
    private static func mix(_ color: NSColor, white: CGFloat) -> NSColor {
        func lift(_ c: CGFloat) -> CGFloat { c + (1 - c) * white }
        return NSColor(srgbRed: lift(color.redComponent), green: lift(color.greenComponent),
                       blue: lift(color.blueComponent), alpha: 1)
    }

    /// WCAG contrast ratio of an sRGB colour against a grey.
    static func contrast(_ color: NSColor, onGrey grey: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        guard let color = color.usingColorSpace(.sRGB) else { return 1 }
        let text = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
        let background = linear(grey)
        return (max(text, background) + 0.05) / (min(text, background) + 0.05)
    }
}
