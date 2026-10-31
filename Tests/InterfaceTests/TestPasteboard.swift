import AppKit
import Testing

@testable import Interface

/// A pasteboard no other test uses, so tests that run at once don't read each other's items.
func testPasteboard() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("searcher-test-\(UUID().uuidString)"))
}

/// A pasteboard of the test's own, so a test never writes the user's clipboard. Released when
/// `body` returns.
@MainActor
func withTestPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
    let pasteboard = testPasteboard()
    defer { pasteboard.releaseGlobally() }
    try body(pasteboard)
}

/// Puts `urls` on `pasteboard` as Finder writes a drag of them, one file URL item each.
@MainActor
func writeDrag(of urls: [URL], to pasteboard: NSPasteboard) {
    pasteboard.clearContents()
    let items = urls.map { url in
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        return item
    }
    #expect(pasteboard.writeObjects(items))
    // A drop reads the URLs back; if the pasteboard server gave none, the drop would be nil and
    // a test would fail far from the cause.
    #expect(
        PasteboardFileClipboard(pasteboard: pasteboard).fileURLs().map(\.path)
            == urls.map(\.path))
}

/// A drag of `urls` on `pasteboard`, as Finder writes it, offering `mask`.
@MainActor
func dragInfo(
    of urls: [URL], on pasteboard: NSPasteboard,
    mask: NSDragOperation = StubDraggingInfo.noKeys
) -> StubDraggingInfo {
    writeDrag(of: urls, to: pasteboard)
    return StubDraggingInfo(pasteboard: pasteboard, mask: mask)
}
