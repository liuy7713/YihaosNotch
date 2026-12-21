import AppKit
import Testing
@testable import YihaosNotch

/// Colours taken from album art stay readable as small text on black.
struct ContrastTests {
    @Test(arguments: Array(stride(from: 0.0, to: 1.0, by: 0.05)))
    func artworkAccentReadsOnBlack(hue: Double) {
        let saturation = ArtworkColor.readableSaturation(hue: hue, saturation: 0.7, brightness: 0.88)
        #expect(ArtworkColor.contrastOnBlack(hue: hue, saturation: saturation, brightness: 0.88) >= 4.5)
    }

    @Test func brightAccentsKeepTheirSaturation() {
        // Yellow is already light, so it shouldn't be washed out.
        #expect(ArtworkColor.readableSaturation(hue: 1.0 / 6, saturation: 0.7, brightness: 0.88) == 0.7)
    }
}

/// The calendar's text against the README's 4.5:1, with and without Increase Contrast.
struct CalendarContrastTests {
    /// WCAG relative luminance of an sRGB colour.
    private static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private static func ratio(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static var coral: Double {
        let color = NSColor(Theme.today).usingColorSpace(.sRGB)!
        return luminance(color.redComponent, color.greenComponent, color.blueComponent)
    }

    /// The selected day when it's today: dark text on the coral.
    @Test func selectedTodayReads() {
        #expect(Self.ratio(Self.coral, 0) >= 4.5)
        // What it was: white on the coral.
        #expect(Self.ratio(Self.coral, Self.luminance(1, 1, 1)) < 4.5)
    }

    @Test func todayReadsOnBlack() {
        #expect(Self.ratio(Self.coral, 0) >= 4.5)
    }

    /// "Needs input" in the wings.
    @Test func attentionReadsOnBlack() {
        let color = NSColor(Theme.attention).usingColorSpace(.sRGB)!
        #expect(Self.ratio(Self.luminance(color.redComponent, color.greenComponent, color.blueComponent), 0) >= 4.5)
    }

    /// Past events' text is the faintest grey (white at that opacity over black),
    /// not dimmed further.
    @Test(arguments: [Theme.tertiaryLevels.normal, Theme.tertiaryLevels.increased])
    func pastEventsRead(opacity: Double) {
        #expect(Self.ratio(Self.luminance(opacity, opacity, opacity), 0) >= 4.5)
    }
}
