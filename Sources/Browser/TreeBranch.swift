import Foundation

/// One level of a `ListTree`: a folder's pane and the rows the tree shows of it, with the
/// folders expanded under them. The tree's root is the list pane itself; every other branch is
/// an expanded folder row, whose pane, made by `Pane(branchAt:of:)`, lists, patches, sorts and is
/// watched exactly as a list pane is, as a column's is (0041-column-model.md,
/// 0148-list-tree.md).
@MainActor
public final class TreeBranch {
    /// The branch's pane. The root's is the list pane, which holds the tree, so the root holds
    /// it unowned (`unownedPane`); every other branch owns its pane (`ownedPane`).
    public var pane: Pane { ownedPane ?? unownedPane }
    private let ownedPane: Pane?
    private unowned let unownedPane: Pane
    /// The branch whose rows hold this one's folder row; nil for the root.
    private(set) weak var parent: TreeBranch?
    /// The name of this branch's folder row in its parent's rows; empty for the root. A rename
    /// about to run gives it the new name (`ListTree.willRename(_:to:)`).
    private(set) var name: String
    /// The names this branch's folder had before renames not yet shown by its parent's rows,
    /// oldest first: rows that list one of them, from before a rename, still show this
    /// branch. Empty once rows from after its renames list `name`.
    private(set) var pendingNames: [String] = []
    /// The renames announced for this branch's folder that haven't ended.
    private(set) var renamesRunning = 0
    /// Whether one of the renames since `pendingNames` was last empty was made.
    private var madeRename = false
    /// The parent pane's `stateVersion` at the last rename announced: rows of that version or
    /// older are from before it, and may list `name` as a name it had before, as a rename
    /// back does.
    private(set) var announcedVersion = 0
    /// The depth of this branch's rows: 0 for the root's, one more per level below.
    public let depth: Int
    /// This branch's folder row in its parent's `listing`.
    var row = -1
    /// The rows the tree shows of `pane`: its listing when the tree last mapped it, so the row
    /// map always agrees with the rows it maps. Nil while the pane has no rows: loading, denied
    /// or failed.
    private(set) var listing: Listing?
    /// `pane.stateVersion` when `listing` was taken.
    private(set) var mappedVersion: Int
    /// The pane's selected rows in `listing`, read while `listing` was the pane's own: at
    /// `mappedVersion` and the pane's `selectionVersion` then (`ListTree.selectedRows`).
    var mappedSelection: (mappedVersion: Int, selectionVersion: Int, rows: IndexSet)?
    /// The pane's `monitorGeneration` when the tree last handed it out to be watched
    /// (`ListTree.takePanesToWatch()`).
    var watchedGeneration: Int
    /// The expanded folders in `listing`, in row order.
    private(set) var children: [TreeBranch] = []
    /// `totals[i]` is the rows the first `i` children show beneath their folder rows, so a flat
    /// row's place among them is a binary search; one more element than `children`.
    private(set) var totals: [Int] = [0]
    /// Whether every folder row this branch's rows bring is expanded too, until they show the
    /// whole folder (`ListTree.expandAll(_:in:)`).
    var expandsAll = false
    /// The pane's `stateVersion` whose rows the tree didn't take, as they missed a renamed
    /// folder that is on disk (`ListTree.finishRemap`); nil when it took the last ones.
    var skippedVersion: Int?
    /// A remap of this branch's rows is running off the main thread.
    var remapIsRunning = false
    /// Something asked for a remap while one ran, so another runs once it lands.
    var remapIsWanted = false
    /// Goes up each time `children` changes other than by a remap landing, or one of them is
    /// renamed, so a remap that started from other children is dropped.
    private(set) var childrenGeneration = 0

    init(pane: Pane, parent: TreeBranch?, name: String, row: Int) {
        ownedPane = parent == nil ? nil : pane
        unownedPane = pane
        self.parent = parent
        self.name = name
        self.row = row
        depth = parent.map { $0.depth + 1 } ?? 0
        listing = pane.state.listing
        mappedVersion = pane.stateVersion
        watchedGeneration = pane.monitorGeneration
    }

    /// Takes `newName` for a rename about to run, announced while the parent pane's rows were
    /// at `version`, keeping the name it had among its pending names.
    func rename(to newName: String, at version: Int) {
        pendingNames.append(name)
        name = newName
        parent?.childrenGeneration += 1
        renamesRunning += 1
        announcedVersion = version
    }

    /// One of its announced renames ended, `made` or not; returns whether none is left
    /// running. When none of them was made, the folder is where its rows from before show it,
    /// so its pending names go at once.
    func renameEnded(made: Bool) -> Bool {
        madeRename = madeRename || made
        renamesRunning = max(renamesRunning - 1, 0)
        guard renamesRunning == 0 else { return false }
        if !madeRename { dropPendingNames() }
        return true
    }

    /// Forgets the names it had: its parent's rows show it under `name`.
    func dropPendingNames() {
        pendingNames = []
        madeRename = false
    }

    /// Whether rows of the parent pane at `version` that list `name` show the folder as its
    /// renames left it: none is running and the rows are newer than the last announced.
    func isSettled(at version: Int) -> Bool {
        renamesRunning == 0 && version > announcedVersion
    }

    /// The rows this branch shows beneath its folder row: its own and every expanded folder's
    /// below it.
    var shownRows: Int { (listing?.count ?? 0) + totals[children.count] }

    /// The index of the child whose folder row is `row`, or of the first child after it.
    func childIndex(atOrAfter row: Int, work: inout Int) -> Int {
        var low = 0
        var high = children.count
        while low < high {
            work += 1
            let middle = (low + high) / 2
            if children[middle].row < row { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The flat row, counted from this branch's first row, of its own row `row`.
    func offset(ofRow row: Int, work: inout Int) -> Int {
        row + totals[childIndex(atOrAfter: row, work: &work)]
    }

    /// The flat row, counted from this branch's first row, at which `children[index]`'s rows
    /// start.
    func start(ofChild index: Int) -> Int {
        children[index].row + 1 + totals[index]
    }

    /// Takes `listing`, the pane's rows at `version`, with `children` the folders expanded in
    /// them, each with its row in `listing`, and returns how many rows more the branch shows.
    func map(_ listing: Listing?, at version: Int, children: [TreeBranch]) -> Int {
        let before = shownRows
        self.listing = listing
        mappedVersion = version
        self.children = children.sorted { $0.row < $1.row }
        totals = [Int](repeating: 0, count: children.count + 1)
        recount(from: 0)
        return shownRows - before
    }

    /// Adds `child`, whose row isn't one of the children's yet, and returns how many rows more
    /// the branch shows.
    func add(_ child: TreeBranch) -> Int {
        var work = 0
        let index = childIndex(atOrAfter: child.row, work: &work)
        children.insert(child, at: index)
        totals.insert(totals[index], at: index + 1)
        childrenGeneration += 1
        recount(from: index)
        return child.shownRows
    }

    /// Removes `child` and returns how many rows fewer the branch shows: the rows its totals
    /// counted for `child`, which stay right once `child` has closed and emptied.
    func remove(_ child: TreeBranch) -> Int {
        guard let index = children.firstIndex(where: { $0 === child }) else { return 0 }
        let shown = totals[index + 1] - totals[index]
        children.remove(at: index)
        totals.remove(at: index + 1)
        childrenGeneration += 1
        recount(from: index)
        return shown
    }

    /// `child` shows `delta` rows more: the totals after it move.
    func childDidGrow(_ child: TreeBranch, by delta: Int) {
        var work = 0
        let index = childIndex(atOrAfter: child.row, work: &work)
        precondition(children[index] === child, "\(child.name) isn't a child of \(name)")
        for later in (index + 1)...children.count { totals[later] += delta }
    }

    /// Recounts the totals after the first `index` children.
    private func recount(from index: Int) {
        guard index < children.count else { return }
        for at in index..<children.count {
            totals[at + 1] = totals[at] + children[at].shownRows
        }
    }

    /// Closes this branch's pane and the branches below it, so their loads and monitors stop.
    /// The root's pane is the list pane, which stays.
    func close() {
        for child in children { child.close() }
        children = []
        totals = [0]
        if depth > 0 { pane.close() }
    }
}
