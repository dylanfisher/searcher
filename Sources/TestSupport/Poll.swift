import Foundation

/// Suspends until `condition` holds, and returns false if `timeout` passes first. It checks every
/// 2 ms rather than blocking: a blocking wait holds one of the cooperative pool's threads, and a
/// loaded run can start more such waits than the pool has threads, leaving the tasks that would
/// satisfy them nowhere to run.
public nonisolated(nonsending) func poll(
    timeout: TimeInterval = patience, until condition: nonisolated(nonsending) () async -> Bool
) async -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while await !condition() {
        if Date() >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}
