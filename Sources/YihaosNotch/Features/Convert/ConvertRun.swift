import Foundation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// The conversion itself, off the main thread: converting each file, placing the
/// results, and what to say about them afterwards.
extension ConvertService {
    struct Outcome: Sendable {
        /// What was saved: the files, or the one folder holding them.
        var made: [URL] = []
        /// The same, as each was when it landed, for Stop and Undo.
        var saved: [SavedOutput] = []
        /// Which files they were, as they landed.
        var known: [URL: FileIdentity] = [:]
        /// How many files were made.
        var converted = 0
        /// How many of those are folders of their own: a PDF's pages, a workbook's sheets.
        var madeFolders = 0
        /// What an output lost or was made without.
        var warnings: [Warning] = []
        /// Where results went instead of the chosen place, and why.
        var notes: [String] = []
        var failures: [ConvertError] = []
        /// The files behind `failures`.
        var failedInputs: [URL] = []
        /// Saved as one folder.
        var batch = false
        /// The originals of what was made, for the "was" size.
        var sources: [URL] = []
        var cancelled = false
        /// Sizes of `sources` and of what was made, worked out with the job.
        var bytesBefore: Int64 = 0
        var bytesAfter: Int64 = 0

        /// Remembers what was made, now that it has moved from where it was `made`.
        mutating func landed(_ url: URL, from made: SavedOutput?) {
            guard case .found(let identity) = FileIdentity.lookup(url) else { return }
            // A folder that can't be listed: it's the one, but what's in it can't be claimed.
            if let made, let now = SavedOutput.record(url) {
                guard let own = now.only(made) else { return }
                saved.append(own)
            }
            known[url] = identity
        }
    }

    struct Warning: Sendable, Equatable {
        /// The original's name, when there were several.
        var file: String?
        let note: ConvertNote
    }

    /// Converts each file (or all of them into one PDF) and moves the results to
    /// their place. Runs off the main thread: the first save into Downloads can wait
    /// on macOS's permission prompt. `known` is which files they were as it began.
    @concurrent
    static func run(_ files: [URL], known: [URL: FileIdentity] = [:], to target: ConvertTarget, combining: Bool, options: Converters.Options,
                            destination: SaveLocation, folder: String,
                            sizer: Sizer = { await ConvertService.measure($0) },
                            converter: Converter = ConvertService.liveConverter,
                            progress: @escaping @Sendable (Int, Double) -> Void) async -> Outcome {
        var outcome = Outcome()
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("YihaosNotch-Convert-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let groups = combining ? [files] : files.map { [$0] }
        // A big batch is gathered here and saved as one folder at the end.
        let batch: URL? = groups.count > looseLimit
            ? work.appendingPathComponent("batch", isDirectory: true)
                .appendingPathComponent(ConvertCatalog.folderName(for: target), isDirectory: true)
            : nil

        for (index, group) in groups.enumerated() {
            if Task.isCancelled {
                outcome.cancelled = true
                break
            }
            let first = group[0]
            let scratch = work.appendingPathComponent("\(index)", isDirectory: true)
            /// The ones before it can take minutes, and this one a while itself. What's read
            /// from a disk as it goes away can come out blank without an error, so one that has
            /// gone counts as not converted.
            func checkOriginals() async throws {
                for file in group {
                    guard let was = known[file] else { continue }
                    var now = FileIdentity.lookup(file)
                    if now == .gone {
                        // Some apps take a file away for a moment as they save it.
                        try await Task.sleep(for: .milliseconds(250))
                        now = FileIdentity.lookup(file)
                    }
                    switch now {
                    case .found(let now) where was.isReplaced(by: now): throw ConvertError.replaced(file.lastPathComponent)
                    case .found: break
                    case .gone: throw ConvertError.gone(file.lastPathComponent)
                    case .unreachable: throw ConvertError.unreachable(file.lastPathComponent)
                    }
                }
            }
            do {
                try await checkOriginals()
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let made: URL
                var note: ConvertNote?
                if combining {
                    made = scratch.appendingPathComponent(first.deletingPathExtension().lastPathComponent)
                        .appendingPathExtension("pdf")
                    note = try await Converters.combinedPDF(group, out: made, stripLocation: options.stripLocation)
                        .map { .init(kind: .unchecked, text: $0) }
                } else {
                    (made, note) = try await converter(first, target, options, scratch) { progress(index, $0) }
                }
                try await checkOriginals()
                // Stop pressed while something that can't be interrupted went on.
                try Task.checkCancellation()
                if let batch {
                    try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
                    _ = try moveUnique(made, into: batch)
                } else {
                    let record = SavedOutput.record(made)
                    let placed = try place(made, beside: first, destination: destination, folder: folder)
                    outcome.made.append(placed.url)
                    outcome.landed(placed.url, from: record)
                    if ConvertCatalog.isFolder(placed.url) { outcome.madeFolders += 1 }
                    if let fallback = placed.note, !outcome.notes.contains(fallback) {
                        outcome.notes.append(fallback)
                    }
                }
                outcome.converted += 1
                outcome.sources += group
                if let note {
                    outcome.warnings.append(.init(file: groups.count > 1 ? first.lastPathComponent : nil, note: note))
                }
            } catch is CancellationError {
                outcome.cancelled = true
                break
            } catch let error as ConvertError {
                outcome.failedInputs += group
                log.error("convert failed: \(error.description, privacy: .private)")
                if case .unreadable(let name) = error, isInAnotherApp(first) {
                    outcome.failures.append(.otherApp(name))
                } else {
                    outcome.failures.append(error)
                }
            } catch {
                outcome.failedInputs += group
                log.error("convert failed: \(error.localizedDescription, privacy: .private)")
                outcome.failures.append(.failed(first.lastPathComponent))
            }
            progress(index + 1, 0)
        }
        // Stop pressed during the last file, which didn't notice: still a stop.
        if Task.isCancelled { outcome.cancelled = true }
        if let batch, !outcome.cancelled, outcome.converted > 0 {
            do {
                let record = SavedOutput.record(batch)
                let placed = try place(batch, beside: files[0], destination: destination, folder: folder)
                outcome.made = [placed.url]
                outcome.landed(placed.url, from: record)
                outcome.batch = true
                if let fallback = placed.note, !outcome.notes.contains(fallback) {
                    outcome.notes.append(fallback)
                }
            } catch {
                log.error("saving the batch failed: \(error.localizedDescription, privacy: .private)")
                outcome.failures = [.failed(batch.lastPathComponent)]
                outcome.converted = 0
            }
            // Stop pressed while the folder moved: it's recorded above, so it can go.
            if Task.isCancelled { outcome.cancelled = true }
        }
        if !outcome.cancelled {
            outcome.bytesBefore = await sizer(outcome.sources)
            outcome.bytesAfter = await sizer(outcome.made)
        }
        // Stop pressed while they were measured (a big folder takes a while).
        if Task.isCancelled { outcome.cancelled = true }
        return outcome
    }
}
