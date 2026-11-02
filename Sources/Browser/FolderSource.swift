import Base
import Foundation

/// Visited folders as palette items, the most frecent first, then the folders open panes show
/// that were never visited, in window, tab and layout order. Each title is the folder's path
/// with the home folder written `~`. Choosing one hands its location to `open`. A sync source:
/// it reads the history and the panes on every key, and makes items again only when they
/// changed.
@MainActor
public final class FolderSource: PaletteSource {
    private let history: @MainActor () -> FolderHistory
    private let workspaces: WorkspaceList
    private let open: @MainActor @Sendable (Location) -> Void
    private let home: String
    private let now: @Sendable () -> Date
    /// The items last made, and what they were made from.
    private var made: (history: FolderHistory, panes: [String], items: [PaletteItem])?

    /// `open` is what choosing a folder does: in a browser window, show it in the focused pane,
    /// its first row selected once listed (`Pane.navigateSelectingFirstRow(to:)`).
    public init(
        history: @escaping @MainActor () -> FolderHistory, workspaces: WorkspaceList,
        open: @escaping @MainActor @Sendable (Location) -> Void, home: String,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.history = history
        self.workspaces = workspaces
        self.open = open
        self.home = home
        self.now = now
    }

    public func gather(_ query: String, deliver: @escaping @MainActor ([PaletteItem]) -> Void) {
        let history = history()
        let panes = workspaces.workspaces.flatMap { workspace in
            workspace.tabs.flatMap { tab in
                tab.layout.panes.compactMap { id -> String? in
                    guard let pane = tab.panes[id] else {
                        preconditionFailure("leaf \(id) of tab \(tab.id) has no pane")
                    }
                    switch pane.location {
                    case .folder(let path): return path
                    // A server isn't a folder ⌘K lists (0114-server-location.md).
                    case .server: return nil
                    }
                }
            }
        }
        if let made, made.history == history, made.panes == panes {
            return deliver(made.items)
        }
        let now = now()
        let visited = history.recent(at: now)
        let visitedPaths = Set(visited.map(\.folderPath))
        var unvisited: [Location] = []
        var seen: Set<String> = []
        for path in panes where !visitedPaths.contains(path) && seen.insert(path).inserted {
            unvisited.append(Location(path: path))
        }
        let open = open
        let items = (visited + unvisited).map { location in
            PaletteItem(
                id: .folder(path: location.folderPath), title: Self.title(of: location, home: home),
                frecency: history.frecency(of: location.folderPath, at: now)
            ) { open(location) }
        }
        made = (history, panes, items)
        deliver(items)
    }

    public func cancel() {}

    /// `location`'s path, with `home` written `~` when it is or holds the path.
    static func title(of location: Location, home: String) -> String {
        let path = location.folderPath
        if path == home { return "~" }
        if path.hasPrefix(folderPrefix(home)) { return "~" + path.dropFirst(home.count) }
        return path
    }
}
