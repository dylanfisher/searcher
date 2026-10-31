/// How long a test lets work on other threads go on before it checks that something didn't
/// happen: an operation queued, a folder listed or walked, a wait that ends. An absence has no
/// condition to wait for, so this is real time. On a loaded machine a late arrival can land
/// after the check and the test passes when it should fail; a correct subject never fails it.
let quietPeriod: Duration = .milliseconds(100)

/// Waits `quietPeriod`, before a check that something didn't happen.
func waitOutQuietPeriod() async throws {
    try await Task.sleep(for: quietPeriod)
}
