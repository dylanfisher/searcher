import AppKit
import Base
import Browser

extension ListingViewController {
    /// The thumbnail the service keeps for `item`'s file, as it is in the item's listing; nil when
    /// it keeps none, the file has none, or may not show one.
    func keptThumbnail(_ item: ListingItem) -> CGImage? {
        let entry = item.entry
        guard let thumbnails = item.pane.service.thumbnails,
            ThumbnailService.shows(entry, kind: item.listing.kind(atRow: item.row))
        else { return nil }
        let path = item.pane.location.folderChild(named: entry.name).folderPath
        guard entry.type != .directory || asksForIcon(at: path),
            case .some(.some(let image)) = thumbnails.cached(
                at: path, entry: entry, side: rows.iconSize)
        else { return nil }
        return image
    }

    /// Whether the folder at `path`, a row's, may ask Quick Look for its icon: not when a volume
    /// is mounted there, as a share in /Volumes is, whose icon would be read over the network,
    /// and not before the service's mount table has been read, since it can't tell yet; its
    /// first read asks again (docs/decisions/0129-row-icons-as-finder.md). A service without a
    /// mount table, as in tests, leaves the check to `QuickLookThumbnailer`, which gives a
    /// folder on another device than its parent none.
    func asksForIcon(at path: String) -> Bool {
        guard let mounts = pane.service.mounts else { return true }
        return mounts.isRead && !mounts.isMountPoint(path)
    }

    @objc func rowsOnScreenMayHaveChanged(_ notification: Notification) {
        updateThumbnails()
    }

    /// Asks for the thumbnail of each row on screen that may show one and has none kept or
    /// asked for, and cancels the requests of rows that left the screen, or whose entry or
    /// folder changed. A request cancelled while it waits for its volume's slot is never made;
    /// one being made is kept by the service, and shows when its row is next filled. Rows its
    /// volume hasn't answered with, as cached rows, ask for none, and neither does a folder
    /// whose volume isn't known yet or is a share, nor a volume mounted in it
    /// (`asksForIcon(at:)`). A folder Quick Look refused isn't asked again until the mount table
    /// changes (`ThumbnailService.thumbnail`). An expanded folder's rows ask as their own
    /// folder's pane has answered and its volume allows.
    func updateThumbnails() {
        guard let thumbnails = pane.service.thumbnails, isViewLoaded else { return }
        var onScreen: Set<String> = []
        let mountTableChange = pane.service.mounts?.changeCount
        let count = numberOfRows(in: tableView)
        if listing != nil {
            let rows = tableView.rows(in: tableView.visibleRect)
            for row in rows.lowerBound..<min(rows.upperBound, count) {
                guard let item = item(atRow: row) else {
                    preconditionFailure("row \(row) of \(count) shows nothing")
                }
                guard item.pane.state.isAnswered, let volume = item.pane.folderVolume,
                    ThumbnailService.makes(on: volume)
                else { continue }
                let entry = item.entry
                guard ThumbnailService.shows(entry, kind: item.listing.kind(atRow: item.row)) else {
                    continue
                }
                let path = item.pane.location.folderChild(named: entry.name).folderPath
                guard entry.type != .directory || asksForIcon(at: path) else { continue }
                if let request = thumbnailRequests[path], request.entry == entry {
                    onScreen.insert(path)
                    continue
                }
                if thumbnails.cached(
                    at: path, entry: entry, side: self.rows.iconSize,
                    mountTableChange: mountTableChange) != nil
                {
                    continue
                }
                onScreen.insert(path)
                thumbnailRequests[path]?.task.cancel()
                thumbnailRequests[path] = ThumbnailRequest(
                    path: path, entry: entry,
                    task: requestThumbnail(
                        at: path, entry: entry, of: item.pane, on: volume, from: thumbnails,
                        mountTableChange: mountTableChange))
            }
        }
        for (path, request) in thumbnailRequests where !onScreen.contains(path) {
            request.task.cancel()
            thumbnailRequests[path] = nil
        }
    }

    /// Asks `thumbnails` for the thumbnail of `entry`, the file at `path` in `itemPane`'s rows,
    /// under the mount table's `mountTableChange`, and shows it in the entry's row once made,
    /// unless the request was cancelled first.
    private func requestThumbnail(
        at path: String, entry: DirectoryEntry, of itemPane: Pane, on volume: VolumeIdentity,
        from thumbnails: ThumbnailService, mountTableChange: Int?
    ) -> Task<Void, Never> {
        let side = rows.iconSize
        return Task { [weak self, weak itemPane] in
            let thumbnail: CGImage?
            do {
                thumbnail = try await thumbnails.thumbnail(
                    at: path, entry: entry, side: side, on: volume,
                    mountTableChange: mountTableChange)
            } catch {
                // Cancelled while it waited: the row left the screen.
                return
            }
            guard let self, !Task.isCancelled else { return }
            thumbnailRequests[path] = nil
            guard let thumbnail, let itemPane, let row = row(of: itemPane, named: entry.name),
                item(atRow: row)?.entry == entry,
                let cell = tableView.view(
                    atColumn: tableView.column(withIdentifier: SortColumn.name.identifier),
                    row: row, makeIfNecessary: false) as? NSTableCellView
            else { return }
            cell.imageView?.image = NSImage(thumbnail: thumbnail)
        }
    }
}
