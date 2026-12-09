import Base
import Browser
import Foundation

extension BenchCase {
    /// The memory a W2 pane holds with `UIBenchOptions.treeFolders` folders of W1 shape expanded
    /// in its list (B9): the pane, its listing, and each expanded folder's pane and rows, with the
    /// tree's row map. Each run is a new process, as for `open W2: memory held`, since only the
    /// first large load in a process shows its footprint. No view and no folder watch: the UI
    /// bench's `tree` scenario times the views. A `--path` folder replaces W2 and has its first
    /// folders expanded.
    static let tree: [BenchCase] = [
        BenchCase(
            name: "open W2, \(UIBenchOptions.treeFolders) W1 folders expanded: memory held",
            budget: budget("B9"), unit: .megabytes
        ) { folder in
            // Named here: generating W2's entry list in the measured process would count it.
            try footprintInFreshProcess(
                folder ?? Fixture(.w2).path.path, argument: treeArgument,
                rest: folder == nil ? w2TreeFolders : [])
        }
    ]

    /// `Bench --footprint-of-tree <folder> [<name>…]` prints `footprintOfTree(folder, names)` and
    /// exits.
    static let treeArgument = "--footprint-of-tree"

    private static let w2TreeFolders = Fixture(.w2).treeFolderNames

    /// The footprint a list pane on `folder` adds, in MB, once it and the folders it expands are
    /// listed, with all of them still held. It expands the folder rows `names`, or with none its
    /// first `UIBenchOptions.treeFolders` folder rows.
    static func footprintOfTree(_ folder: String, names: [String]) async throws -> Double {
        let root = try TempRoot(prefix: "\(UIBenchOptions.benchPrefix)-tree")
        defer {
            do {
                try root.remove()
            } catch {
                printError("removing \(root.folder.path): \(error)")
            }
        }
        return try await footprintOfTree(folder, names: names, suiteName: root.suiteName)
    }

    @MainActor
    private static func footprintOfTree(_ folder: String, names: [String], suiteName: String)
        async throws -> Double
    {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw ViewBenchFailed(description: "UserDefaults refused the suite \(suiteName)")
        }
        let settings = Settings(defaults: defaults, log: printError)
        let before = try Footprint.current()
        let pane = Pane(
            location: Location(path: folder), service: ListingService(),
            systemActions: NoSystemActions(), settings: settings)
        await waitUntil(pane) { isAnswered($0) }
        guard case .loaded(let listing) = pane.state else {
            throw ViewBenchFailed(description: "\(folder) didn't list: \(pane.state)")
        }
        let folders = (0..<listing.count).lazy.filter { listing[$0].type == .directory }
            .map { listing[$0].name }
        // `Process` hands arguments over decomposed, so each name is matched to its row's as
        // Swift compares strings, canonically, and the row's spelling is the one expanded.
        let byName = Dictionary(folders.map { ($0, $0) }) { first, _ in first }
        let names =
            names.isEmpty
            ? Array(folders.prefix(UIBenchOptions.treeFolders)) : names.compactMap { byName[$0] }
        for name in names {
            pane.expand(name)
        }
        guard let tree = pane.listTree, tree.branchPanes.count == names.count,
            names.count == UIBenchOptions.treeFolders
        else {
            throw ViewBenchFailed(
                description:
                    "\(folder) expanded \(pane.listTree?.branchPanes.count ?? 0) of "
                    + "\(UIBenchOptions.treeFolders) folders")
        }
        await waitUntil(pane) { _ in
            tree.branchPanes.allSatisfy { isAnswered($0) && tree.listing(of: $0) != nil }
        }
        for branch in tree.branchPanes {
            guard case .loaded = branch.state else {
                throw ViewBenchFailed(
                    description: "\(branch.location.folderPath) didn't list: \(branch.state)")
            }
        }
        let after = try Footprint.current()
        return withExtendedLifetime(pane) { (Double(after) - Double(before)) / 1_048_576 }
    }

    /// Whether `pane`'s folder has answered with its rows or a failure.
    @MainActor
    private static func isAnswered(_ pane: Pane) -> Bool {
        switch pane.state {
        case .loaded, .offline, .denied, .failed, .notConnected, .serverListed: true
        case .loading, .partial, .cachedRefreshing, .slow: false
        }
    }
}
