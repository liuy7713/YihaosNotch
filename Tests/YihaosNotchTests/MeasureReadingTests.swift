import Foundation
import Testing
import Vision
@testable import YihaosNotch

extension MeasureTests {
    /// Which height of print to ask macOS 26 for: its own choice (1/32 of the page), none or
    /// 1/200. Beside them, how macOS 15 reads and what the app does now.
    @Suite(.serialized) struct ReadingTests {
        enum Way: String, CaseIterable { case asItComes, zero, twoHundredth, macOS15, app }

        private func read(_ image: CGImage, _ way: Way) async throws -> String? {
            switch way {
            case .app: return try await TextReading.text(in: image, named: "page")
            case .macOS15: return try await TextReading.lines(in: image)
            default:
                guard #available(macOS 26, *) else { return nil }
                var request = RecognizeDocumentsRequest()
                if way == .zero { request.textRecognitionOptions.minimumTextHeightFraction = 0 }
                if way == .twoHundredth { request.textRecognitionOptions.minimumTextHeightFraction = 0.005 }
                return try await request.perform(on: image).map(\.document.text.transcript).joined(separator: "\n")
            }
        }

        private func images(_ page: MadePage) throws -> [(String, CGImage)] {
            [("300dpi", page.image(dpi: 300)), ("216dpi pdf", try page.imageFromPDF())]
        }

        private func score(_ name: String, _ page: MadePage) async throws {
            for (route, image) in try images(page) {
                for way in Way.allCases {
                    guard let text = try await read(image, way) else { continue }
                    let wrong = page.amountsWrong(in: text)
                    let line = "MEASURE\t\(name)\t\(route)\t\(way)\twords \(Int((page.wordsRead(in: text) * 100).rounded()))%\tcharacters \(Int((page.charactersRead(in: text) * 100).rounded()))%\tadded \(page.wordsAdded(in: text))"
                    print(line + (page.amountCount > 0 ? "\tamounts \(page.amountCount - wrong.lost.count)/\(page.amountCount)\tlost \(wrong.lost)\tadded \(wrong.added)" : ""))
                }
            }
        }

        @Test func prose() async throws {
            for points in [6.0, 7, 8, 9, 10, 11] { try await score("prose \(points)pt", .prose(points)) }
        }

        @Test func columns() async throws {
            for points in [6.0, 7, 8, 9, 11] { try await score("columns \(points)pt", .columns(points)) }
        }

        @Test func amounts() async throws {
            for points in [6.0, 7, 8, 9, 10, 11] { try await score("bill \(points)pt", .bill(points)) }
            for points in [7.0, 9, 11] {
                for gap in [4.0, 8, 15, 30] { try await score("minus \(gap) before, \(points)pt", .partedMinuses(points, gap: gap)) }
            }
        }

        @Test func dirt() async throws {
            for points in [6.0, 7, 8] {
                for specks in [0, 300, 1500] { try await score("receipt \(points)pt, \(specks) specks", .receipt(points, specks: specks)) }
            }
            for specks in [0, 2000] { try await score("receipt of 60 cm, \(specks) specks", .receipt(8, rows: 120, specks: specks)) }
            for specks in [300, 3000, 10_000] { try await score("only \(specks) specks", .dirt(specks)) }
        }

        @Test func languages() async throws {
            for points in [6.0, 7, 8, 9, 11] {
                try await score("Chinese \(points)pt", .other(MadePage.chinese, points, font: "PingFangSC-Regular"))
                try await score("accents \(points)pt", .other(MadePage.accented, points))
            }
        }

        /// Time and memory: a page, and a photo of 47 megapixels.
        @Test func cost() async throws {
            for (name, image) in [("216dpi pdf", try MadePage.prose(9).imageFromPDF()), ("300dpi", MadePage.prose(9).image(dpi: 300)),
                                  ("700dpi", MadePage.prose(9).image(dpi: 700))] {
                for way in Way.allCases {
                    guard try await read(image, way) != nil else { continue }
                    let (median, slowest) = try await Measure.time { _ = try await read(image, way) }
                    let (peak, _) = try await Measure.memory { _ = try await read(image, way) }
                    Measure.report("\(name) \(way) median", median, "ms")
                    Measure.report("\(name) \(way) slowest", slowest, "ms")
                    Measure.report("\(name) \(way) peak", peak, "MB")
                }
            }
        }
    }
}
