import AVFoundation
import CoreMedia
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// Hands the writer's inputs what's been read for them, as fast as they take it. Each
/// input is finished once its last frame is in and its queue is empty, so the writer
/// stops waiting for it and takes the rest of the other.
final class MatroskaWriterLoop {
    let writer: AVAssetWriter
    let inputs: [AVAssetWriterInput]
    /// The original's name, for errors.
    private let name: String
    private var pending: [ObjectIdentifier: Queue] = [:]
    private var finished: Set<ObjectIdentifier> = []
    private var allRead: Set<ObjectIdentifier> = []
    private var lastAppend = ContinuousClock.now

    init(writer: AVAssetWriter, inputs: [AVAssetWriterInput], name: String) {
        self.writer = writer
        self.inputs = inputs
        self.name = name
    }

    /// Buffers waiting, across the inputs.
    var queued: Int { pending.values.reduce(0) { $0 + $1.count } }
    var allFinished: Bool { finished.count == inputs.count }

    func enqueue(_ buffers: [CMSampleBuffer], for input: AVAssetWriterInput) {
        pending[ObjectIdentifier(input), default: Queue()].push(buffers)
    }

    /// As much of the input's queue as it takes now.
    func drain(_ input: AVAssetWriterInput) {
        let key = ObjectIdentifier(input)
        while input.isReadyForMoreMediaData, let buffer = pending[key]?.pop() {
            input.append(buffer)
            lastAppend = .now
        }
    }

    func drainAll() {
        inputs.forEach(drain)
    }

    /// The input's last frame has been read: it's finished once its queue empties.
    func lastRead(_ input: AVAssetWriterInput) {
        allRead.insert(ObjectIdentifier(input))
    }

    func allLastRead() {
        inputs.forEach(lastRead)
    }

    func finishDrained() {
        for input in inputs where allRead.contains(ObjectIdentifier(input))
            && pending[ObjectIdentifier(input)]?.isEmpty != false {
            if finished.insert(ObjectIdentifier(input)).inserted { input.markAsFinished() }
        }
    }

    /// Every input that isn't finished has something waiting: the one the writer
    /// waits for isn't further on in the file.
    func everyTrackHasQueued() -> Bool {
        inputs.allSatisfy { finished.contains(ObjectIdentifier($0)) || pending[ObjectIdentifier($0)]?.isEmpty == false }
    }

    /// Stop pressed, or the writer has taken nothing for a minute: the writer is
    /// cancelled, not left mid-file.
    func stalled() throws {
        if Task.isCancelled {
            writer.cancelWriting()
            throw CancellationError()
        }
        if ContinuousClock.now - lastAppend > .seconds(60) {
            writer.cancelWriting()
            log.error("MKV writer stopped taking frames")
            throw ConvertError.failed(name)
        }
    }
}

/// Sample buffers waiting for the writer, taken from the front without copying the
/// rest each time.
private struct Queue {
    private var items: [CMSampleBuffer] = []
    private var head = 0

    var count: Int { items.count - head }
    var isEmpty: Bool { head == items.count }

    mutating func push(_ buffers: [CMSampleBuffer]) {
        items.append(contentsOf: buffers)
    }

    mutating func pop() -> CMSampleBuffer? {
        guard head < items.count else { return nil }
        let item = items[head]
        head += 1
        if head > 512, head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        return item
    }
}

/// `bytes` copied into a block buffer that Core Media owns.
func blockBuffer(_ bytes: Data) -> CMBlockBuffer? {
    guard !bytes.isEmpty else { return nil }
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count,
                                             blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                             dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                             blockBufferOut: &block) == noErr, let block
    else { return nil }
    let status = bytes.withUnsafeBytes { source in
        CMBlockBufferReplaceDataBytes(with: source.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                      dataLength: bytes.count)
    }
    return status == noErr ? block : nil
}
