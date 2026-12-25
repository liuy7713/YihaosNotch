import AppKit
import SwiftUI
import Testing
@testable import YihaosNotch

struct PanelLookTests {
    @Test func glassNeedsToBeChosenOfferedAndWelcome() {
        #expect(PanelLook.glass.usesGlass(offered: true, needsSolid: false))
        // macOS 15, though it was chosen on a newer one.
        #expect(!PanelLook.glass.usesGlass(offered: false, needsSolid: false))
        // Reduce Transparency or Increase Contrast.
        #expect(!PanelLook.glass.usesGlass(offered: true, needsSolid: true))
        #expect(!PanelLook.black.usesGlass(offered: true, needsSolid: false))
    }
}

/// Text on the glass panel over a pure white window, the worst there is.
struct GlassContrastTests {
    /// White at `opacity` over a grey, as a grey.
    private static func over(_ grey: Double, _ opacity: Double) -> Double { opacity + (1 - opacity) * grey }

    private static func ratio(text opacity: Double, on grey: Double) -> Double {
        let text = over(grey, opacity)
        return GlassLook.contrast(NSColor(srgbRed: text, green: text, blue: text, alpha: 1), onGrey: grey)
    }

    /// On the panel itself, and on the fills behind tiles (7% white) and pills (13%).
    @Test(arguments: [0, 0.07, 0.13])
    func everyGreyReads(fill: Double) {
        let background = Self.over(GlassLook.lightest, fill)
        for level in [Theme.glassLevels.primary, Theme.glassLevels.secondary, Theme.glassLevels.tertiary] {
            #expect(Self.ratio(text: level, on: background) >= 4.5)
        }
        // Why glass has levels of its own.
        #expect(Self.ratio(text: Theme.tertiaryLevels.normal, on: background) < 4.5)
    }

    /// Lyrics in any artwork's colour, drawn at 95%.
    @Test(arguments: Array(stride(from: 0.0, to: 1.0, by: 0.05)))
    func liftedArtworkColoursRead(hue: Double) throws {
        let lifted = GlassLook.readable(NSColor(colorSpace: .sRGB, hue: hue, saturation: 0.7, brightness: 0.88, alpha: 1))
        let grey = NSColor(srgbRed: GlassLook.lightest, green: GlassLook.lightest, blue: GlassLook.lightest, alpha: 1)
        let drawn = try #require(lifted.blended(withFraction: 0.05, of: grey))
        #expect(GlassLook.contrast(drawn, onGrey: GlassLook.lightest) >= 4.5)
    }

    @Test func todayReads() {
        let coral = NSColor(srgbRed: 1.00, green: 0.33, blue: 0.30, alpha: 1)
        #expect(GlassLook.contrast(coral, onGrey: GlassLook.lightest) < 4.5)
        let lifted = GlassLook.readable(coral)
        #expect(GlassLook.contrast(lifted, onGrey: GlassLook.lightest) >= 4.5)
        // The selected day: black on it.
        #expect(GlassLook.contrast(lifted, onGrey: 0) >= 4.5)
    }

    @Test func aColourThatAlreadyReadsIsLeftAlone() {
        let yellow = NSColor(srgbRed: 1, green: 0.95, blue: 0.4, alpha: 1)
        #expect(GlassLook.readable(yellow) == yellow)
    }

    /// "2 of 3 converted" and "3 JPEGs saved" are read over black, and glass over white.
    @Test(arguments: [Theme.attention, Theme.charge])
    func stateColoursReadOnBoth(_ color: Color) {
        #expect(GlassLook.contrast(NSColor(color), onGrey: GlassLook.lightest) >= 4.5)
        #expect(GlassLook.contrast(NSColor(color), onGrey: 0) >= 4.5)
    }
}
