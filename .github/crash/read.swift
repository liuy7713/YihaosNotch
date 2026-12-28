// Reads pages as the app does on macOS 26: `at once` of them side by side, `count` in all.
import AppKit
import Vision

@available(macOS 26, *)
@concurrent func read(_ image: CGImage) async throws -> Int {
    var request = RecognizeDocumentsRequest()
    request.textRecognitionOptions.minimumTextHeightFraction = 0.005
    return try await request.perform(on: image).map(\.document.text.transcript).joined(separator: "\n").count
}

func page(_ seed: Int) -> CGImage {
    let width = 900, height = seed % 3 == 0 ? 1270 : 640
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let names = ["Boat storage", "Harbour dues", "Rope and paint", "Payment not approved", "发票总额", "Discount", "Winter cover"]
    for row in 0..<(height / 34 - 1) {
        let text = "\(names[(row + seed) % names.count])\(row % 2 == 0 ? "   £\((row * 37 + seed * 11) % 900).\((row * 7) % 90 + 10)" : ", as agreed on the \(row) of March")"
        context.textPosition = CGPoint(x: 40, y: 20 + row * 34)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(14 + (row + seed) % 9)), .foregroundColor: NSColor.black])), context)
    }
    return context.makeImage()!
}

guard #available(macOS 26, *) else { exit(3) }
// As the app does: a page, then its two halves together (any two pages do here).
if CommandLine.arguments[1] == "app" {
    let pages = (0..<4).map(page)
    for _ in 0..<2 {
        _ = try? await read(pages[0])
        async let upper = try? read(pages[1]), lower = try? read(pages[2])
        _ = await (upper, lower)
    }
    exit(0)
}
let atOnce = Int(CommandLine.arguments[1])!, count = Int(CommandLine.arguments[2])!
let pages = (0..<min(12, count)).map(page)
let clock = ContinuousClock(), start = clock.now
var characters = 0, refused = 0
await withTaskGroup(of: Int?.self) { group in
    var next = 0
    func add() { let image = pages[next % pages.count]; next += 1; group.addTask { try? await read(image) } }
    while next < min(atOnce, count) { add() }
    for await result in group {
        if let result { characters += result } else { refused += 1 }
        if next < count { add() }
    }
}
print("\(atOnce) at once: \(count) pages, \(refused) refused, \(characters) characters, \(clock.now - start)")
