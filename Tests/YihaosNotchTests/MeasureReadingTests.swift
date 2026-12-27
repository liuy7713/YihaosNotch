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
            [("300dpi", page.image(dpi: 300)), ("pdf", try page.imageFromPDF())]
        }

        private func score(_ name: String, _ page: MadePage) async throws {
            for (route, image) in try images(page) {
                for way in Way.allCases {
                    guard let text = try await read(image, way) else { continue }
                    let wrong = page.amountsWrong(in: text)
                    let line = "MEASURE\t\(name)\t\(route)\t\(way)\twords \(Int((page.wordsRead(in: text) * 100).rounded()))%\tcharacters \(Int((page.charactersRead(in: text) * 100).rounded()))%\tadded \(page.wordsAdded(in: text))"
                    print(line + (page.amountCount > 0 ? "\tamounts \(page.amountCount - wrong.missing.count - wrong.wronglySigned.count)/\(page.amountCount)\t\(wrong)" : ""))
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

        /// Short dirty receipts, where asking for small print can read fewer amounts than leaving
        /// it to macOS does: 40 of them at each size, each with other dirt, 17 cm long and blank
        /// below. (Cut off below the last line, they're read the same every way.)
        @Test func dirtyReceipts() async throws {
            for way in Way.allCases {
                for (route, scale) in [("a picture, 300 dpi", nil), ("a PDF, 216 dpi", 3), ("a PDF, 300 dpi", 300.0 / 72)] as [(String, CGFloat?)] {
                    var (count, errors) = (0, MadePage.AmountErrors())
                    for points in [6.0, 7] {
                        for specks in [300, 1500] {
                            for seed in 1...10 as ClosedRange<UInt64> {
                                let receipt = MadePage.receipt(points, length: 480, specks: specks, seed: seed)
                                guard let text = try await read(scale.map { try receipt.imageFromPDF(scale: $0) } ?? receipt.image(dpi: 300), way) else { continue }
                                let wrong = receipt.amountsWrong(in: text)
                                count += receipt.amountCount
                                errors += wrong
                            }
                        }
                    }
                    let right = count - errors.missing.count - errors.wronglySigned.count
                    print("MEASURE\tdirty receipts\t\(route)\t\(way)\tright \(right)/\(count)\tmissing \(errors.missing.count)\tinvented \(errors.invented.count)\twrongly signed \(errors.wronglySigned.count)\t£ read as a digit \(errors.poundAsDigit.count)")
                }
            }
        }

        /// Bills where a whole column of amounts can go missing (6.5 and 7 points), and Helvetica in
        /// ordinary sizes, where a £ is read as a 2: page by page, as the app reads now and as it did
        /// up to 1.16.0. Four pages a line: two as pictures, two as scans in a PDF.
        @Test func lostColumns() async throws {
            let fonts = ["Helvetica", "ArialMT", "Verdana", "TimesNewRomanPSMT", "Georgia", "Menlo-Regular", "CourierNewPSMT"]
            let small: [(String, Double)] = fonts.flatMap { font in [6.5, 7].map { (font, $0) } }
            let ordinary: [(String, Double)] = [10, 11, 12, 14].map { ("Helvetica", $0) }
            print("MEASURE\tEach page: amounts right of 16 (misread), and GONE if all but two at most are. Now, then 1.16.0's way.")
            for (name, bills) in [("6.5-7 pt", small), ("10-14 pt", ordinary)] {
                var pages = 0
                var totals: [Way: (gone: Int, right: Int, misread: Int)] = [.app: (0, 0, 0), .asItComes: (0, 0, 0)]
                for (font, points) in bills {
                    var cells: [Way: [String]] = [:]
                    for isPicture in [true, false] {
                        for figures in [0, 1] as [UInt64] {
                            let bill = MadePage.bill(points, font: font, figures: figures)
                            let image = isPicture ? bill.image(dpi: 300) : try bill.imageFromPDF()
                            pages += 1
                            for way in [Way.app, .asItComes] {
                                guard let text = try await read(image, way) else { continue }
                                let wrong = bill.amountsWrong(in: text), right = bill.amountsRight(in: text)
                                // With every name read, or with the names gone too.
                                let isGone = bill.hasLostItsAmounts(in: text) || right + wrong.misleading <= 2
                                cells[way, default: []].append("\(right)(\(wrong.misleading))\(isGone ? "GONE" : "")")
                                totals[way]!.gone += isGone ? 1 : 0
                                totals[way]!.right += right
                                totals[way]!.misread += wrong.misleading
                            }
                        }
                    }
                    print("MEASURE\t\(points) \(font)\tnow \(cells[.app, default: []].joined(separator: " "))\t1.16.0 \(cells[.asItComes, default: []].joined(separator: " "))")
                }
                for way in [Way.app, .asItComes] {
                    let total = totals[way]!
                    print("MEASURE\tTOTAL \(name)\t\(way == .app ? "now" : "1.16.0")\tamounts gone on \(total.gone) of \(pages) pages\tright \(total.right) of \(pages * 16)\tmisread \(total.misread)")
                }
            }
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
