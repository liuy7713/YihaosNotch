/// Waits until `condition` holds, for as long as a busy machine may need: GitHub's has kept
/// things that take no time waiting for most of a minute, while other tests made videos.
/// Gives up in the end, so that a failure isn't a hang.
func eventually(isolation: isolated (any Actor)? = #isolation, _ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<9_000 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    return condition()
}
