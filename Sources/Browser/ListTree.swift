import Base
import Foundation

/// A list pane's expanded folders, as Finder's disclosure triangles show them: each expanded
/// folder row is a `TreeBranch` whose pane lists the folder in the list's sort and hidden-files
/// setting, as `ColumnTrail` is a trail of column panes (0041-column-model.md). The tree maps
/// each flat row of the list to `(pane, row, depth)` and back with a binary search per level,
/// over each branch's running totals of the rows shown beneath its expanded folders; it keeps
/// no flat array (0148-list-tree.md).
@MainActor
public final class ListTree {
    /// One flat row of the tree: row `row` of `pane`'s rows (`listing(of:)`), `depth` levels
    /// below the list's own rows.
    public struct Item {
        public let pane: Pane
        public let row: Int
        public let depth: Int
    }

    /// The list pane. It holds the tree, so the tree doesn't hold it.
    unowned let owner: Pane
    /// The list pane's own rows and the folders expanded in them. It holds the list pane
    /// unowned, as the tree does.
    let root: TreeBranch
    /// Every branch, the root's included, by its pane.
    private var branches: [ObjectIdentifier: TreeBranch] = [:]
    /// The folders expanded, by name with their locations, under the folder whose rows hold
    /// them. A collapse keeps the ones below the collapsed folder, so expanding it again expands
    /// them as its rows list them; Collapse All, a folder's row going and its volume going
    /// forget them.
    private var expanded: [Location: [String: Location]] = [:]
    /// Goes up each time the rows the tree shows change, so a view can tell when to reload.
    public private(set) var version = 0
    /// The expanded folders' panes that want a folder monitor, not yet handed out by
    /// `takePanesToWatch()`.
    private var panesToWatch: [Pane] = []
    /// The branches whose panes may hold part of the selection, by pane. Each pane keeps its
    /// own `Selection` of its own rows; the tree only says which of them count, so a pane
    /// left out has nothing selected.
    private var selecting: [ObjectIdentifier: TreeBranch] = [:]
    /// The branch whose pane holds the cursor, and the one whose pane holds the anchor, each in
    /// that pane's `Selection`.
    private var cursorBranch: TreeBranch
    private var anchorBranch: TreeBranch
    /// Set while the tree changes its panes' selections itself, so `paneDidSelect` leaves them.
    private var isSelecting = false
    /// Goes up with each selection the user or a command makes in the tree's rows, so the
    /// cursor after a trash knows when one was made; a collapse dropping rows isn't one.
    private var choices = 0
    /// Set by Move to Trash on the tree's selection: which trash it was, `choices` then, the
    /// cursor's entry and its path, and the entries after and before what the trash takes, by
    /// flat row (`moveCursorPastSelectionOnceGone`).
    private var cursorAfterTrash:
        (
            trash: Int, choices: Int, cursor: TreeEntry, cursorPath: String,
            next: [TreeEntry]
        )?
    /// Counts the trashes `moveCursorPastSelectionOnceGone` noted.
    private var trashCount = 0
    /// Goes up with each change of a pane's selection, so `choose(by:_:)` tells whether a
    /// choice changed anything.
    private var selectionChanges = 0
    /// A restored selection waiting for the expanded folders it names to open, as a restore at
    /// launch or Back brings it before their rows: `choices` when it was made, and each
    /// folder's part (`restore(expanded:selecting:)`).
    private var waitingSelection: (choices: Int, parts: [Location: Selection])?
    /// Where a branch's rows find its expanded folders' rows. Tests suspend a queue of their
    /// own here to hold one.
    var remapQueue = DispatchQueue.global(qos: .userInitiated)
    #if DEBUG
        /// The steps row lookups have taken on the main thread, one per child a binary search
        /// looks at. Debug builds only.
        private(set) var mainWork = 0
    #endif

    init(owner: Pane) {
        self.owner = owner
        root = TreeBranch(pane: owner, parent: nil, name: "", row: -1)
        branches[ObjectIdentifier(owner)] = root
        selecting[ObjectIdentifier(owner)] = root
        cursorBranch = root
        anchorBranch = root
    }

    /// The rows the tree shows: the list's and every expanded folder's.
    public var count: Int { root.shownRows }

    /// The folders expanded, open or not, those kept below a collapsed one among them, as
    /// `TabState` and Back keep them. A server's shares expanded in the server's own rows are
    /// left out: a share's row is named for the share, which its mount point's path doesn't
    /// tell, so the folders kept below it come back as below a collapsed share.
    public var expandedFolders: Set<Location> {
        var folders: Set<Location> = []
        for (parent, children) in expanded where parent.isFolder {
            folders.formUnion(children.values)
        }
        return folders
    }

    /// Remembers `folders` as expanded, each under its parent folder, as a restore at launch or
    /// Back brings them, so each expands as its parent's rows list it and is forgotten when rows
    /// that tell don't, as any remembered folder is; one not under the list pane's folder is
    /// dropped. Each of `selections` waits for its folder's pane, until a selection is made in
    /// the tree; the one with a cursor takes the tree's cursor, and the one with an anchor its
    /// anchor. Rows the list pane has already, the recent listings' kept rows or a split's
    /// source's, are mapped now, so the folders expand without waiting for its listing.
    ///
    /// - Precondition: the tree is new: nothing expanded, remembered or mapped yet.
    func restore(expanded folders: Set<Location>, selecting selections: [Location: Selection]) {
        precondition(
            branches.count == 1 && expanded.isEmpty && !root.remapIsRunning,
            "a tree restored after use")
        for folder in folders {
            guard let parent = folder.parent, let path = folder.path else { continue }
            if let root = owner.location.path, !isPath(path, atOrUnder: root) || path == root {
                continue
            }
            expanded[parent, default: [:]][folder.name] = folder
        }
        if !selections.isEmpty {
            waitingSelection = (choices, selections)
        }
        remap(root)
    }

    /// The rows the tree shows of `pane`, a pane of the tree: its listing as the tree last
    /// mapped it, which `item(atRow:)` and `flatRow(of:row:)` count in. Nil while it has none.
    public func listing(of pane: Pane) -> Listing? {
        branches[ObjectIdentifier(pane)]?.listing
    }

    /// The expanded folder `name` in `pane`'s rows; nil when it isn't expanded or `pane` isn't
    /// one of the tree's.
    public func branch(named name: String, in pane: Pane) -> TreeBranch? {
        guard let parent = branches[ObjectIdentifier(pane)] else { return nil }
        return child(named: name, of: parent)
    }

    /// The pane, row and depth of the flat row `flat`: a binary search over each level's
    /// expanded folders, down from the list's rows.
    ///
    /// - Precondition: `flat` is less than `count`.
    public func item(atRow flat: Int) -> Item {
        precondition(flat >= 0 && flat < count, "row \(flat) of \(count)")
        var work = 0
        defer { countWork(work) }
        var branch = root
        var flat = flat
        while true {
            // The children whose rows start at or before `flat`.
            var low = 0
            var high = branch.children.count
            while low < high {
                work += 1
                let middle = (low + high) / 2
                if branch.start(ofChild: middle) <= flat { low = middle + 1 } else { high = middle }
            }
            if low > 0 {
                let start = branch.start(ofChild: low - 1)
                let child = branch.children[low - 1]
                if flat < start + child.shownRows {
                    branch = child
                    flat -= start
                    continue
                }
            }
            return Item(pane: branch.pane, row: flat - branch.totals[low], depth: branch.depth)
        }
    }

    /// The flat row of `pane`'s row `row`, in the rows `listing(of:)` holds: a binary search per
    /// level, up from `pane`'s. Nil when `pane` isn't one of the tree's or has no such row.
    public func flatRow(of pane: Pane, row: Int) -> Int? {
        guard let branch = branches[ObjectIdentifier(pane)], let listing = branch.listing,
            row >= 0, row < listing.count
        else { return nil }
        var work = 0
        defer { countWork(work) }
        var flat = branch.offset(ofRow: row, work: &work)
        var node = branch
        while let parent = node.parent {
            flat += parent.start(ofChild: parent.childIndex(atOrAfter: node.row, work: &work))
            node = parent
        }
        return flat
    }

    /// The flat row of the folder row whose rows `pane`, an expanded folder's pane, shows; nil
    /// for the list pane and a pane that isn't the tree's.
    public func folderRow(of pane: Pane) -> Int? {
        guard let branch = branches[ObjectIdentifier(pane)], let parent = branch.parent else {
            return nil
        }
        return flatRow(of: parent.pane, row: branch.row)
    }

    private func countWork(_ work: Int) {
        #if DEBUG
            mainWork += work
        #endif
    }

    // MARK: - Expand and collapse

    /// Expands the folder row `name` in `pane`'s rows: its branch lists the folder at
    /// `ListingLoad.Priority.visible`, and its rows show once they land. With `all`, every
    /// folder below it too, each level as its rows land (Expand All). Does nothing for a name
    /// the rows don't list as a folder, in filtered rows, which show no folder's rows, or for a
    /// pane that isn't the tree's.
    func expand(_ name: String, in pane: Pane, all: Bool) {
        guard let parent = branches[ObjectIdentifier(pane)] else { return }
        if let child = child(named: name, of: parent) {
            guard all else { return }
            expandAll(child)
            return
        }
        guard let listing = parent.listing, listing.filter.isEmpty,
            let row = listing.row(named: name),
            let location = folder(atRow: row, of: listing, in: parent)
        else { return }
        let child = makeBranch(named: name, atRow: row, at: location, in: parent)
        child.expandsAll = all
        grow(parent, by: parent.add(child))
        remap(child)
        version += 1
        owner.reportChange()
    }

    /// Collapses the expanded folder `name` in `pane`'s rows: its pane and those below it
    /// close, so their loads and monitors stop, and the rows they showed are deselected. The
    /// folders expanded below it are kept for the next expand, unless `all` forgets them
    /// (Collapse All). A folder expanded but closed, as under a filter, is forgotten, so it
    /// doesn't open again when the filter clears; `all` forgets the folders below it too.
    func collapse(_ name: String, in pane: Pane, all: Bool) {
        guard let parent = branches[ObjectIdentifier(pane)] else { return }
        guard let child = child(named: name, of: parent) else {
            expanded[parent.pane.location]?[name] = nil
            // Collapse All on a collapsed folder still forgets what was expanded below it.
            guard all, let location = folderLocation(named: name, in: parent) else { return }
            forget(under: location)
            return
        }
        // A folder collapsed by hand isn't expanded again as its parent's rows land.
        parent.expandsAll = false
        expanded[parent.pane.location]?[child.name] = nil
        if all { forget(under: child.pane.location) }
        close(child)
        grow(parent, by: -parent.remove(child))
        version += 1
        owner.reportChange()
    }

    /// Marks `branch` and every branch below it to expand each folder its rows bring, and
    /// finds those already listed.
    private func expandAll(_ branch: TreeBranch) {
        branch.expandsAll = true
        remap(branch)
        for child in branch.children { expandAll(child) }
    }

    /// The branch of `parent`'s expanded folder row `name`.
    private func child(named name: String, of parent: TreeBranch) -> TreeBranch? {
        guard let row = parent.listing?.row(named: name) else { return nil }
        var work = 0
        let index = parent.childIndex(atOrAfter: row, work: &work)
        guard index < parent.children.count, parent.children[index].row == row else { return nil }
        return parent.children[index]
    }

    /// The folder `listing`'s row `row` stands for, when it is one a branch can show: a folder,
    /// not a package, a link or a share that isn't mounted (`Pane.childLocation(of:)`).
    private func folder(atRow row: Int, of listing: Listing, in parent: TreeBranch) -> Location? {
        let entry = listing[row]
        guard entry.type == .directory else { return nil }
        return parent.pane.childLocation(of: entry)
    }

    /// The folder the row `name` of `parent`'s rows stands for, or would in a folder: the
    /// rows' location for it when they list it, else the child of `parent`'s folder by that
    /// name. Nil for a server's row its rows don't list.
    private func folderLocation(named name: String, in parent: TreeBranch) -> Location? {
        if let listing = parent.listing, let row = listing.row(named: name),
            let location = folder(atRow: row, of: listing, in: parent)
        {
            return location
        }
        guard parent.pane.location.isFolder else { return nil }
        return parent.pane.location.folderChild(named: name)
    }

    /// A branch for the folder row `name` at `row` of `parent`'s rows, whose pane lists
    /// `location` and reports its changes here.
    private func makeBranch(
        named name: String, atRow row: Int, at location: Location, in parent: TreeBranch
    ) -> TreeBranch {
        let restored = takeWaitingSelection(at: location)
        let pane = Pane(branchAt: location, of: owner, selecting: restored ?? Selection())
        pane.isVisible = owner.isVisible
        pane.containingTree = self
        let branch = TreeBranch(pane: pane, parent: parent, name: name, row: row)
        pane.onChange = { [weak self, weak branch] in
            guard let self, let branch else { return }
            self.branchDidChange(branch)
        }
        branches[ObjectIdentifier(pane)] = branch
        panesToWatch.append(pane)
        if restored != nil {
            selecting[ObjectIdentifier(pane)] = branch
            if pane.selection.cursor != nil { cursorBranch = branch }
            if pane.selection.anchor != nil { anchorBranch = branch }
        }
        expanded[parent.pane.location, default: [:]][name] = location
        return branch
    }

    /// The part of the waiting restored selection for the folder at `location`, taken out of
    /// it; nil when none waits, or a selection was made in the tree since it was restored.
    private func takeWaitingSelection(at location: Location) -> Selection? {
        guard let waiting = waitingSelection else { return nil }
        guard waiting.choices == choices else {
            waitingSelection = nil
            return nil
        }
        guard let part = waiting.parts[location] else { return nil }
        waitingSelection?.parts[location] = nil
        if waitingSelection?.parts.isEmpty == true { waitingSelection = nil }
        return part
    }

    /// `branch` shows `delta` rows more: each ancestor's totals after it move.
    private func grow(_ branch: TreeBranch, by delta: Int) {
        guard delta != 0 else { return }
        var node = branch
        while let parent = node.parent {
            parent.childDidGrow(node, by: delta)
            node = parent
        }
    }

    /// Closes `branch` and every branch below it, and forgets their panes. Their rows go, and
    /// with them the part of the selection in them (`dropSelection(in:)`).
    private func close(_ branch: TreeBranch) {
        dropSelection(in: branch)
        forgetPanes(of: branch)
        branch.close()
    }

    private func forgetPanes(of branch: TreeBranch) {
        branches[ObjectIdentifier(branch.pane)] = nil
        for child in branch.children { forgetPanes(of: child) }
    }

    /// Forgets the folders expanded at or below `location`, a folder: every branch is one,
    /// since a server is only ever the list pane's own place.
    private func forget(under location: Location) {
        guard let path = location.path else {
            preconditionFailure("a branch at \(location), which isn't a folder")
        }
        expanded = expanded.filter { key, _ in
            !(key.path.map { isPath($0, atOrUnder: path) } ?? false)
        }
    }

    /// The folder `name` at `location` went from `branch`'s rows, as rows that tell show: it is
    /// forgotten with the folders expanded below it.
    private func depart(_ name: String, at location: Location, from branch: TreeBranch) {
        expanded[branch.pane.location]?[name] = nil
        forget(under: location)
    }

    /// The item at `from` is about to be renamed to `to`, in the same folder: the undo history
    /// tells every list's tree before the rename, its undo or its redo runs, and tells it the
    /// other way if it ends without renaming (`UndoHistory.reportRenames(to:_:)`). A folder
    /// remembered as expanded is remembered under its new name in place of its old one, with
    /// the folders expanded below it at their new paths, as Finder keeps a renamed folder
    /// open; any other item, a collapsed folder among them, changes nothing. Its branch, when
    /// open, takes the new name and keeps the old one among its pending names, so rows from
    /// before the rename keep it (`finishRemap`). A move into another folder is never told,
    /// and keeps nothing (0148-list-tree.md).
    public func willRename(_ from: String, to: String) {
        let old = Location(path: from)
        let new = Location(path: to)
        guard let parent = old.parent, new.parent == parent, expanded[parent]?[old.name] != nil,
            !expanded.keys.contains(where: { $0.path.map { isPath($0, atOrUnder: to) } ?? false }),
            expanded[parent]?[new.name] == nil
        else { return }
        let branch = branches.values.first { $0.pane.location == parent }
        let child = branch?.children.first { $0.name == old.name }
        // An item its rows list by the new name, other than the folder itself under a name it
        // had, is in the way: the rename will fail, so nothing moves.
        if let listing = branch?.listing, listing.row(named: new.name) != nil,
            child?.pendingNames.contains(new.name) != true
        {
            return
        }
        let moved = expanded.filter { key, _ in
            key.path.map { isPath($0, atOrUnder: from) } ?? false
        }
        expanded[parent]?[old.name] = nil
        forget(under: old)
        for (folder, names) in moved {
            expanded[Self.moved(folder, from: from, to: to)] = names.mapValues {
                Self.moved($0, from: from, to: to)
            }
        }
        expanded[parent, default: [:]][new.name] = new
        guard let branch else { return }
        child?.rename(to: new.name, at: branch.pane.stateVersion)
        remap(branch)
    }

    /// The rename of `from` to `to` announced by `willRename(_:to:)` ended, `made` or not: the
    /// undo history tells every list's tree once it takes the operation in. Its branch's pending
    /// names can go once none of its renames is running and newer rows list its name, so the
    /// branch's rows are mapped again.
    public func renameEnded(_ from: String, to: String, made: Bool) {
        let old = Location(path: from)
        let new = Location(path: to)
        guard let parent = old.parent, new.parent == parent,
            let branch = branches.values.first(where: { $0.pane.location == parent }),
            let child = branch.children.first(where: { child in
                [old.name, new.name].contains {
                    $0 == child.name || child.pendingNames.contains($0)
                }
            }),
            child.renameEnded(made: made)
        else { return }
        remap(branch)
    }

    /// Whether a folder is at `path`; false for no path, as a server's share has none. Read off
    /// the main thread.
    private nonisolated static func isFolder(at path: String?) -> Bool {
        guard let path else { return false }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            && isFolder.boolValue
    }

    /// `location`, at or under `from`, at the same place under `to`; any other as it is.
    nonisolated static func moved(_ location: Location, from: String, to: String) -> Location {
        guard let path = location.path, isPath(path, atOrUnder: from) else { return location }
        return Location(path: to + path.dropFirst(from.count))
    }

    // MARK: - Following the panes

    /// The list pane reports a change: its rows are mapped again when they changed, and the
    /// cursor goes on past a trash that has landed.
    func ownerDidChange() {
        remapIfStale(root)
        selectNextIfTrashLanded()
    }

    /// A branch's pane changed: its rows are mapped again when they changed, and the list pane
    /// reports the change.
    private func branchDidChange(_ branch: TreeBranch) {
        guard branches[ObjectIdentifier(branch.pane)] === branch else { return }
        if branch.pane.monitorGeneration != branch.watchedGeneration {
            branch.watchedGeneration = branch.pane.monitorGeneration
            panesToWatch.append(branch.pane)
        }
        remapIfStale(branch)
        owner.reportChange()
    }

    /// The panes of the expanded folders opened, or whose volume mounted again (their
    /// `monitorGeneration` moved), since the last call and still open: each wants a folder
    /// monitor. The view asks at each of the list's changes, and Expand All brings a change per
    /// folder, so this costs a step per pane handed out, never one per expanded folder.
    public func takePanesToWatch() -> [Pane] {
        defer { panesToWatch = [] }
        return panesToWatch.filter { branches[ObjectIdentifier($0)]?.pane === $0 }
    }

    private func remapIfStale(_ branch: TreeBranch) {
        let version = branch.pane.stateVersion
        guard branch.mappedVersion != version, branch.skippedVersion != version else { return }
        remap(branch)
    }

    /// Maps `branch`'s rows as its pane has them now. Its expanded folders' rows, the folders
    /// remembered under it and, while it expands all, its folder rows are found by name off
    /// the main thread; then its children's rows and its ancestors' totals change on the main
    /// thread, which costs a step per child, nothing per entry. A branch with nothing to find
    /// takes its rows at once.
    private func remap(_ branch: TreeBranch) {
        guard !branch.remapIsRunning else {
            branch.remapIsWanted = true
            return
        }
        let state = branch.pane.state
        let version = branch.pane.stateVersion
        let open = branch.children.flatMap { [$0.name] + $0.pendingNames }
        let remembered = Set((expanded[branch.pane.location] ?? [:]).keys).subtracting(open)
        let names = open + remembered
        let scans = branch.expandsAll
        let settles = Self.settlesExpandAll(state)
        let decides = Self.decides(state)
        // Each renamed folder's names, with their paths, to look for on disk when the rows
        // miss it (`finishRemap`).
        let renamed = branch.children.filter { !$0.pendingNames.isEmpty }.map { child in
            ([child.name] + child.pendingNames).map {
                (name: $0, path: branch.pane.location.folderChild(named: $0).path)
            }
        }
        guard let listing = state.listing, listing.filter.isEmpty, !names.isEmpty || scans else {
            finishRemap(
                branch, listing: state.listing, at: version, looked: [], found: [:],
                folders: [], settles: settles, decides: decides, isStale: false)
            return
        }
        branch.remapIsRunning = true
        let generation = branch.childrenGeneration
        remapQueue.async { [weak self, weak branch] in
            var found: [String: Int] = [:]
            for name in names {
                if let row = listing.row(named: name), listing[row].type == .directory {
                    found[name] = row
                }
            }
            // Rows that have the folder under its name but give it no row hide it, as hidden
            // files turned off do: it is there, hidden, so the rows tell, whatever is on disk.
            let isStale =
                decides
                && renamed.contains { names in
                    names.allSatisfy { found[$0.name] == nil }
                        && !listing.hasEntry(named: names[0].name)
                        && names.contains { Self.isFolder(at: $0.path) }
                }
            var folders: [(name: String, row: Int)] = []
            if scans {
                for row in 0..<listing.count where listing[row].type == .directory {
                    folders.append((listing[row].name, row))
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let branch,
                        self.branches[ObjectIdentifier(branch.pane)] === branch
                    else { return }
                    branch.remapIsRunning = false
                    // An expand or collapse since asks for rows this result doesn't hold.
                    guard generation == branch.childrenGeneration else { return self.remap(branch) }
                    self.finishRemap(
                        branch, listing: listing, at: version, looked: Set(names), found: found,
                        folders: folders, settles: settles, decides: decides, isStale: isStale)
                    self.owner.reportChange()
                    if branch.remapIsWanted {
                        branch.remapIsWanted = false
                        self.remap(branch)
                    } else {
                        self.remapIfStale(branch)
                    }
                }
            }
        }
    }

    /// Whether a branch in `state` has expanded all its rows will bring: they show the whole
    /// folder, or it can't be listed.
    private static func settlesExpandAll(_ state: ListingState) -> Bool {
        switch state {
        case .loaded, .serverListed, .denied, .failed, .notConnected: true
        case .slow(let kept), .offline(let kept): kept?.isComplete ?? false
        case .loading, .partial, .cachedRefreshing: false
        }
    }

    /// Whether rows in `state` tell for each folder whether it is there: a whole, unfiltered
    /// listing, or a server's listing, which is its shares as the mount table has them
    /// (docs/decisions/0115-server-shares.md). A filter hides rows that are still there, and
    /// no rows, a failure, a first batch, cached rows or a server's rows kept while slow or
    /// offline can't tell.
    static func decides(_ state: ListingState) -> Bool {
        guard let listing = state.listing, listing.filter.isEmpty else { return false }
        if case .serverListed = state { return true }
        return state.showsCompleteListing
    }

    /// Takes `listing` as `branch`'s rows at `version`, with `found` the rows of the folders
    /// expanded or remembered in it, of the names `looked` for, and `folders` its folder rows
    /// while it expands all. A folder remembered since the search started, as a rename
    /// remembers its new name (`willRename(_:to:)`), waits for the next one.
    ///
    /// An expanded folder stays while the rows list its name or one of its pending names, rows
    /// from before a rename; once rows newer than its last rename, with none running, list its
    /// name, its pending names go, and a renamed branch, whose pane lists the old path, gives
    /// way to one at the new path (`TreeBranch.isSettled(at:)`). Rows that decide and list
    /// none of its names, while one of its renames runs or a folder is on disk under one of
    /// them (`isStale`), were read during a rename and aren't taken; otherwise the folder
    /// went, and is forgotten.
    ///
    /// Filtered rows show no folder's rows, so the tree is flat while a filter is typed. Rows
    /// that `decides` tell which folders went: an expanded folder they don't list as a folder
    /// closes and is forgotten with the folders below it, as a removed folder's column closes
    /// (0103-column-trail-from-the-root.md), and so is a remembered one, so a folder that went,
    /// or was hidden, while collapsed doesn't come back expanded. Any other rows that don't
    /// show an expanded folder (filtered, none, a failure, a first batch or cached rows) close
    /// its branch but keep it expanded, as a collapse of its parent would, so rows that tell
    /// expand it again.
    private func finishRemap(
        _ branch: TreeBranch, listing: Listing?, at stateVersion: Int, looked: Set<String>,
        found: [String: Int], folders: [(name: String, row: Int)], settles: Bool, decides: Bool,
        isStale: Bool
    ) {
        let showsFolders = listing?.filter.isEmpty ?? false
        // Rows read during a rename can miss the folder under every name, as many times as it
        // runs: rows that miss a renamed folder that is on disk under one of them, or whose
        // rename is running, which a look on disk can race, aren't taken. The rename's change
        // to the folder brings newer ones, and its end maps them again.
        let missesARunningRename =
            decides
            && branch.children.contains { child in
                child.renamesRunning > 0
                    && ([child.name] + child.pendingNames).allSatisfy { found[$0] == nil }
            }
        if isStale || missesARunningRename {
            branch.skippedVersion = stateVersion
            return
        }
        branch.skippedVersion = nil
        var children: [TreeBranch] = []
        for child in branch.children {
            if showsFolders, let row = found[child.name] {
                if !child.pendingNames.isEmpty, !child.isSettled(at: stateVersion) {
                    // Rows from before a rename or during one: a rename back lists a name it
                    // had, so the branch keeps its pending names until newer rows come.
                    child.row = row
                    children.append(child)
                } else if child.pane.location.name == child.name {
                    child.row = row
                    child.dropPendingNames()
                    children.append(child)
                } else {
                    // Renamed: its pane lists the old path, so a branch at the new one opens
                    // in its place, from the folders remembered under the new name.
                    close(child)
                }
            } else if showsFolders,
                let row = child.pendingNames.lazy.compactMap({ found[$0] }).first
            {
                // Rows from before the rename.
                child.row = row
                children.append(child)
            } else if decides {
                let location =
                    child.pane.location.name == child.name
                    ? child.pane.location : branch.pane.location.folderChild(named: child.name)
                depart(child.name, at: location, from: branch)
                close(child)
            } else {
                close(child)
            }
        }
        if decides {
            let open = Set(children.map(\.name))
            for (name, location) in expanded[branch.pane.location] ?? [:]
            where !open.contains(name) && looked.contains(name) && found[name] == nil {
                depart(name, at: location, from: branch)
            }
        }
        var made: [TreeBranch] = []
        if let listing, showsFolders {
            var shown = Set(children.map(\.name))
            let remembered = Set((expanded[branch.pane.location] ?? [:]).keys).subtracting(shown)
            var wanted = remembered.compactMap { name in found[name].map { (name, $0) } }
            if branch.expandsAll { wanted += folders.filter { !shown.contains($0.name) } }
            for (name, row) in wanted where !shown.contains(name) {
                guard let location = folder(atRow: row, of: listing, in: branch) else { continue }
                let child = makeBranch(named: name, atRow: row, at: location, in: branch)
                child.expandsAll = branch.expandsAll
                shown.insert(name)
                made.append(child)
            }
        }
        let expandsAll = branch.expandsAll
        // Only the list's own rows are ever filtered, and the root never expands all: the
        // list's filter closes every branch, and with it any Expand All still running, so
        // Expand All stops at the first filter.
        if settles { branch.expandsAll = false }
        grow(branch, by: branch.map(listing, at: stateVersion, children: children + made))
        version += 1
        // Each remap can grow `branch`, so they start once its children are in row order.
        for child in made { remap(child) }
        if expandsAll {
            for child in children where !child.expandsAll { expandAll(child) }
        }
    }

    // MARK: - Selection

    /// The pane holding the whole selection: the one pane of the tree with rows selected, or
    /// the list pane when none has. Nil while the selection spans folders. Commands act on it
    /// (`Pane.commandPane`): one that takes the selection reads every folder's part through
    /// `selectedItems(outermost:)`, and one that acts in a folder acts in the list pane's.
    public var selectionPane: Pane? {
        var found: TreeBranch?
        for branch in selecting.values where !branch.pane.selection.isEmpty {
            guard found == nil else { return nil }
            found = branch
        }
        return (found ?? root).pane
    }

    /// Whether any pane of the tree has rows selected. Reads no row, so a menu can ask it.
    public var hasSelection: Bool {
        selecting.values.contains { !$0.pane.selection.isEmpty }
    }

    /// One selected row: its pane, the rows the tree shows of that pane, its row in them and
    /// its flat row. A pane outside a tree gives its own rows, where the row is the flat row
    /// (`Pane.selectedItems(outermost:)`).
    public struct SelectedItem {
        public let pane: Pane
        public let listing: Listing
        public let row: Int
        public let flatRow: Int

        public var entry: DirectoryEntry { listing[row] }
    }

    /// The rows selected in every pane, in the order the list shows them: the one source for
    /// every command that takes the selection (0148-list-tree.md). Each entry is read from the
    /// rows the tree shows (`listing(of:)`), never from a pane's rows a queue hop newer. With
    /// `outermost`, a row inside a selected expanded folder is left out, since the folder
    /// holds it: a trash, move, copy, duplicate or compress of both would act on it twice. A
    /// binary search per level for each row, nothing per unselected row.
    public func selectedItems(outermost: Bool) -> [SelectedItem] {
        var items: [SelectedItem] = []
        // Past the rows of the last selected expanded folder, when `outermost`.
        var inside = 0
        for flat in selectedRows where !(outermost && flat < inside) {
            let item = item(atRow: flat)
            guard let branch = branches[ObjectIdentifier(item.pane)], let listing = branch.listing
            else { preconditionFailure("row \(flat) is in a pane with no rows") }
            items.append(
                SelectedItem(pane: item.pane, listing: listing, row: item.row, flatRow: flat))
            if outermost, let folder = expandedChild(atRow: item.row, of: branch) {
                inside = flat + 1 + folder.shownRows
            }
        }
        return items
    }

    /// Whether the flat row `flat` is inside an expanded folder whose row is selected, so it
    /// goes wherever the folder goes: a drag of the selection leaves it out, as
    /// `selectedItems(outermost: true)` does.
    public func isInsideSelectedFolder(_ flat: Int) -> Bool {
        guard let gone = rowsGoing(with: flat) else { return false }
        return gone.lowerBound < flat
    }

    /// The branch of `branch`'s expanded folder at its row `row`; nil when that row isn't one.
    private func expandedChild(atRow row: Int, of branch: TreeBranch) -> TreeBranch? {
        var work = 0
        let index = branch.childIndex(atOrAfter: row, work: &work)
        countWork(work)
        guard index < branch.children.count, branch.children[index].row == row else { return nil }
        return branch.children[index]
    }

    /// Whether `branch`'s row `row`, in the rows the tree shows, is selected in its pane, by
    /// the row's name, so a pane whose rows changed in the queue hop before the tree maps them
    /// answers for the same entry.
    private func isSelected(row: Int, of branch: TreeBranch) -> Bool {
        let pane = branch.pane
        guard selecting[ObjectIdentifier(pane)] === branch, let mapped = branch.listing else {
            return false
        }
        countWork(1)
        return pane.selection.contains(ExactName(mapped[row].name))
    }

    /// The flat rows that go with the flat row `flat` when the selection goes: nil when it
    /// stays, else the rows of the outermost selected row at or above it, from that row through
    /// the rows of its folder when it is an expanded one. A step per level above it.
    private func rowsGoing(with flat: Int) -> Range<Int>? {
        let item = item(atRow: flat)
        guard let branch = branches[ObjectIdentifier(item.pane)] else { return nil }
        var going: Range<Int>?
        if isSelected(row: item.row, of: branch) {
            let shown = expandedChild(atRow: item.row, of: branch)?.shownRows ?? 0
            going = flat..<(flat + 1 + shown)
        }
        var node = branch
        while let parent = node.parent {
            if isSelected(row: node.row, of: parent),
                let folder = flatRow(of: parent.pane, row: node.row)
            {
                going = folder..<(folder + 1 + node.shownRows)
            }
            node = parent
        }
        return going
    }

    /// `pane`, one of the tree's, took a selection made in its rows alone: a click, Go to Item,
    /// type-to-select, a command selecting what it made, or a step of Undo Selection. The other
    /// panes' selections go, so the selection is that pane's.
    func paneDidSelect(_ pane: Pane) {
        guard !isSelecting, let branch = branches[ObjectIdentifier(pane)] else { return }
        choices += 1
        isSelecting = true
        defer { isSelecting = false }
        for other in selecting.values where other !== branch {
            other.pane.set(Selection(), recordingAs: nil)
        }
        selecting = [ObjectIdentifier(pane): branch]
        cursorBranch = branch
        anchorBranch = branch
    }

    /// Moves the cursor `delta` flat rows, stopping at the first and last, as
    /// `Selection.moved(by:in:extending:)` moves it in one folder's rows. With no cursor, a move
    /// down starts at the first row and a move up at the last; a cursor the rows don't show yet
    /// moves nothing. `source` says how the change joins the selection history.
    func moveSelection(
        by delta: Int, extending: Bool, byKey: Bool, as source: SelectionHistory.Source?
    ) {
        guard count > 0 else { return }
        guard let cursor = cursorBranch.pane.selection.cursor else {
            return move(
                toRow: delta > 0 ? 0 : count - 1, from: nil, extending: extending, byKey,
                as: source)
        }
        guard let current = flatRow(of: cursorBranch, named: cursor) else { return }
        move(
            toRow: min(max(current + delta, 0), count - 1), from: current, extending: extending,
            byKey, as: source)
    }

    /// Selects the first flat row alone, as Home does.
    func selectFirstRow(byKey: Bool, as source: SelectionHistory.Source?) {
        guard count > 0 else { return }
        move(toRow: 0, from: nil, extending: false, byKey, as: source)
    }

    /// Selects the last flat row alone, as End does.
    func selectLastRow(byKey: Bool) {
        guard count > 0 else { return }
        move(toRow: count - 1, from: nil, extending: false, byKey, as: .once)
    }

    /// Selects every row the tree shows, in every pane, keeping each pane's cursor and anchor.
    /// Rows a pane lists that the tree hasn't mapped yet aren't taken in, as Select All never
    /// takes in an entry that wasn't shown (`Selection.Members.allExcept`).
    func selectAll() {
        choose(by: .once) {
            choices += 1
            isSelecting = true
            defer { isSelecting = false }
            for branch in branches.values {
                let pane = branch.pane
                guard let mapped = branch.listing, let listing = pane.state.listing else {
                    continue
                }
                let all = pane.onMain {
                    branch.mappedVersion == pane.stateVersion
                        ? pane.selection.all(in: listing)
                        : pane.selection.all(in: mapped).resolved(
                            in: listing, after: .loaded(complete: false))
                }
                pane.set(all, recordingAs: nil)
                selecting[ObjectIdentifier(pane)] = branch
            }
        }
    }

    /// The flat row of the cursor; nil with no cursor, or one the rows don't show yet.
    public var cursorRow: Int? {
        guard let cursor = cursorBranch.pane.selection.cursor else { return nil }
        return flatRow(of: cursorBranch, named: cursor)
    }

    /// The pane whose `Selection` holds the cursor.
    public var cursorPane: Pane { cursorBranch.pane }
    /// The pane whose `Selection` holds the anchor.
    var anchorPane: Pane { anchorBranch.pane }

    /// The flat rows selected in every pane, for the list to highlight. Each pane's selected rows
    /// map a run at a time, a run ending at each expanded folder's row, so Select All costs a
    /// step per run and nothing per row. A pane whose rows changed since the tree mapped them,
    /// a queue hop ago, shows the rows it had selected in the rows the tree shows when its
    /// selection hasn't changed since and selects as many rows in its new rows, as after a
    /// sort; otherwise it finds its selected rows by name in them, work per selected row.
    public var selectedRows: IndexSet {
        var flat = IndexSet()
        for branch in selecting.values {
            let pane = branch.pane
            guard !pane.selection.isEmpty, let mapped = branch.listing,
                let listing = pane.state.listing
            else { continue }
            var rows = pane.selection.rows(in: listing)
            if branch.mappedVersion == pane.stateVersion {
                branch.mappedSelection = (branch.mappedVersion, pane.selectionVersion, rows)
            } else if let kept = branch.mappedSelection, kept.mappedVersion == branch.mappedVersion,
                kept.selectionVersion == pane.selectionVersion, kept.rows.count == rows.count
            {
                // A sort keeps the entries and the selection's names, so their rows in the rows
                // shown are the ones kept; finding 100,000 of them by name takes about 300 ms.
                rows = kept.rows
            } else {
                var found = IndexSet()
                for row in rows where row < listing.count {
                    countWork(1)
                    if let shown = mapped.row(named: listing[row].name) { found.insert(shown) }
                }
                rows = found
            }
            flat.formUnion(flatRows(rows, of: branch))
        }
        return flat
    }

    /// How many rows are selected in every pane, for the status bar: the rows
    /// `selectedItems(outermost: false)` gives, counted without reading them. Nil while a
    /// pane's selection is provisional, which knows only the rows near its cursor.
    public var selectedCount: Int? {
        guard !selecting.values.contains(where: { $0.pane.selection.isProvisional }) else {
            return nil
        }
        return selectedRows.count
    }

    /// The panes of the expanded folders, the list pane's left out, so the view can start each
    /// one's folder monitor.
    public var branchPanes: [Pane] {
        branches.values.compactMap { $0 === root ? nil : $0.pane }
    }

    /// `rows` of `branch`'s rows as the tree maps them, as flat rows: a run of them at a time,
    /// each run ending at the row of an expanded folder, whose rows come next.
    private func flatRows(_ rows: IndexSet, of branch: TreeBranch) -> IndexSet {
        var flat = IndexSet()
        var work = 0
        defer { countWork(work) }
        for range in rows.rangeView {
            var start = range.lowerBound
            var index = branch.childIndex(atOrAfter: start, work: &work)
            while start < range.upperBound {
                let end =
                    index < branch.children.count
                    ? min(branch.children[index].row + 1, range.upperBound) : range.upperBound
                guard let first = flatRow(of: branch.pane, row: start) else { break }
                flat.insert(integersIn: first..<(first + end - start))
                start = end
                index += 1
            }
        }
        return flat
    }

    /// Takes the flat rows a click, Shift-click, Cmd-click or drag in the list selected: each
    /// pane takes its part, found by name when its rows changed since the tree mapped them.
    /// `cursorRow` is the row clicked, which takes the cursor. With `keepsAnchor`, as for a
    /// Shift-click, the anchor stays where it was while the rows show it; otherwise it goes on
    /// the cursor. Rows of one pane are that pane's own choice (`Pane.select(rows:)`), which
    /// empties the others; rows of several leave the panes without any empty. Work per run of
    /// rows between expanded folders, and nothing per row unless a pane's rows changed. The
    /// tree's selection before it is a step of the selection history made by `source`.
    public func select(
        rows flat: IndexSet, cursorRow: Int?, keepsAnchor: Bool,
        as source: SelectionHistory.Source
    ) {
        choose(by: source) {
            take(rows: flat, cursorRow: cursorRow, keepsAnchor: keepsAnchor, as: source)
        }
    }

    /// `select(rows:cursorRow:keepsAnchor:as:)`'s change.
    private func take(
        rows flat: IndexSet, cursorRow: Int?, keepsAnchor: Bool,
        as source: SelectionHistory.Source
    ) {
        var parts: [ObjectIdentifier: (branch: TreeBranch, rows: IndexSet)] = [:]
        for range in flat.rangeView where range.lowerBound < count {
            var start = range.lowerBound
            let upper = min(range.upperBound, count)
            while start < upper {
                let item = item(atRow: start)
                let id = ObjectIdentifier(item.pane)
                guard let branch = branches[id], let listing = branch.listing else {
                    preconditionFailure("row \(start) is in a pane with no rows")
                }
                // The branch's own rows run on to its next expanded folder's row, or its last.
                var work = 0
                let index = branch.childIndex(atOrAfter: item.row, work: &work)
                countWork(work)
                let last =
                    index < branch.children.count ? branch.children[index].row : listing.count - 1
                let length = min(last - item.row + 1, upper - start)
                parts[id, default: (branch, [])].rows.insert(
                    integersIn: item.row..<(item.row + length))
                start += length
            }
        }
        var cursorAt = root
        var cursorName: ExactName?
        if let cursorRow, cursorRow >= 0, cursorRow < count {
            let (branch, name) = entry(atRow: cursorRow)
            cursorAt = branch
            cursorName = name
        }
        var (anchorAt, anchorName) = (cursorAt, cursorName)
        if keepsAnchor, let anchor = anchorBranch.pane.selection.anchor,
            flatRow(of: anchorBranch, named: anchor) != nil
        {
            (anchorAt, anchorName) = (anchorBranch, anchor)
        }
        if anchorAt === cursorAt, parts.keys.allSatisfy({ $0 == ObjectIdentifier(cursorAt.pane) }) {
            let pane = cursorAt.pane
            guard let listing = pane.state.listing else { return }
            let rows = paneRows(parts.values.first?.rows ?? [], of: cursorAt, in: listing)
            return pane.select(rows: rows, cursor: cursorName, anchor: anchorName, as: source)
        }
        choices += 1
        isSelecting = true
        defer { isSelecting = false }
        // The cursor's and the anchor's panes take them with no row selected, as a Cmd-click
        // that deselects the row clicked leaves it.
        for branch in [cursorAt, anchorAt] where parts[ObjectIdentifier(branch.pane)] == nil {
            parts[ObjectIdentifier(branch.pane)] = (branch, [])
        }
        for (id, other) in selecting where parts[id] == nil {
            other.pane.set(Selection(), recordingAs: nil)
        }
        // Taken before the panes change, so what each change reports, such as Quick Look's
        // items, reads the panes and the cursor this selection has.
        selecting = parts.mapValues(\.branch)
        cursorBranch = cursorAt
        anchorBranch = anchorAt
        for (_, part) in parts {
            let pane = part.branch.pane
            guard let listing = pane.state.listing else { continue }
            pane.set(
                Selection(
                    rows: paneRows(part.rows, of: part.branch, in: listing), in: listing,
                    cursor: part.branch === cursorAt ? cursorName : nil,
                    anchor: part.branch === anchorAt ? anchorName : nil), recordingAs: nil)
        }
    }

    /// Expands the folders selected in every pane, as → does in list view; with `all`, every
    /// folder below each of them too, as Option-→ does.
    func expandSelectedFolders(all: Bool) {
        for (pane, name) in selectedFolders() {
            expand(name, in: pane, all: all)
        }
    }

    /// Collapses the folders selected in every pane, as ← does in list view; with `all`,
    /// forgetting the folders expanded below each of them, as Option-← does. With no expanded
    /// folder selected, each selected row inside an expanded folder collapses that folder
    /// instead, whose row is selected with the cursor on the first such row, as Finder's ←
    /// does; so each press collapses one level.
    func collapseSelectedFolders(all: Bool) {
        let folders = selectedFolders()
        let anyExpanded = folders.contains { pane, name in
            branches[ObjectIdentifier(pane)].map { child(named: name, of: $0) != nil } ?? false
        }
        guard !anyExpanded else {
            for (pane, name) in folders { collapse(name, in: pane, all: all) }
            return
        }
        // Collapse All on a collapsed folder still forgets what was expanded below it.
        if all {
            for (pane, name) in folders { collapse(name, in: pane, all: true) }
        }
        let holders = selecting.values.filter { $0 !== root && !$0.pane.selection.isEmpty }
            .compactMap { branch in branch.parent.map { (branch.depth, $0.pane, branch.name) } }
        guard !holders.isEmpty else { return }
        // The deepest first, so a holder inside another closes before it, and isn't selected.
        for (_, pane, name) in holders.sorted(by: { $0.0 > $1.0 }) {
            collapse(name, in: pane, all: all)
        }
        let rows = IndexSet(
            holders.compactMap { _, pane, name in
                branches[ObjectIdentifier(pane)]?.listing?.row(named: name).flatMap {
                    flatRow(of: pane, row: $0)
                }
            })
        guard let first = rows.first else { return }
        select(
            rows: selectedRows.union(rows), cursorRow: first, keepsAnchor: false, as: .once)
    }

    /// The folder rows selected in every pane, each with its pane, taken before any changes:
    /// an expand or collapse changes which panes there are.
    private func selectedFolders() -> [(Pane, String)] {
        selecting.values.flatMap { branch in
            branch.pane.selectedEntries.filter { $0.type == .directory }.map {
                (branch.pane, $0.name)
            }
        }
    }

    /// The first row in display order, down every expanded folder, of which `matches` holds,
    /// for type-to-select. Work per row walked.
    func firstItem(where matches: (Listing, Int) -> Bool) -> Item? {
        func walk(_ branch: TreeBranch) -> Item? {
            guard let listing = branch.listing else { return nil }
            var next = 0
            for row in 0..<listing.count {
                if matches(listing, row) {
                    return Item(pane: branch.pane, row: row, depth: branch.depth)
                }
                guard next < branch.children.count, branch.children[next].row == row else {
                    continue
                }
                if let found = walk(branch.children[next]) { return found }
                next += 1
            }
            return nil
        }
        return walk(root)
    }

    /// The flat row of the entry `name` in `branch`'s rows; nil when they don't list it.
    private func flatRow(of branch: TreeBranch, named name: ExactName) -> Int? {
        countWork(1)
        guard let row = branch.listing?.row(named: name.name) else { return nil }
        return flatRow(of: branch.pane, row: row)
    }

    /// Moves the cursor from the flat row `current` to `target`. A plain move selects that row
    /// alone and puts the anchor there. An extending move keeps the anchor and changes the
    /// range from it to the cursor, keeping the rows selected outside it, as
    /// `Selection.moved(toRow:in:extending:)` does in one folder; with no anchor in the rows,
    /// the old cursor's row, or the new one, becomes it. It looks up each flat row that
    /// changes, and changes only the panes those rows are in, so a move costs the rows that
    /// change. The tree's selection before it is a step of the selection history made by
    /// `source`.
    private func move(
        toRow target: Int, from current: Int?, extending: Bool, _ byKey: Bool,
        as source: SelectionHistory.Source?
    ) {
        choose(by: source) {
            moveCursor(toRow: target, from: current, extending: extending, byKey)
        }
    }

    /// `move(toRow:from:extending:_:as:)`'s change.
    private func moveCursor(toRow target: Int, from current: Int?, extending: Bool, _ byKey: Bool) {
        choices += 1
        isSelecting = true
        defer { isSelecting = false }
        let (targetBranch, name) = entry(atRow: target)
        guard extending else {
            for other in selecting.values where other !== targetBranch {
                other.pane.set(Selection(), recordingAs: nil)
            }
            let pane = targetBranch.pane
            selecting = [ObjectIdentifier(pane): targetBranch]
            cursorBranch = targetBranch
            anchorBranch = targetBranch
            pane.set(
                pane.onMain {
                    Selection([name], cursor: name).resolved(
                        in: pane.state.listing, after: .sameEntries)
                }, recordingAs: nil, byKey: byKey)
            return
        }
        let anchorFlat =
            anchorBranch.pane.selection.anchor.flatMap { flatRow(of: anchorBranch, named: $0) }
            ?? current ?? target
        let (anchorAt, anchorName) = entry(atRow: anchorFlat)
        let old = current.map { IndexSet(integersIn: min(anchorFlat, $0)...max(anchorFlat, $0)) }
        let new = IndexSet(integersIn: min(anchorFlat, target)...max(anchorFlat, target))
        // The rows that change, in each branch's rows as the tree maps them.
        var changes:
            [ObjectIdentifier: (branch: TreeBranch, selected: IndexSet, deselected: IndexSet)] =
                [:]
        for branch in [targetBranch, anchorAt] {
            changes[ObjectIdentifier(branch.pane)] = (branch, [], [])
        }
        for (rows, selects) in [
            (new.subtracting(old ?? []), true), (old?.subtracting(new) ?? [], false),
        ] {
            for flat in rows {
                let item = item(atRow: flat)
                let id = ObjectIdentifier(item.pane)
                guard let branch = branches[id] else {
                    preconditionFailure("row \(flat) is in a pane that isn't the tree's")
                }
                var change = changes[id] ?? (branch, [], [])
                if selects {
                    change.selected.insert(item.row)
                } else {
                    change.deselected.insert(item.row)
                }
                changes[id] = change
            }
        }
        // Taken before the panes change, as `select(rows:cursorRow:keepsAnchor:as:)` takes them.
        for (id, change) in changes { selecting[id] = change.branch }
        cursorBranch = targetBranch
        anchorBranch = anchorAt
        for (_, change) in changes {
            let pane = change.branch.pane
            guard let listing = pane.state.listing else { continue }
            let cursor = change.branch === targetBranch ? name : pane.selection.cursor
            let anchor = change.branch === anchorAt ? anchorName : pane.selection.anchor
            let selected = paneRows(change.selected, of: change.branch, in: listing)
            let deselected = paneRows(change.deselected, of: change.branch, in: listing)
            pane.set(
                pane.onMain {
                    pane.selection.changed(
                        selecting: selected, deselecting: deselected, in: listing,
                        cursor: cursor, anchor: anchor)
                }, recordingAs: nil, byKey: byKey)
        }
    }

    /// The branch and entry name of the flat row `flat`.
    private func entry(atRow flat: Int) -> (TreeBranch, ExactName) {
        let item = item(atRow: flat)
        guard let branch = branches[ObjectIdentifier(item.pane)], let listing = branch.listing
        else { preconditionFailure("row \(flat) is in a pane with no rows") }
        return (branch, ExactName(listing[item.row].name))
    }

    /// `rows` of `branch`'s rows as the tree maps them, in `listing`, its pane's rows now. They
    /// are the same rows unless the pane's rows changed since the tree mapped them, a queue hop
    /// ago; then each is found by name, a lookup per row that changes.
    private func paneRows(_ rows: IndexSet, of branch: TreeBranch, in listing: Listing)
        -> IndexSet
    {
        guard branch.mappedVersion != branch.pane.stateVersion, let mapped = branch.listing else {
            return rows
        }
        var found = IndexSet()
        for row in rows {
            countWork(1)
            if let shown = listing.row(named: mapped[row].name) { found.insert(shown) }
        }
        return found
    }

    /// The part of the selection in `branch`'s rows and the rows below goes with them, as
    /// Finder deselects the rows a collapse hides. A cursor or anchor in them moves to the
    /// branch's folder row, unselected, so the next move starts from there, as Finder's
    /// collapse doesn't select the folder. The pane is closing in the middle of a change that
    /// reports itself, so the folder's pane takes it without a report of its own.
    private func dropSelection(in branch: TreeBranch) {
        var closing: Set<ObjectIdentifier> = []
        var waiting = [branch]
        while let next = waiting.popLast() {
            closing.insert(ObjectIdentifier(next.pane))
            waiting += next.children
        }
        for id in closing { selecting[id] = nil }
        guard let parent = branch.parent else { return }
        let movesCursor = closing.contains(ObjectIdentifier(cursorBranch.pane))
        let movesAnchor = closing.contains(ObjectIdentifier(anchorBranch.pane))
        guard movesCursor || movesAnchor else { return }
        let pane = parent.pane
        let folder: ExactName? =
            pane.state.listing?.row(named: branch.name) == nil ? nil : ExactName(branch.name)
        pane.placeCursor(
            movesCursor ? folder : pane.selection.cursor,
            anchor: movesAnchor ? folder : pane.selection.anchor)
        if movesCursor { cursorBranch = parent }
        if movesAnchor { anchorBranch = parent }
        selecting[ObjectIdentifier(pane)] = parent
    }

    // MARK: - Selection undo

    /// The tree's selection as a step of the selection history keeps it, for the tab's pane
    /// `id`: the list pane's folder and part, and each expanded folder's part by folder, with
    /// the cursor and anchor only in the parts of the panes the tree says hold them
    /// (0077-selection-history.md). A step per pane with part of the selection.
    func position(in id: PaneID) -> SelectionHistory.Position {
        var nested: [Location: Selection] = [:]
        for branch in selecting.values where branch !== root {
            let part = part(of: branch)
            guard !part.isEmpty || part.cursor != nil || part.anchor != nil else { continue }
            nested[branch.pane.location] = part
        }
        return SelectionHistory.Position(
            pane: id, folder: owner.location,
            selection: selecting[ObjectIdentifier(owner)] == nil ? Selection() : part(of: root),
            nested: nested)
    }

    /// `branch`'s pane's selection, with the cursor and anchor kept only when the tree says
    /// they are this pane's: a pane an extending move left keeps a cursor of its own that
    /// counts for nothing.
    private func part(of branch: TreeBranch) -> Selection {
        let selection = branch.pane.selection
        return selection.placing(
            cursor: branch === cursorBranch ? selection.cursor : nil,
            anchor: branch === anchorBranch ? selection.anchor : nil)
    }

    /// What tells whether a choice changed the selection.
    private struct SelectionMark: Equatable {
        let changes: Int
        let cursor: ObjectIdentifier
        let anchor: ObjectIdentifier
    }

    /// Runs `change`, a choice of the selection in the tree's rows made by `source`, and keeps
    /// the tree's selection before it as a step of the tab's selection history when it changed
    /// any pane's selection, the cursor's pane or the anchor's; nil records nothing, as for a
    /// step the history restores. The changes `change` makes pass no source, so they record
    /// nothing of their own.
    func choose(by source: SelectionHistory.Source?, _ change: () -> Void) {
        guard let source, let tab = owner.tab else { return change() }
        let before = position(in: tab.id(of: owner))
        let mark = selectionMark
        change()
        if selectionMark != mark { tab.record(before, by: source) }
    }

    /// The count of pane selection changes, and the cursor's and anchor's panes.
    private var selectionMark: SelectionMark {
        SelectionMark(
            changes: selectionChanges, cursor: ObjectIdentifier(cursorBranch),
            anchor: ObjectIdentifier(anchorBranch))
    }

    /// One of the tree's panes took a selection other than the one it had.
    func paneDidChangeSelection() {
        selectionChanges += 1
    }

    /// What restores a step in the tree: each open folder's part, resolved against its rows,
    /// and the branches whose panes take the cursor and the anchor.
    struct Restore {
        fileprivate let parts: [ObjectIdentifier: (branch: TreeBranch, selection: Selection)]
        fileprivate let cursor: TreeBranch
        fileprivate let anchor: TreeBranch
    }

    /// `step`, a position of this tree's list pane, resolved against the rows shown, or nil when
    /// it would change nothing: unless it is `movingKeys` to this pane, when it would select
    /// nothing listed and has no listed cursor, or would select what is selected now. A part
    /// whose folder isn't open, collapsed since or no longer listed, is left out, and a cursor
    /// or anchor in it goes with it, as a cursor goes with its entry in one folder. Work per
    /// entry of the step, on the main thread, as `Pane.restorable`.
    func restorable(_ step: SelectionHistory.Position, movingKeys: Bool) -> Restore? {
        var open: [Location: TreeBranch] = [:]
        for branch in branches.values { open[branch.pane.location] = branch }
        var parts: [ObjectIdentifier: (branch: TreeBranch, selection: Selection)] = [:]
        var cursor = root
        var anchor = root
        for (folder, part) in [(owner.location, step.selection)] + Array(step.nested) {
            guard let branch = open[folder],
                let resolved = branch.pane.restorable(part, movingKeys: true)
            else { continue }
            parts[ObjectIdentifier(branch.pane)] = (branch, resolved)
            if resolved.cursor != nil { cursor = branch }
            if resolved.anchor != nil { anchor = branch }
        }
        let restore = Restore(parts: parts, cursor: cursor, anchor: anchor)
        if movingKeys { return restore }
        let cursorIsListed = parts[ObjectIdentifier(cursor.pane)].map { part in
            guard let name = part.selection.cursor else { return false }
            return cursor.pane.state.listing.map { $0.row(named: name.name) != nil } ?? true
        }
        guard parts.values.contains(where: { !$0.selection.isEmpty }) || cursorIsListed == true,
            !selects(restore)
        else { return nil }
        return restore
    }

    /// Whether the tree selects just what `restore` would: each pane's part, the cursor and
    /// the anchor where they are.
    private func selects(_ restore: Restore) -> Bool {
        Set(restore.parts.keys).union(selecting.keys).allSatisfy { id in
            let now = selecting[id].map(part(of:)) ?? Selection()
            return now == restore.parts[id]?.selection ?? Selection()
        }
    }

    /// Selects what `restore` restores, for Undo or Redo Selection, recording nothing: each
    /// pane takes its part, the others none.
    func restore(_ restore: Restore) {
        choices += 1
        isSelecting = true
        defer { isSelecting = false }
        for (id, other) in selecting where restore.parts[id] == nil {
            other.pane.set(Selection(), recordingAs: nil)
        }
        // Taken before the panes change, as `select(rows:cursorRow:keepsAnchor:as:)` takes them.
        selecting = restore.parts.mapValues(\.branch)
        cursorBranch = restore.cursor
        anchorBranch = restore.anchor
        for (_, part) in restore.parts {
            part.branch.pane.set(part.selection, recordingAs: nil)
        }
    }

    // MARK: - The cursor after a trash

    /// An entry of a branch's rows, by name; the branch is gone once it closes.
    private struct TreeEntry {
        weak var branch: TreeBranch?
        let name: ExactName
    }

    /// Notes where the cursor goes once the selection, about to be trashed, leaves the rows, as
    /// `Pane.moveCursorPastSelectionOnceGone` does in one folder, over flat rows: to the first
    /// row after the cursor's run of selected rows that stays, or the last before it that stays
    /// when none after does. A row inside a selected expanded folder goes with it, the cursor's
    /// own included, unselected or not, so the cursor goes on as from the folder's row. Returns
    /// the trash's number, for `trashDidFinish`.
    func moveCursorPastSelectionOnceGone() -> Int {
        trashCount += 1
        cursorAfterTrash = nil
        guard let cursor = cursorBranch.pane.selection.cursor,
            let cursorFlat = flatRow(of: cursorBranch, named: cursor),
            let run = rowsGoing(with: cursorFlat)
        else { return trashCount }
        var after = run.upperBound
        while after < count, let going = rowsGoing(with: after) { after = going.upperBound }
        var before = run.lowerBound - 1
        while before >= 0, let going = rowsGoing(with: before) { before = going.lowerBound - 1 }
        let next = [after < count ? after : nil, before >= 0 ? before : nil].compactMap {
            $0.map { flat in
                let (branch, name) = entry(atRow: flat)
                return TreeEntry(branch: branch, name: name)
            }
        }
        cursorAfterTrash = (
            trashCount, choices, TreeEntry(branch: cursorBranch, name: cursor),
            cursorBranch.pane.location.folderChild(named: cursor.name).folderPath, next
        )
        return trashCount
    }

    /// Trash `trash` ended as `state` says, as `Pane.trashDidFinish` takes it: unless it
    /// trashed or deleted the cursor's entry, or a folder holding it, the cursor moves nowhere.
    func trashDidFinish(_ trash: Int, _ state: OperationState) {
        guard let pending = cursorAfterTrash, pending.trash == trash else { return }
        let removedCursor = state.record.changes.contains { change in
            switch change {
            case .trashed(let path, _), .deleted(let path):
                isPath(pending.cursorPath, atOrUnder: path)
            case .created, .moved, .replaced, .putBack, .uncreated, .tagged: false
            }
        }
        if state.phase != .done || !removedCursor {
            cursorAfterTrash = nil
        }
    }

    /// Moves the cursor as `moveCursorPastSelectionOnceGone` noted, once the rows no longer
    /// list the trashed cursor's entry, or its folder has closed, and nothing is left selected.
    /// A selection made since the trash keeps the cursor where it was put.
    private func selectNextIfTrashLanded() {
        guard let pending = cursorAfterTrash else { return }
        guard pending.choices == choices else {
            cursorAfterTrash = nil
            return
        }
        if let branch = pending.cursor.branch, branches[ObjectIdentifier(branch.pane)] === branch,
            branch.pane.state.listing?.row(named: pending.cursor.name.name) != nil
        {
            return
        }
        guard !hasSelection else { return }
        cursorAfterTrash = nil
        for entry in pending.next {
            guard let branch = entry.branch, branches[ObjectIdentifier(branch.pane)] === branch,
                branch.pane.state.listing?.row(named: entry.name.name) != nil
            else { continue }
            return branch.pane.select(Selection([entry.name], cursor: entry.name))
        }
    }

    // MARK: - The list pane's settings

    /// The list pane's sort changed: every branch sorts the same way.
    func setSort(_ column: SortColumn, ascending: Bool) {
        for branch in branches.values where branch !== root {
            branch.pane.setSort(column, ascending: ascending)
        }
    }

    /// The list pane moved in or out of the selected tab: its branches' loads follow it.
    func ownerVisibilityDidChange() {
        for branch in branches.values where branch !== root {
            branch.pane.isVisible = owner.isVisible
        }
    }

    /// The volume holding `pane`'s folder, one of the tree's branches, is gone: the branch
    /// closes and is forgotten with the folders below it.
    func volumeDidUnmount(under pane: Pane) {
        guard let branch = branches[ObjectIdentifier(pane)], let parent = branch.parent else {
            return
        }
        expanded[parent.pane.location]?[branch.name] = nil
        forget(under: pane.location)
        close(branch)
        grow(parent, by: -parent.remove(branch))
        version += 1
        owner.reportChange()
    }

    /// Closes every branch and forgets every expanded folder, as the list pane navigates or
    /// leaves the list.
    func close() {
        // The root is depth 0, so this closes no pane of the list's own.
        close(root)
        branches = [:]
        expanded = [:]
    }
}
