import Foundation

/// The saved workspaces as palette items, the most recently used first: open ones in the order
/// their windows were last active, then closed ones, the last closed first. A sync source: it
/// reads the list on every key, and makes items again only when the saved workspaces, their
/// names or their order changed.
@MainActor
public final class WorkspaceSource: PaletteSource {
    private let list: WorkspaceList
    private let open: @MainActor @Sendable (UUID) -> Void
    /// The items last made, and the workspaces they were made from.
    private var made: (saved: [Saved], items: [PaletteItem])?

    private struct Saved: Equatable {
        let id: UUID
        let name: String
    }

    /// `open` opens a saved workspace by its ID, or focuses its window if it is open, as
    /// `WorkspaceWindows.open(savedWorkspace:)` does.
    public init(list: WorkspaceList, open: @escaping @MainActor @Sendable (UUID) -> Void) {
        self.list = list
        self.open = open
    }

    public func gather(_ query: String, deliver: @escaping @MainActor ([PaletteItem]) -> Void) {
        let openSaved = list.workspaces.compactMap { workspace in
            workspace.name.map { Saved(id: workspace.id, name: $0) }
        }
        let closed = list.closed.reversed().compactMap { state in
            state.name.map { Saved(id: state.id, name: $0) }
        }
        let saved = openSaved + closed
        if let made, made.saved == saved {
            return deliver(made.items)
        }
        let open = open
        let items = saved.map { saved in
            PaletteItem(id: .workspace(saved.id), title: saved.name) { open(saved.id) }
        }
        made = (saved, items)
        deliver(items)
    }

    public func cancel() {}
}
