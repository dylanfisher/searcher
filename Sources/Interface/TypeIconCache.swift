import AppKit
import Base
import UniformTypeIdentifiers
import os

/// One icon per file type, shared by every row of that type. Rows show no per-file icons; a
/// file's thumbnail replaces its type icon only once made, for local files
/// (0004-listing-view.md, 0102-thumbnails.md).
@MainActor
public final class TypeIconCache {
    /// The cache the app's listings share.
    public static let shared = TypeIconCache()

    /// The type of a server's share rows, looked up rather than read from a CoreTypes file by
    /// name: its icon came from `GenericSharepoint.icns` before macOS 27.2, which ships no such
    /// file and draws the icon from a recipe (docs/decisions/0152-share-icon-by-type.md).
    nonisolated static let shareTypeIdentifier = "public.file-sharepoint"

    private let makeIcon: @MainActor (UTType) -> NSImage
    private var icons: [UTType: NSImage] = [:]
    private let shareTypeIdentifier: String
    /// Where a share type the system doesn't declare is reported; share rows then show a volume's
    /// icon. Tests read it.
    var logFault: (String) -> Void = { message in
        Logger(category: .pane).fault("\(message, privacy: .public)")
    }

    /// `makeIcon` is called once per type. Rows share the image it returns, so callers must not
    /// change it. `shareTypeIdentifier` names the type whose icon share rows show,
    /// `TypeIconCache.shareTypeIdentifier` when nil; tests replace it.
    public init(
        makeIcon: @escaping @MainActor (UTType) -> NSImage = { NSWorkspace.shared.icon(for: $0) },
        shareTypeIdentifier: String? = nil
    ) {
        self.makeIcon = makeIcon
        self.shareTypeIdentifier = shareTypeIdentifier ?? Self.shareTypeIdentifier
    }

    /// The icon of a server's share row: the share type's, made the first time a row shows it, as
    /// every type icon is. If the system doesn't declare that type, a fault says so once and the
    /// rows show a volume's icon (docs/decisions/0152-share-icon-by-type.md).
    private(set) lazy var shareIcon: NSImage = {
        guard let type = UTType(shareTypeIdentifier) else {
            logFault(
                "the system declares no \(shareTypeIdentifier) type; share rows show the volume icon"
            )
            return icon(for: .volume)
        }
        return icon(for: type)
    }()

    /// The cloud with a down arrow that Finder shows by an iCloud item that isn't downloaded, made
    /// the first time a row shows it and shared by every such row. A template, so it takes its
    /// view's tint.
    public private(set) lazy var notDownloadedBadge = NSImage.symbol("icloud.and.arrow.down")

    /// The chevron's size and weight, Finder's: about 6 points tall and 3.5 wide, a thin stroke,
    /// beside a name 13 points high (docs/decisions/0046-column-view.md).
    static let folderChevronConfiguration = NSImage.SymbolConfiguration(
        pointSize: 7, weight: .regular, scale: .medium)

    /// The chevron Finder draws at the right of a folder row in column view, made the first time a
    /// column shows one and shared by every such row. A template, so it takes its view's tint.
    public private(set) lazy var folderChevron = NSImage.symbol(
        NSImage.chevronRightSymbol, configuration: Self.folderChevronConfiguration)

    public func icon(for type: UTType) -> NSImage {
        if let icon = icons[type] {
            return icon
        }
        let icon = makeIcon(type)
        icons[type] = icon
        return icon
    }
}
