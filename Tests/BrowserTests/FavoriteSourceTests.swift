import Base
import Foundation
import TestSupport
import Testing

@testable import Browser

private let home = "/Users/me"

/// A favorite source over `favorites`, which the test can change, recording what choosing hands
/// to `open`.
@MainActor
private final class FavoriteFixture {
    let state = State()
    let opened = EventLog<Location>()
    let source: FavoriteSource

    /// What the source reads on every query.
    @MainActor final class State {
        var favorites: [Favorite] = []
    }

    var favorites: [Favorite] {
        get { state.favorites }
        set { state.favorites = newValue }
    }

    init(_ paths: [String]) {
        state.favorites = paths.map { Favorite(path: $0) }
        let state = state
        let opened = opened
        source = FavoriteSource(
            favorites: { state.favorites }, open: { opened.append($0) }, home: home)
    }

    /// The items the source hands over for `query`.
    func items(_ query: String = "") -> [PaletteItem] {
        let delivered = EventLog<[PaletteItem]>()
        source.gather(query) { delivered.append($0) }
        #expect(delivered.all.count == 1)
        return delivered.all.last ?? []
    }
}

@MainActor @Test func favoritesAreFolderItemsInSidebarOrderTitledWithHomeAsTilde() {
    let fixture = FavoriteFixture(["/Applications", "\(home)/Downloads", home, "/Volumes/Work"])

    let items = fixture.items()

    #expect(items.map(\.title) == ["/Applications", "~/Downloads", "~", "/Volumes/Work"])
    #expect(
        items.map(\.id) == [
            .folder(path: "/Applications"), .folder(path: "\(home)/Downloads"),
            .folder(path: home), .folder(path: "/Volumes/Work"),
        ])
    #expect(items.allSatisfy { $0.frecency == 0 })
}

@MainActor @Test func choosingAFavoriteOpensItsPath() {
    let fixture = FavoriteFixture(["/Applications", "\(home)/Downloads"])

    fixture.items()[1].action()

    #expect(fixture.opened.all == [Location(path: "\(home)/Downloads")])
}

/// The path is what the sidebar last found; a bookmark is never resolved, as that reads the disk
/// (PaletteSource).
@MainActor @Test func aFavoriteIsListedAtItsPathWhateverItsBookmark() {
    let fixture = FavoriteFixture([])
    fixture.favorites = [Favorite(path: "\(home)/Old", bookmark: Data("not a bookmark".utf8))]

    let items = fixture.items()
    items[0].action()

    #expect(items.map(\.title) == ["~/Old"])
    #expect(fixture.opened.all == [Location(path: "\(home)/Old")])
}

@MainActor @Test func favoritesChangedSinceTheLastKeyShowAtTheNext() {
    let fixture = FavoriteFixture(["/Applications", "\(home)/Downloads"])
    #expect(fixture.items("a").map(\.title) == ["/Applications", "~/Downloads"])

    fixture.favorites = [Favorite(path: "\(home)/Downloads"), Favorite(path: "/Library")]

    #expect(fixture.items("ap").map(\.title) == ["~/Downloads", "/Library"])
}
