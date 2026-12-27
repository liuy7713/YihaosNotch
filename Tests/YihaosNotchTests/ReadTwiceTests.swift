import CoreGraphics
import Foundation
import Testing
@testable import YihaosNotch

/// What reading a page a second time brings, on this Mac: the app's reading against its first
/// half alone, which was all of it up to 1.17.0.
struct ReadTwiceTests {
    @available(macOS 26, *)
    private func once(_ image: CGImage) async throws -> String {
        try await TextReading.persisting { try await TextReading.read(image, smallestPrint: TextReading.smallestPrint).text }
    }

    /// On bills, in ordinary print, where a £ may be read as a 2, and in small print, where a
    /// whole column may be missing.
    @Test func moreAmountsOnBillsAreRead() async throws {
        var other = MadePage.bill(7)
        other.font = "TimesNewRomanPSMT"
        let (twice, once) = try await scores([.bill(11), .bill(10), .bill(7), other])
        #expect(twice.right >= once.right && twice.misread <= once.misread, "\(twice), once \(once)")
    }

    /// Of the amounts only the second reading finds on dirty paper, a few are misread, as they
    /// are in the first.
    @Test func moreAmountsOnDirtyReceiptsAreRead() async throws {
        let (twice, once) = try await scores((1...4).map { .receipt($0 % 2 == 0 ? 7 : 6, length: 480, specks: 1500, seed: $0) })
        #expect(twice.right >= once.right && twice.right - once.right >= 2 * (twice.misread - once.misread), "\(twice), once \(once)")
    }

    private func scores(_ pages: [MadePage]) async throws -> (twice: (right: Int, misread: Int), once: (right: Int, misread: Int)) {
        var twice = (right: 0, misread: 0), once = twice
        guard #available(macOS 26, *) else { return (twice, once) }
        for page in pages {
            let image = try page.imageFromPDF()
            let wrong = page.amountsWrong(in: try await TextReading.text(in: image, named: "page"))
            let wrongOnce = page.amountsWrong(in: try await self.once(image))
            twice.right += page.amountCount - wrong.missing.count - wrong.wronglySigned.count
            twice.misread += wrong.misleading
            once.right += page.amountCount - wrongOnce.missing.count - wrongOnce.wronglySigned.count
            once.misread += wrongOnce.misleading
        }
        print("Of \(pages.map(\.amountCount).reduce(0, +)) amounts, read twice: \(twice), once: \(once)")
        return (twice, once)
    }

    /// Sentences stay as whole as the first reading has them, and nothing comes twice.
    @Test func aLetterReadsTheSame() async throws {
        guard #available(macOS 26, *) else { return }
        for points in [8.0, 11] {
            let page = MadePage.prose(points), image = try page.imageFromPDF()
            let text = try await TextReading.text(in: image, named: "page"), first = try await once(image)
            #expect(page.wordsRead(in: text) >= page.wordsRead(in: first))
            #expect(page.wordsAdded(in: text) <= page.wordsAdded(in: first) + 4, "\(text)")
        }
    }

    /// Stop ends the wait at once, whichever of the readings is under way.
    @Test func stopEndsEitherReading() async throws {
        let image = MadePage.bill(7).image(dpi: 300)
        _ = try await TextReading.text(in: image, named: "page")
        for wait in [0, 50, 250, 400] {
            let reading = Task { try await TextReading.text(in: image, named: "page") }
            try await Task.sleep(for: .milliseconds(wait))
            reading.cancel()
            let took = await ContinuousClock().measure { _ = await reading.result }
            print("Stopped after \(wait) ms, over in \(took)")
            #expect(took < .seconds(5))
        }
    }
}
