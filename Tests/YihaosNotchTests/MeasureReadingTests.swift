import Foundation
import Testing
import Vision
@testable import YihaosNotch

extension MeasureTests {
    /// Which height of print to ask macOS 26 for: its own choice (1/32 of the page), none or
    /// 1/200, which is all the app did in 1.17.0. Beside them, how macOS 15 reads and what the
    /// app does now.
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

        /// Bills in more fonts, sizes and amounts, as the app reads them and as it did in 1.17.0:
        /// how many amounts are right, how many misread, and on how many bills at least half are gone.
        /// "Digit" counts a £ read as a digit, which no other figure here does.
        @Test(arguments: ["Helvetica", "TimesNewRomanPSMT", "Menlo-Regular", "ArialMT", "Georgia", "CourierNewPSMT", "Verdana"])
        func bills(font: String) async throws {
            for (name, sizes) in [("small", [6.5, 7, 7.5]), ("ordinary", [10.0, 11, 12])] {
                for way in [Way.twoHundredth, .app] {
                    var (count, right, misread, digits, gone) = (0, 0, 0, 0, 0)
                    for points in sizes {
                        for seed in 0..<2 {
                            var bill = MadePage.bill(points)
                            bill.font = font
                            if seed > 0 { bill.changeAmounts(seed) }
                            guard let text = try await read(seed % 2 == 0 ? bill.image(dpi: 300) : bill.imageFromPDF(), way) else { continue }
                            let wrong = bill.amountsWrong(in: text)
                            count += bill.amountCount
                            right += bill.amountCount - wrong.missing.count - wrong.wronglySigned.count
                            misread += wrong.invented.count + wrong.wronglySigned.count
                            digits += wrong.missing.count { amount in
                                let figure = amount.drop { !$0.isNumber }
                                return text.split(whereSeparator: \.isWhitespace).contains { $0.hasSuffix(figure) && !$0.contains("£") }
                            }
                            gone += wrong.missing.count * 2 >= bill.amountCount ? 1 : 0
                        }
                    }
                    print("MEASURE\tbills\t\(font)\t\(name)\t\(way)\tright \(right)/\(count)\tmisread \(misread)\tdigit \(digits)\thalf gone \(gone)/\(sizes.count * 2)")
                }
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
                                errors.missing += wrong.missing
                                errors.invented += wrong.invented
                                errors.wronglySigned += wrong.wronglySigned
                            }
                        }
                    }
                    let right = count - errors.missing.count - errors.wronglySigned.count
                    print("MEASURE\tdirty receipts\t\(route)\t\(way)\tright \(right)/\(count)\tmissing \(errors.missing.count)\tinvented \(errors.invented.count)\twrongly signed \(errors.wronglySigned.count)")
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
                                  ("small print", try MadePage.bill(7).imageFromPDF()), ("long receipt", try MadePage.receipt(8, rows: 120, specks: 300).imageFromPDF()),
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

extension MadePage {
    /// Other amounts on the same page, the same ones for the same seed.
    fileprivate mutating func changeAmounts(_ seed: Int) {
        var state = UInt64(seed) &* 7919
        func random(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % count
        }
        for index in lines.indices where lines[index].text.contains("£") {
            let pounds = [random(10), random(100), random(1000)][random(3)]
            lines[index].text = "\(random(3) == 0 ? "-" : "")£\(pounds).\(String(format: "%02d", random(100)))"
        }
    }
}
