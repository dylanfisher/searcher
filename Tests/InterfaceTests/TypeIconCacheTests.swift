import AppKit
import TestSupport
import Testing
import UniformTypeIdentifiers

@testable import Interface

/// The TIFF bytes of a red square `side` points wide, as an icon file read from disk gives them.
@MainActor
func redSquareData(side: CGFloat) throws -> Data {
    let icon = NSImage(size: NSSize(width: side, height: side))
    icon.lockFocus()
    NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: side, height: side))
    icon.unlockFocus()
    return try #require(icon.tiffRepresentation)
}

/// Makes a new image per call and counts the calls by type.
@MainActor
final class IconMaker {
    private(set) var calls: [UTType: Int] = [:]

    func icon(for type: UTType) -> NSImage {
        calls[type, default: 0] += 1
        return NSImage(size: NSSize(width: 16, height: 16))
    }
}

@MainActor @Test func makesOneIconPerType() {
    let maker = IconMaker()
    let cache = TypeIconCache(makeIcon: maker.icon(for:))

    let first = cache.icon(for: .mp3)
    let second = cache.icon(for: .mp3)
    let folder = cache.icon(for: .folder)

    #expect(first === second)
    #expect(first !== folder)
    #expect(maker.calls == [.mp3: 1, .folder: 1])
}

@MainActor @Test func theNotDownloadedBadgeIsMadeOnce() {
    let cache = TypeIconCache()
    #expect(cache.notDownloadedBadge === cache.notDownloadedBadge)
    #expect(cache.notDownloadedBadge.isTemplate)
}

/// Rows redrawn while the share icon is read ask for it again and again; each controller that
/// asked hears once that it landed, not once per ask.
@MainActor @Test func asksWhileTheShareIconIsReadRunOneCallbackPerOwner() async throws {
    let (landed, land) = AsyncStream<Void>.makeStream()
    let data = try redSquareData(side: 32)
    let cache = TypeIconCache(readIcons: { _ in
        for await _ in landed { break }
        return [TypeIconCache.shareIconName: data]
    })
    let firstOwner = NSObject()
    let secondOwner = NSObject()
    var first = 0
    var second = 0
    for _ in 0..<50 { _ = cache.shareIcon(for: firstOwner) { first += 1 } }
    for _ in 0..<3 { _ = cache.shareIcon(for: secondOwner) { second += 1 } }

    land.yield()

    // Every waiter runs in one pass, so once both have run, none is left to.
    await settle { first > 0 && second > 0 }
    #expect(first == 1)
    #expect(second == 1)
}
