import AppKit
import Base
import Browser
import Interface
import os

extension UIBench {
    /// The `tree` scenario: W2 in list view with the runner's `UIBenchOptions.treeFolders`
    /// folders of W1 shape expanded by →, one at a time, each timed to the frame with its rows
    /// (B2.W1); then, with them open, ↓ presses into and out of each expanded folder and Cmd-A
    /// presses (B6), and sort changes (B8). Prints the folder watches the expanded folders
    /// started. The memory they hold is the harness's B9 case.
    func timeTree() async throws {
        _ = try await open(options.w2, "open W2")
        try await waitUntilLoaded()
        record.treeExpand = try await expandTreeFolders()
        let tree = try requireTree()
        for branch in tree.branchPanes {
            try await waitUntilLoaded(branch)
        }
        let watches = try await watchesStarted(in: tree)
        print("bench-ui: \(tree.branchPanes.count) expanded folders, \(watches) folder watches")
        record.treeDown = try await pressDownAcrossBranches(options.keyPresses)
        record.treeSelectAll = try await pressSelectAllInTree(UIBenchOptions.allSelectedSamples)
        for _ in 0..<UIBenchOptions.treeSortChanges {
            record.treeSortChange.append(try await changeSort())
        }
    }

    /// The `tree-expand-all` scenario on W3: its top folder and each folder in that expanded,
    /// untimed, a few hundred in all, then Collapse All, then Option-→ on the top folder, which
    /// expands every folder below it, each level as its rows land. Option-→ is a span of its own,
    /// from the key to the frame after it, and the rest of the expansion another, until every
    /// folder is expanded and listed, so the stalls of the whole expansion can be counted (B10).
    /// Prints the folder watches of the few hundred and of the whole tree, and how long the
    /// whole expansion took.
    func timeTreeExpandAll() async throws {
        let pane = try requirePane()
        let window = try requireWindow()
        _ = try await open(options.w3, "open W3")
        try await waitUntilLoaded()
        guard let listing = pane.state.listing,
            let top = (0..<listing.count).first(where: { listing[$0].type == .directory })
        else { throw Failure("\(options.w3) holds no folder to expand") }
        let name = listing[top].name

        pane.expand(name)
        let tree = try requireTree()
        guard let topBranch = tree.branch(named: name, in: pane)?.pane else {
            throw Failure("expanding \(name) made no branch")
        }
        try await waitUntilLoaded(topBranch)
        guard let inner = tree.listing(of: topBranch) else {
            throw Failure("\(name) has no rows once listed")
        }
        for row in 0..<inner.count where inner[row].type == .directory {
            topBranch.expand(inner[row].name)
        }
        try await waitUntilListed(tree, below: pane, everyFolder: false)
        let some = tree.branchPanes.count
        let someWatches = try await watchesStarted(in: tree)
        print("bench-ui: W3, \(some) folders expanded, \(someWatches) folder watches")

        pane.collapse(name, all: true)
        guard tree.branchPanes.isEmpty else {
            throw Failure("Collapse All left \(tree.branchPanes.count) folders open")
        }
        pane.jump(to: name)
        try await waitUntilSettled()
        try await waitUntilDrawn()
        try requireVisible()
        let event = try keyEvent(.optionRight, in: window)
        let interval = begin(UIBenchRecord.treeExpandAllSpan)
        window.sendEvent(event)
        guard tree.branch(named: name, in: pane) != nil else {
            throw Failure("Option-→ on \(name) expanded nothing")
        }
        let keyFrame = try await frame(
            from: event.timestamp, UIBenchRecord.treeExpandAllSpan, interval)
        let restStart = ContinuousClock.now
        try await waitUntilListed(tree, below: pane, everyFolder: true)
        spans.append(
            TimedSpan(name: UIBenchRecord.treeExpandAllRestSpan, start: restStart, end: .now))
        let expandTime = Self.milliseconds(ContinuousClock.now - restStart) + keyFrame
        let all = tree.branchPanes.count
        let allWatches = try await watchesStarted(in: tree)
        print(
            "bench-ui: W3 Option-→: \(all) folders expanded and listed in "
                + "\(String(format: "%.0f", expandTime)) ms, \(allWatches) folder watches")
    }

    /// Expands each of the runner's folders in W2's rows with →, after selecting its row alone,
    /// each timed from the key to the frame that shows its first rows.
    private func expandTreeFolders() async throws -> [Double] {
        let pane = try requirePane()
        let window = try requireWindow()
        let names = options.folders.map { Location(path: $0).name }
        guard names.count == UIBenchOptions.treeFolders else {
            throw Failure(
                "the tree scenario expands \(UIBenchOptions.treeFolders) folders, given "
                    + "\(names.count)")
        }
        guard let listing = pane.state.listing else {
            throw Failure("\(options.w2) has no rows to expand")
        }
        // The runner's `Process` hands arguments over decomposed, so each name is matched to
        // its row's as Swift compares strings, canonically, and the row's spelling is used.
        var folders: [String: String] = [:]
        for row in 0..<listing.count where listing[row].type == .directory {
            folders[listing[row].name] = listing[row].name
        }
        var samples: [Double] = []
        for given in names {
            guard let name = folders[given] else {
                throw Failure("\(options.w2) lists no folder \(given)")
            }
            pane.jump(to: name)
            try await waitUntilSettled()
            try await waitUntilDrawn()
            try requireVisible()
            let event = try keyEvent(.right, in: window)
            let interval = begin("tree expand")
            let shown: Result<Double, Failure> = await withCheckedContinuation { continuation in
                whenShown = { [self] pane in
                    guard let tree = pane.listTree, let branch = tree.branch(named: name, in: pane),
                        let rows = tree.listing(of: branch.pane), rows.count > 0
                    else { return false }
                    timeFrame(from: event.timestamp, in: window, "tree expand", interval) {
                        continuation.resume(returning: .success($0))
                    }
                    return true
                }
                window.sendEvent(event)
                if pane.listTree?.branch(named: name, in: pane) == nil {
                    whenShown = nil
                    continuation.resume(
                        returning: .failure(Failure("→ on \(name) expanded nothing")))
                }
            }
            samples.append(try shown.get())
        }
        return samples
    }

    /// Presses ↓ `count` times in all, around each expanded folder in turn: half its share from
    /// a few rows above the folder's first row into its rows, the rest from a few rows above its
    /// last row out of them. Each press is timed from the event's timestamp to the frame with
    /// the moved selection; the cursor is placed before each run, untimed, and checked after it.
    private func pressDownAcrossBranches(_ count: Int) async throws -> [Double] {
        let tree = try requireTree()
        let folders = tree.branchPanes.compactMap { branch -> (row: Int, rows: Int)? in
            guard let row = tree.folderRow(of: branch), let rows = tree.listing(of: branch)?.count
            else { return nil }
            return (row, rows)
        }.sorted { $0.row < $1.row }
        guard folders.count == UIBenchOptions.treeFolders, folders.allSatisfy({ $0.rows > 0 })
        else { throw Failure("↓ across folders needs \(UIBenchOptions.treeFolders) listed") }
        let share = count / folders.count
        let into = share / 2
        let out = share - into
        var samples: [Double] = []
        for folder in folders {
            // The run crosses into the folder's rows halfway, and out of them halfway.
            let runs = [
                (start: max(folder.row + 1 - into / 2, 0), presses: into),
                (start: folder.row + folder.rows + 1 - out / 2, presses: out),
            ]
            for run in runs {
                try await placeCursor(atRow: run.start, in: tree)
                samples += try await press(
                    Array(repeating: Key.down, count: run.presses), "tree key down")
                let end = min(run.start + run.presses, tree.count - 1)
                guard tree.cursorRow == end, tree.selectedRows == IndexSet(integer: end) else {
                    throw Failure(
                        "\(run.presses) ↓ from row \(run.start) should select row \(end) alone, "
                            + "but the cursor is on \(String(describing: tree.cursorRow)) with "
                            + "\(tree.selectedRows.count) rows selected")
                }
            }
        }
        return samples
    }

    /// Times `count` presses of Cmd-A with the tree open, each after an untimed ↓ that leaves
    /// one row selected, and checks every row of every folder is selected after them.
    private func pressSelectAllInTree(_ count: Int) async throws -> [Double] {
        let tree = try requireTree()
        var samples: [Double] = []
        for _ in 0..<count {
            _ = try await press([.down], "key down before Cmd-A")
            samples += try await press([.commandA], "tree Cmd-A key")
        }
        guard tree.selectedRows.count == tree.count else {
            throw Failure(
                "Cmd-A should select all \(tree.count) rows, but selects "
                    + "\(tree.selectedRows.count)")
        }
        return samples
    }

    /// Selects the flat row `row` alone with the cursor on it, as a click does, and waits for
    /// the selection to settle and the list to draw it.
    private func placeCursor(atRow row: Int, in tree: ListTree) async throws {
        guard row < tree.count else {
            throw Failure("row \(row) is past the tree's \(tree.count) rows")
        }
        tree.select(rows: IndexSet(integer: row), cursorRow: row, keepsAnchor: false, as: .once)
        try await poll(
            timeout: .seconds(30), every: .milliseconds(5),
            failure: "the cursor did not settle on row \(row) in 30 s"
        ) { tree.selectedCount == 1 && tree.cursorRow == row }
        try await waitUntilDrawn()
    }

    /// Waits until `pane` and every folder expanded in its rows are listed, and with
    /// `everyFolder` until every folder those rows show is expanded too, as Expand All leaves
    /// them. Counts the folder rows only once every open folder is listed, so the check costs
    /// little while they load.
    private func waitUntilListed(_ tree: ListTree, below pane: Pane, everyFolder: Bool)
        async throws
    {
        try await poll(
            timeout: .seconds(90), every: .milliseconds(50),
            failure: "the expanded folders did not all list in 90 s"
        ) {
            let panes = [pane] + tree.branchPanes
            for open in panes {
                switch open.state {
                case .loaded: continue
                case .denied, .failed, .offline, .notConnected, .serverListed:
                    throw Self.failure(of: open.state, at: open.location.folderPath)
                case .loading, .partial, .cachedRefreshing, .slow: return false
                }
            }
            let shown = panes.compactMap { tree.listing(of: $0) }
            guard shown.count == panes.count else { return false }
            guard everyFolder else { return true }
            var folders = 0
            for rows in shown {
                for row in 0..<rows.count where rows[row].type == .directory {
                    folders += 1
                }
            }
            return folders == tree.branchPanes.count
        }
    }

    /// The expanded folders whose folder watch has started, once every one has or the count
    /// has stayed the same for two seconds: a watch that fails to start logs its error and
    /// leaves its folder unwatched.
    private func watchesStarted(in tree: ListTree) async throws -> Int {
        let total = tree.branchPanes.count
        var started = -1
        var since = ContinuousClock.now
        try await poll(every: .milliseconds(100)) {
            let now = tree.branchPanes.count { $0.monitor != nil }
            if now != started {
                started = now
                since = .now
            }
            return now == total || ContinuousClock.now - since > .seconds(2)
        }
        return started
    }

    private func requireTree() throws -> ListTree {
        guard let tree = try requirePane().listTree else {
            throw Failure("the list has no folder expanded")
        }
        return tree
    }
}
