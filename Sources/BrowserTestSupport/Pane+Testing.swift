import Base
import Browser
import Foundation

/// The names selected one by one; empty while the selection isn't settled or after Select All.
@MainActor
public func selectedNames(_ pane: Pane) -> Set<String> {
    guard pane.selection.isSettled, case .only(let names) = pane.selection.members else {
        return []
    }
    return Set(names.map(\.name))
}

/// Watches `pane`'s folder and applies what changes there to the pane, as the window does. The
/// pane stops the monitor when it leaves the folder; the test stops it at the end.
@MainActor
public func watch(_ pane: Pane) async throws -> FolderMonitor {
    let location = pane.location
    let monitor = try await BlockingCallThread.run { [weak pane] in
        try FolderMonitor(location: location) { [weak pane] change in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { pane?.apply(change, at: location) }
            }
        }
    }
    pane.monitor = monitor
    return monitor
}
