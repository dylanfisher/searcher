import Base

/// A tab as plain values: its layout, with ratios, focus, focus history and zoom, and for each
/// leaf the pane's location, view mode, Back and Forward history, selection by name and sort,
/// and its list's expanded folders, with the selection in each in list mode; a pane in column
/// mode keeps the folders its list comes back with (0148-list-tree.md). The only `Codable` form of
/// a tab; `Pane` itself isn't. It also keeps each pane's column widths, in list mode too, so they
/// come back when the pane shows columns again (0098-column-widths-per-window.md). It leaves out
/// the rows, the filter, hidden files, the scroll offset and the selection history, and, in
/// column mode, every column but the focused one's folder, which is the pane's location.
public struct TabState: Codable, Equatable, Sendable {
    public struct PaneState: Equatable, Sendable {
        public let location: Location
        public let viewMode: ViewMode
        public let history: History
        /// The selected entries' names in the folder's own rows. A name no longer in the folder
        /// is dropped on restore.
        public let selection: Set<ExactName>
        /// The entry under the cursor, in `cursorFolder`'s rows.
        public let cursor: ExactName?
        public let sortColumn: SortColumn
        public let sortAscending: Bool
        public let columnWidths: ColumnWidths
        /// The folders expanded in the list, by path, those kept below a collapsed one among
        /// them; in column mode, those the list comes back with (0148-list-tree.md). A restore
        /// expands each as its parent's rows list it, in column mode at the switch to the list.
        public let expanded: Set<Location>
        /// The selected entries' names in expanded folders' rows, by folder; no folder with
        /// nothing selected.
        public let nestedSelection: [Location: Set<ExactName>]
        /// The expanded folder whose rows hold `cursor`; nil for the folder's own rows.
        public let cursorFolder: Location?

        public init(
            location: Location, viewMode: ViewMode, history: History,
            selection: Set<ExactName>, cursor: ExactName?, sortColumn: SortColumn,
            sortAscending: Bool, columnWidths: ColumnWidths, expanded: Set<Location> = [],
            nestedSelection: [Location: Set<ExactName>] = [:], cursorFolder: Location? = nil
        ) {
            self.location = location
            self.viewMode = viewMode
            self.history = history
            self.selection = selection
            self.cursor = cursor
            self.sortColumn = sortColumn
            self.sortAscending = sortAscending
            self.columnWidths = columnWidths
            self.expanded = expanded
            self.nestedSelection = nestedSelection
            self.cursorFolder = cursorFolder
        }

        /// The same pane with `history` and `columnWidths` in place of its own.
        func with(history: History, columnWidths: ColumnWidths) -> PaneState {
            PaneState(
                location: location, viewMode: viewMode, history: history, selection: selection,
                cursor: cursor, sortColumn: sortColumn, sortAscending: sortAscending,
                columnWidths: columnWidths, expanded: expanded, nestedSelection: nestedSelection,
                cursorFolder: cursorFolder)
        }
    }

    public let layout: Layout
    /// One for each of the layout's panes.
    public let panes: [PaneID: PaneState]

    /// - Precondition: `panes` has a state for each of the layout's panes and no other.
    public init(layout: Layout, panes: [PaneID: PaneState]) {
        precondition(
            Set(panes.keys) == Set(layout.panes), "the pane states don't match the layout's leaves")
        self.layout = layout
        self.panes = panes
    }

    /// The same tab with each pane's column widths taken from the pane of `other` with its ID;
    /// a pane `other` doesn't have keeps its own.
    public func withColumnWidths(of other: TabState) -> TabState {
        TabState(
            layout: layout,
            panes: Dictionary(
                uniqueKeysWithValues: panes.map { id, pane in
                    let widths = other.panes[id]?.columnWidths ?? pane.columnWidths
                    return (id, pane.with(history: pane.history, columnWidths: widths))
                }))
    }

    /// The same tab with each pane's Back and Forward passed through `transform`.
    public func withHistories(_ transform: (History) -> History) -> TabState {
        TabState(
            layout: layout,
            panes: panes.mapValues { pane in
                pane.with(history: transform(pane.history), columnWidths: pane.columnWidths)
            })
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case layout, panes
    }

    /// A pane as stored: the layout's order, so the same tab always encodes the same way. Its
    /// location, as each stored location, is a folder's `path` or a server's `server`, never both
    /// (`location(path:server:codingPath:)`).
    private struct StoredPane: Codable {
        let id: PaneID
        let path: String?
        let server: String?
        let viewMode: ViewMode
        let back: [StoredEntry]
        let forward: [StoredEntry]
        /// Sorted by UTF-8 bytes, for the same reason.
        let selection: [String]
        let cursor: String?
        let sortColumn: SortColumn
        let sortAscending: Bool
        /// Left out when no width was set, so a pane whose widths were never set stores what a
        /// file without widths holds.
        let columnWidths: StoredColumnWidths?
        /// The expanded folders' paths, sorted by UTF-8 bytes; left out when none is.
        let expanded: [String]?
        /// Sorted by path the same way; left out when nothing is selected in one.
        let nestedSelection: [StoredFolderSelection]?
        let cursorFolder: String?
    }

    private struct StoredFolderSelection: Codable {
        let path: String
        /// Sorted by UTF-8 bytes.
        let selection: [String]
    }

    private struct StoredColumnWidths: Codable {
        /// Set longest ago first.
        let folders: [StoredFolderWidth]
        let preview: Double?
    }

    private struct StoredFolderWidth: Codable {
        let path: String?
        let server: String?
        let width: Double
    }

    private struct StoredEntry: Codable {
        let path: String?
        let server: String?
        let selected: String?
        let cursorFolder: String?
        /// Sorted by UTF-8 bytes; left out when no folder is expanded.
        let expanded: [String]?

        init(_ entry: History.Entry) {
            (path, server) = TabState.stored(entry.location)
            selected = entry.selected?.name
            cursorFolder = entry.cursorFolder?.folderPath
            expanded = TabState.stored(entry.expanded)
        }

        func entry(codingPath: [any CodingKey]) throws -> History.Entry {
            History.Entry(
                location: try TabState.location(path: path, server: server, codingPath: codingPath),
                selected: selected.map(ExactName.init),
                cursorFolder: try TabState.folder(cursorFolder, codingPath: codingPath),
                expanded: try TabState.folders(expanded, codingPath: codingPath))
        }
    }

    /// `folders`' paths, sorted by UTF-8 bytes, so the same folders always encode the same way;
    /// nil for none. An expanded folder is a folder, never a server.
    private static func stored(_ folders: Set<Location>) -> [String]? {
        folders.isEmpty ? nil : sortedByBytes(folders.map(\.folderPath))
    }

    /// The folder stored as `path`, which must be absolute, as `location(path:server:)` reads;
    /// nil for none.
    private static func folder(_ path: String?, codingPath: [any CodingKey]) throws -> Location? {
        try path.map { try location(path: $0, server: nil, codingPath: codingPath) }
    }

    /// The folders stored as `paths`, as `folder(_:codingPath:)` reads each. A folder stored
    /// twice throws.
    private static func folders(_ paths: [String]?, codingPath: [any CodingKey]) throws
        -> Set<Location>
    {
        var folders: Set<Location> = []
        for path in paths ?? [] {
            guard
                folders.insert(try location(path: path, server: nil, codingPath: codingPath))
                    .inserted
            else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: codingPath, debugDescription: "\(path) is stored twice"))
            }
        }
        return folders
    }

    private static func sortedByBytes(_ strings: [String]) -> [String] {
        strings.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// `location` as stored: a folder's path, or a server's host as it is written.
    private static func stored(_ location: Location) -> (path: String?, server: String?) {
        switch location {
        case .folder(let path): (path, nil)
        case .server(let server): (nil, server.host)
        }
    }

    /// The location stored as `path` or `server`. Both or neither, a path that isn't absolute,
    /// the empty one among them, or a host that names no server, throws, which rejects the whole
    /// workspace, as other data it can't decode does.
    private static func location(path: String?, server: String?, codingPath: [any CodingKey])
        throws -> Location
    {
        func broken(_ reason: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: codingPath, debugDescription: reason))
        }
        switch (path, server) {
        case (let path?, nil):
            guard isAbsolutePath(path) else {
                throw broken("the stored path \"\(path)\" isn't absolute")
            }
            return Location(path: path)
        case (nil, let host?):
            guard let server = Server(host: host) else {
                throw broken("the stored server \"\(host)\" names no server")
            }
            return .server(server)
        case (.some, .some):
            throw broken("a location stores both a path and a server")
        case (nil, nil):
            throw broken("a location stores neither a path nor a server")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(layout, forKey: .layout)
        let stored = layout.panes.map { id in
            guard let pane = panes[id] else { preconditionFailure("pane \(id) has no state") }
            let (path, server) = Self.stored(pane.location)
            return StoredPane(
                id: id, path: path, server: server, viewMode: pane.viewMode,
                back: pane.history.backEntries.map(StoredEntry.init),
                forward: pane.history.forwardEntries.map(StoredEntry.init),
                selection: Self.sortedByBytes(pane.selection.map(\.name)),
                cursor: pane.cursor?.name, sortColumn: pane.sortColumn,
                sortAscending: pane.sortAscending,
                columnWidths: pane.columnWidths.isEmpty
                    ? nil
                    : StoredColumnWidths(
                        folders: pane.columnWidths.folders.map {
                            let (path, server) = Self.stored($0.location)
                            return StoredFolderWidth(path: path, server: server, width: $0.width)
                        },
                        preview: pane.columnWidths.preview),
                expanded: Self.stored(pane.expanded),
                nestedSelection: pane.nestedSelection.isEmpty
                    ? nil
                    : pane.nestedSelection.map {
                        StoredFolderSelection(
                            path: $0.key.folderPath,
                            selection: Self.sortedByBytes($0.value.map(\.name)))
                    }.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) },
                cursorFolder: pane.cursorFolder?.folderPath)
        }
        try container.encode(stored, forKey: .panes)
    }

    /// Stored data whose panes don't match the layout's leaves is rejected, not repaired. A
    /// pane's column widths that `ColumnWidths.problem` finds wrong, or that are stored empty, are
    /// dropped, and the pane keeps the rest: the pane shows the default width, as it would with
    /// none set. Each drop is added to the `DroppedColumnWidths` in the decoder's `userInfo`, if
    /// any (0098-column-widths-per-window.md).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        layout = try container.decode(Layout.self, forKey: .layout)
        let stored = try container.decode([StoredPane].self, forKey: .panes)
        let ids = stored.map(\.id)
        guard ids.count == Set(ids).count, Set(ids) == Set(layout.panes) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "the panes don't match the layout's leaves"))
        }
        let codingPath = decoder.codingPath + [CodingKeys.panes]
        let widths = try stored.enumerated().map { index, pane -> ColumnWidths in
            guard let stored = pane.columnWidths else { return ColumnWidths() }
            let folders = try stored.folders.map {
                ColumnWidths.Folder(
                    location: try Self.location(
                        path: $0.path, server: $0.server, codingPath: codingPath),
                    width: $0.width)
            }
            let problem =
                folders.isEmpty && stored.preview == nil
                ? "column widths are stored with none in them"
                : ColumnWidths.problem(folders: folders, preview: stored.preview)
            if let problem {
                (decoder.userInfo[DroppedColumnWidths.key] as? DroppedColumnWidths)?.add(
                    panes: decoder.codingPath + [CodingKeys.panes], index: index,
                    reason: "pane \(pane.id): \(problem)")
                return ColumnWidths()
            }
            return ColumnWidths(folders: folders, preview: stored.preview)
        }
        panes = Dictionary(
            uniqueKeysWithValues: try zip(stored, widths).map { pane, columnWidths in
                let history = History(
                    back: try pane.back.map { try $0.entry(codingPath: codingPath) },
                    forward: try pane.forward.map { try $0.entry(codingPath: codingPath) })
                let location = try Self.location(
                    path: pane.path, server: pane.server, codingPath: codingPath)
                var nested: [Location: Set<ExactName>] = [:]
                for stored in pane.nestedSelection ?? [] {
                    let folder = try Self.location(
                        path: stored.path, server: nil, codingPath: codingPath)
                    guard
                        nested.updateValue(
                            Set(stored.selection.map(ExactName.init)), forKey: folder)
                            == nil
                    else {
                        throw DecodingError.dataCorrupted(
                            .init(
                                codingPath: codingPath,
                                debugDescription: "pane \(pane.id) stores \(stored.path) twice"))
                    }
                }
                return (
                    pane.id,
                    PaneState(
                        location: location, viewMode: pane.viewMode, history: history,
                        selection: Set(pane.selection.map(ExactName.init)),
                        cursor: pane.cursor.map(ExactName.init), sortColumn: pane.sortColumn,
                        sortAscending: pane.sortAscending, columnWidths: columnWidths,
                        expanded: try Self.folders(pane.expanded, codingPath: codingPath),
                        nestedSelection: nested,
                        cursorFolder: try Self.folder(pane.cursorFolder, codingPath: codingPath))
                )
            })
    }
}
