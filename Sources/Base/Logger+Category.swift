import Foundation
import os

extension Logger {
    /// The categories the app logs under, which Console and `log stream` filter on: lowercase,
    /// with words joined by dashes.
    public enum Category: String, Sendable {
        case bench
        case cache
        case config
        case drop
        case fileOperations = "file-operations"
        /// The folder size cache's drops and marks, at debug level.
        case folderSizes = "folder-sizes"
        case freeSpace = "free-space"
        case keys
        case mounts
        case openWith = "open-with"
        case pane
        /// Quick Action workflows that couldn't be read.
        case quickActions = "quick-actions"
        case reveal
        case settings
        case sidebar
        /// Folder size reads that failed.
        case sizes
        case stall
        /// What the app asks NSWorkspace and Finder to do for it.
        case systemActions = "system-actions"
        case undo
        case warmup
        case workspaces
    }

    /// A logger under the app's bundle ID, the subsystem Console and `log stream` filter on. A test
    /// process has another bundle ID, or none, and logs under its process name.
    public init(category: Category) {
        self.init(
            subsystem: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
            category: category.rawValue)
    }
}
