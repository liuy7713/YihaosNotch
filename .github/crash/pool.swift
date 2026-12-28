// Makes small films side by side. "each" asks the adaptor for its pool for every frame, as
// the tests did; "hot" keeps asking between frames too; "once" asks a single time.
import AVFoundation

func film(_ how: String) async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    let kept = how == "once" ? adaptor.pixelBufferPool : nil
    var pools = Set<UnsafeMutableRawPointer>()
    for frame in 0..<12 {
        while !input.isReadyForMoreMediaData {
            if how == "hot" { for _ in 0..<200 { _ = adaptor.pixelBufferPool } }
            try await Task.sleep(for: .milliseconds(1))
        }
        let pool = kept ?? adaptor.pixelBufferPool!
        pools.insert(Unmanaged.passUnretained(pool).toOpaque())
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        CVPixelBufferLockBaseAddress(made!, [])
        arc4random_buf(CVPixelBufferGetBaseAddress(made!), CVPixelBufferGetBytesPerRow(made!) * 360)
        CVPixelBufferUnlockBaseAddress(made!, [])
        guard adaptor.append(made!, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)) else { throw writer.error! }
        if how == "hot" { for _ in 0..<2000 { _ = adaptor.pixelBufferPool } }
    }
    if pools.count > 1 { changed.withLock { $0 += 1 } }
    input.markAsFinished()
    await writer.finishWriting()
}
import os
let changed = OSAllocatedUnfairLock(initialState: 0)
let how = CommandLine.arguments[1], atOnce = Int(CommandLine.arguments[2])!, count = Int(CommandLine.arguments[3])!
var failed = 0
await withTaskGroup(of: Bool.self) { group in
    var next = 0
    func add() { next += 1; group.addTask { (try? await film(how)) != nil } }
    while next < min(atOnce, count) { add() }
    for await fine in group { if !fine { failed += 1 }; if next < count { add() } }
}
print("\(how): \(count) films, \(failed) failed, the pool changed under \(changed.withLock { $0 })")
