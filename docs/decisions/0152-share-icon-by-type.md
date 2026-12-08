# 0152. A share row's icon is the share type's, looked up, not a CoreTypes file read by name

- **Date:** 2026-12-08
- **Status:** proposed
- **Amends:** [0114](0114-server-location.md): the "List and column rows" row of its table,
  "CoreTypes' `GenericSharepoint` icon (read as `CoreTypesIcons` reads sidebar glyphs)";
  [0115](0115-server-shares.md): "An unmounted share, until it is mounted.
  `GenericSharepoint` icon", which takes the same icon.

## Context

SI.1. `TypeIconCache.shareIcon` read `GenericSharepoint.icns` from
`/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources` on a `BlockingCallThread`,
and showed a volume's type icon until the read landed and whenever it found no file. macOS 27.2
ships no such file, so every share row showed the volume icon, with no message, and
`aWindowAtAServerReadsTheShareIconFromTheSystem` failed. The test was added on 2026-10-26 and
passed under macOS 27.0.1, so the file went in 27.1 or 27.2.

### Probes (macOS 27.2, build 26B123, SDK 27.2, 2026-12-08)

A `swiftc` program in the scratchpad drew each candidate at 128 by 128 pixels and took the mean
absolute difference per RGBA channel (0 to 255) from `GenericSharepoint.icns`, copied for the
comparison from the macOS 12.7.6 Mac (`mbp2015`) and not kept.

**Where `GenericSharepoint` went.** CoreTypes' `Info.plist` names the icon by type. On macOS
12.7.6, `public.file-sharepoint` ("sharepoint") has `UTTypeIconFile` `GenericSharepoint.icns`.
On 27.2 the same type conforms to `com.apple.folder-icon` and has instead
`ISFolderIconConfiguration` with `ISSymbolName` `figure.2.arms.open`: IconServices draws a
folder embossed with two figures. The file is gone, not renamed: 27.2's 307 resources have no
file with "share" in its name, and `NSImage(named: "GenericSharepoint")` is nil. The icon moved
from a file to a recipe on the type, so a lookup by type finds it on both systems.

| Candidate on 27.2 | What it draws | Diff from old `GenericSharepoint` |
|---|---|---|
| `NSWorkspace.icon(for: UTType("public.file-sharepoint"))` | Folder with two figures embossed | 14.2 |
| `com.apple.servers-folder` type | The same image | 14.2 |
| `public.volume` type (the old stand-in) | Plain folder | 1.6 |
| `public.folder` type | Plain folder | 13.3 |
| `NSWorkspace.icon(forFile:)` on a mounted SMB share (`//dylan@HAL9000/music`) | Teal drive with a globe, the network volume icon | 68.5 |
| `com.apple.file-server` type | The same drive with a globe | 68.5 |
| `com.apple.mount-point` type | A document with a terminal glyph | 89.7 |
| `NSImage.networkName`, `GenericNetworkIcon.icns`, `ConnectToIcon.icns` | Globe | 70.7 to 71.6 |
| `SidebarServerDrive.icns` | Sidebar template glyph | 118.4 |
| `NSImage(systemSymbolName: "figure.2.arms.open")` | The bare symbol | 117.4 |

The old `GenericSharepoint` is a folder embossed with three figures. Its emboss is faint, so the
plain folder differs from it least by pixels; the numbers rank shape and color, not the emblem.
By eye the share type's icon is the old icon redrawn: the same folder with figures, two now
instead of three. No other public source draws a folder with figures.

`UTType("public.file-sharepoint")` is declared (`isDeclared` true, not dynamic). The SDK has no
named constant for it (`UTCoreTypes.h`), so it is looked up by identifier.
`UTType.init?(_:)` returns nil for an identifier the system doesn't know (`UTType.h`).

## Decision

- **A share row shows the icon of `public.file-sharepoint`**, from `NSWorkspace.icon(for:)`
  through `TypeIconCache.icon(for:)`, as every type icon is (0004). It is made the first time a
  row shows it and shared by every share row. The type is the source, not a file, so a system
  that redraws or moves the icon still gives it.
- **No read off the main thread.** The lookup reads no file: `icon(for: UTType)` runs on the
  main thread for every type in every listing (0004), and IconServices draws the image when the
  row draws, as for any type icon. The `BlockingCallThread` read, the volume stand-in while it
  ran, and the callback that redrew rows when it landed go, since nothing is read.
- **A missing type fails loudly once.** If `UTType("public.file-sharepoint")` is nil, the cache
  logs one fault in the `pane` category, "the system declares no public.file-sharepoint type;
  share rows show the volume icon", and share rows show a volume's type icon. This replaces the
  silent stand-in. If the system declares the type but gives it no icon, `NSWorkspace` returns
  its generic icon; that case can't be told apart and isn't reported.
- **The governing rule, 0114:** "List and column rows | CoreTypes' `GenericSharepoint` icon
  (read as `CoreTypesIcons` reads sidebar glyphs)". The icon chosen is the one 0114 named, as
  the system draws it now; only where it comes from changes.

## macOS 14

Not run on macOS 14. `UTType(_:)` and `NSWorkspace.icon(for: UTType)` are macOS 11 API. The
type is declared on 12.7.6 with `GenericSharepoint.icns` and on 27.2 with its recipe, and the
file was still read under 27.0.1, so 14 through 26 declare the type and show the file's icon
through it. That is inferred from both ends, not seen.

## For Dylan to check against Finder

Neither the Finder claim in 0114 nor this choice has been seen beside Finder; 0114 marks it
*(unverified)*. On 27.2, open HAL9000 in Finder (column and list view) and compare a share
row's icon, mounted and unmounted, with ours. Ours is the blue folder with two figures. If
Finder draws the teal drive with a globe (what `icon(forFile:)` gives a mounted share) for
mounted shares, the share type is wrong for those rows and the mounted rows should take the
mount point's file icon instead.

## Consequences

- `CoreTypesIcons` now reads only the Applications sidebar glyph (0138).
- `TypeIconCache` takes the share type's identifier in its init, so a test can name a type the
  system doesn't know.
