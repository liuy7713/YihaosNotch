import Foundation

/// Where a rule is tried on thousands of made-up cases, each run takes a share of them, the
/// same ones each time. `EVERY_CASE=1` takes them all, as scripts/release.sh does.
let everyCase = ProcessInfo.processInfo.environment["EVERY_CASE"] != nil

/// The same random numbers every time, so that what fails once can be looked into.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

/// Waits until `condition` holds, for as long as a busy machine may need: GitHub's has kept
/// things that take no time waiting for most of a minute, while other tests made videos.
/// Gives up in the end, so that a failure isn't a hang.
func eventually(isolation: isolated (any Actor)? = #isolation, _ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<9_000 {
        if condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// A folder for one test, gone when the test is: thousands of them in the temporary folder
/// slow down everything that looks there.
final class OwnFolder: Sendable {
    let url: URL

    init(_ name: String) {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
