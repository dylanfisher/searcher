import Foundation
import Testing

/// How long a test waits for something that must happen. Tests run in parallel on one main actor,
/// and a loaded machine can leave a test unscheduled for many seconds, so a short bound fails
/// tests that are correct. The bound only costs time when the thing never happens.
public let patience: TimeInterval = 60

/// How long a test waits to see that something doesn't happen: long enough for a command that
/// wrongly went ahead to have queued its operation and finished it. Only for what no condition
/// can show; anything that must happen is waited for with `settle` or `poll`.
public let quietPeriod: Duration = .milliseconds(300)

/// Waits `quietPeriod`, before a check that something didn't happen.
public func waitOutQuietPeriod() async throws {
    try await Task.sleep(for: quietPeriod)
}

/// Services the main queue until `condition` holds; fails the test after `patience`.
///
/// The location parameters are literals rather than `#_sourceLocation`, a Testing macro that a
/// non-test target can't reliably load.
@MainActor
public func settle(
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line,
    column: Int = #column, until condition: @MainActor () -> Bool
) async {
    if await !poll(until: { condition() }) {
        Issue.record(
            "timed out waiting",
            sourceLocation: SourceLocation(
                fileID: fileID, filePath: filePath, line: line, column: column))
    }
}
