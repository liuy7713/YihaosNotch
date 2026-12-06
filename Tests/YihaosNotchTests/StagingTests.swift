import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// An MKV on a disk that can go away is copied into the job's folder before it's read.
struct StagingTests {
    private let folder: URL
    private let source: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        folder = root.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = root.appendingPathComponent("Film.mkv")
        try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: source)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func disk(builtIn: Bool = false, free: Int64? = 1 << 40,
                      copy: @escaping @Sendable (URL, URL, (Double) -> Void) throws -> Void = {
                          try Staging.chunkedCopy($0, to: $1, chunk: 1 << 20, progress: $2)
                      }) -> Staging.Disk {
        var disk = Staging.Disk.live
        disk.isInternal = { _ in builtIn }
        disk.freeSpace = { _ in free }
        disk.copy = copy
        return disk
    }

    private func scratchContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    @Test func aFileOnTheMacsOwnDiskIsReadWhereItIs() throws {
        defer { cleanUp() }
        #expect(try Staging.stage(source, in: folder, disk: disk(builtIn: true)) == source)
        #expect(try scratchContents().isEmpty)
    }

    /// Once copied, the original can go away and the copy is still whole.
    @Test func aFileElsewhereIsCopiedFirst() throws {
        defer { cleanUp() }
        let original = try Data(contentsOf: source)
        nonisolated(unsafe) var steps: [Double] = []
        let copy = try Staging.stage(source, in: folder, disk: disk()) { steps.append($0) }
        #expect(copy.deletingLastPathComponent().path == folder.path)
        #expect(copy.lastPathComponent.hasPrefix("."))
        try FileManager.default.removeItem(at: source)
        #expect(try Data(contentsOf: copy) == original)
        #expect(steps.last == 1)
        #expect(steps.count > 1)
    }

    /// A read failure partway (the disk ejected) is a normal conversion error, and
    /// leaves nothing in the scratch folder.
    @Test func aFailedCopyIsAConversionErrorAndLeavesNothing() throws {
        defer { cleanUp() }
        let failing = disk { source, destination, _ in
            try Data("partial".utf8).write(to: destination)
            throw CocoaError(.fileReadUnknown)
        }
        #expect(throws: ConvertError.failed("Film.mkv")) { try Staging.stage(source, in: folder, disk: failing) }
        #expect(try scratchContents().isEmpty)
    }

    /// The source shrank (or grew) while it was copied: not a shorter film that looks
    /// fine, but a conversion error, with nothing left behind.
    @Test(arguments: [true, false])
    func aSourceThatChangesSizeDuringTheCopyFails(shrinks: Bool) throws {
        defer { cleanUp() }
        nonisolated(unsafe) var pieces = 0
        let changing = disk { source, destination, progress in
            try Staging.chunkedCopy(source, to: destination, chunk: 1 << 20, read: { handle, count in
                pieces += 1
                if shrinks { return pieces > 1 ? Data() : try handle.read(upToCount: count) }
                // Grows: after the real end, more keeps coming.
                return try handle.read(upToCount: count).flatMap { $0.isEmpty ? nil : $0 } ?? Data(count: count)
            }, progress: progress)
        }
        #expect(throws: ConvertError.failed("Film.mkv")) { try Staging.stage(source, in: folder, disk: changing) }
        #expect(try scratchContents().isEmpty)
    }

    @Test func notEnoughSpaceSaysSoBeforeCopying() throws {
        defer { cleanUp() }
        // Room for the copy, but not for the result as well.
        let tight = disk(free: 6_000_000 + Staging.headroom - 1, copy: { _, _, _ in Issue.record("shouldn't copy") })
        #expect(throws: ConvertError.noSpace("Film.mkv")) { try Staging.stage(source, in: folder, disk: tight) }
        #expect(try scratchContents().isEmpty)
        #expect(ConvertError.noSpace("Film.mkv").description.contains("free space"))
    }

    @Test func stopDuringTheCopyLeavesNothing() async throws {
        defer { cleanUp() }
        let task = Task { [source, folder] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try Staging.stage(source, in: folder, disk: disk())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try scratchContents().isEmpty)
    }
}
