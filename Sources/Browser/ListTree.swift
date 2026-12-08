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
    }

    /// The rows the tree shows: the list's and every expanded folder's.
    public var count: Int { root.shownRows }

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
    /// close, so their loads and monitors stop. The folders expanded below it are kept for the
    /// next expand, unless `all` forgets them (Collapse All). Does nothing for a folder that
    /// isn't expanded, unless `all` has folders below it to forget.
    func collapse(_ name: String, in pane: Pane, all: Bool) {
        guard let parent = branches[ObjectIdentifier(pane)] else { return }
        guard let child = child(named: name, of: parent) else {
            // Collapse All on a collapsed folder still forgets what was expanded below it.
            guard all, let location = folderLocation(named: name, in: parent) else { return }
            expanded[parent.pane.location]?[name] = nil
            forget(under: location)
            return
        }
        // A folder collapsed by hand isn't expanded again as its parent's rows land.
        parent.expandsAll = false
        expanded[parent.pane.location]?[name] = nil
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
        let pane = Pane(branchAt: location, of: owner)
        pane.isVisible = owner.isVisible
        pane.containingTree = self
        let branch = TreeBranch(pane: pane, parent: parent, name: name, row: row)
        pane.onChange = { [weak self, weak branch] in
            guard let self, let branch else { return }
            self.branchDidChange(branch)
        }
        branches[ObjectIdentifier(pane)] = branch
        expanded[parent.pane.location, default: [:]][name] = location
        return branch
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

    /// Closes `branch` and every branch below it, and forgets their panes.
    private func close(_ branch: TreeBranch) {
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

    // MARK: - Following the panes

    /// The list pane reports a change: its rows are mapped again when they changed.
    func ownerDidChange() {
        remapIfStale(root)
    }

    /// A branch's pane changed: its rows are mapped again when they changed, and the list pane
    /// reports the change.
    private func branchDidChange(_ branch: TreeBranch) {
        guard branches[ObjectIdentifier(branch.pane)] === branch else { return }
        remapIfStale(branch)
        owner.reportChange()
    }

    private func remapIfStale(_ branch: TreeBranch) {
        guard branch.mappedVersion != branch.pane.stateVersion else { return }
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
        let open = branch.children.map(\.name)
        let remembered = Set((expanded[branch.pane.location] ?? [:]).keys).subtracting(open)
        let names = open + remembered
        let scans = branch.expandsAll
        let settles = Self.settlesExpandAll(state)
        let decides = Self.decides(state, at: branch.pane.location)
        guard let listing = state.listing, listing.filter.isEmpty, !names.isEmpty || scans else {
            finishRemap(
                branch, listing: state.listing, at: version, found: [:], folders: [],
                settles: settles, decides: decides)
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
                        branch, listing: listing, at: version, found: found, folders: folders,
                        settles: settles, decides: decides)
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
    /// listing, or a server's rows, which are its shares as the mount table has them
    /// (docs/decisions/0115-server-shares.md). A filter hides rows that are still there, and
    /// no rows, a failure, a first batch or cached rows can't tell.
    private static func decides(_ state: ListingState, at location: Location) -> Bool {
        guard let listing = state.listing, listing.filter.isEmpty else { return false }
        return state.showsCompleteListing || !location.isFolder
    }

    /// Takes `listing` as `branch`'s rows at `version`, with `found` the rows of the folders
    /// expanded or remembered in it and `folders` its folder rows while it expands all.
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
        _ branch: TreeBranch, listing: Listing?, at stateVersion: Int, found: [String: Int],
        folders: [(name: String, row: Int)], settles: Bool, decides: Bool
    ) {
        let showsFolders = listing?.filter.isEmpty ?? false
        var children: [TreeBranch] = []
        for child in branch.children {
            if showsFolders, let row = found[child.name] {
                child.row = row
                children.append(child)
            } else if decides {
                expanded[branch.pane.location]?[child.name] = nil
                forget(under: child.pane.location)
                close(child)
            } else {
                close(child)
            }
        }
        if decides {
            let open = Set(children.map(\.name))
            for (name, location) in expanded[branch.pane.location] ?? [:]
            where !open.contains(name) && found[name] == nil {
                expanded[branch.pane.location]?[name] = nil
                forget(under: location)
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
        // Filtered rows expand nothing yet; the rows the filter clears to do.
        if settles, listing?.filter.isEmpty ?? true { branch.expandsAll = false }
        grow(branch, by: branch.map(listing, at: stateVersion, children: children + made))
        version += 1
        // Each remap can grow `branch`, so they start once its children are in row order.
        for child in made { remap(child) }
        if expandsAll {
            for child in children where !child.expandsAll { expandAll(child) }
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
