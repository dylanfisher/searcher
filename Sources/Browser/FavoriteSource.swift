import Base
import Foundation

/// The sidebar's favorites as palette items, in sidebar order. Each title is the favorite's path
/// with the home folder written `~`, as `FolderSource`'s, and choosing one hands its location to
/// `open`. The path is where the sidebar last found the item: its bookmark isn't resolved, as
/// that reads the disk. A sync source: it reads the favorites on every key, and makes items again
/// only when they changed.
@MainActor
public final class FavoriteSource: PaletteSource {
    private let favorites: @MainActor () -> [Favorite]
    private let open: @MainActor @Sendable (Location) -> Void
    private let home: String
    /// The items last made, and the paths they were made from.
    private var made: (paths: [String], items: [PaletteItem])?

    /// `favorites` is the list `Settings.favorites` stores; `open` is what choosing one does.
    public init(
        favorites: @escaping @MainActor () -> [Favorite],
        open: @escaping @MainActor @Sendable (Location) -> Void, home: String
    ) {
        self.favorites = favorites
        self.open = open
        self.home = home
    }

    public func gather(_ query: String, deliver: @escaping @MainActor ([PaletteItem]) -> Void) {
        let paths = favorites().map(\.path)
        if let made, made.paths == paths {
            return deliver(made.items)
        }
        let open = open
        let items = paths.map { path in
            let location = Location(path: path)
            return PaletteItem(
                id: .folder(path: path), title: FolderSource.title(of: location, home: home)
            ) { open(location) }
        }
        made = (paths, items)
        deliver(items)
    }

    public func cancel() {}
}
