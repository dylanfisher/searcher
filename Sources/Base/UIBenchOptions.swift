/// What the bench runner asks of one UI bench launch of the app, and the only spelling of the
/// arguments that carry it: the runner builds them with `arguments` and the app reads them back.
public struct UIBenchOptions: Sendable, Equatable {
    public static let flag = "--bench-ui"

    /// A run of one part of the UI bench, named by `--scenario`, instead of the CI run.
    public enum Scenario: String, CaseIterable, Sendable {
        /// W2 in column view: ↓ through folder rows, each opening a column, then → and ← (B6).
        case columnKeys = "column-keys"
        /// 20 never-opened subfolders of `--path`, each opened once (B3 cold).
        case cold
        /// The same subfolders opened again, showing their cached rows (B4).
        case revisit
        /// `--path` in column view walked with the arrow keys, counting stalls (B6, B10).
        case columnWalk = "column-walk"
        /// W2 in a split window: ↓ in the focused pane of two panes and of a 4-pane grid (B6),
        /// and ten panes opening W2 at once to the focused pane's first rows (B2).
        case splits
        /// A cold launch restoring a saved session of 3 windows × 2 tabs × 4 panes on W1, one
        /// pane on W2, to every window on screen and the key window's focused pane showing
        /// rows (B1).
        case restoredSession = "restored-session"
        /// A launch restoring one window whose pane is on `--path`, a folder on a share, after
        /// listing it once so the cache file holds it, to the frame with its cached rows (B4).
        case restoredNetworkPane = "restored-network-pane"
        /// The keys of palette queries over `paletteCandidates` folders, each to the frame that
        /// shows its results (B11).
        case palette
        /// W2 in list view with `treeFolders` of its folders, each of W1 shape, expanded by →,
        /// each to the frame with its rows (B2.W1); then ↓ into and out of each, Cmd-A (B6) and
        /// sort changes (B8) with them open.
        case tree
        /// Option-→ on W3's top folder, expanding every folder below it, with the stalls of the
        /// whole expansion counted (B10).
        case treeExpandAll = "tree-expand-all"

        /// Whether it times a real folder, `--path`, which it never defaults to.
        public var needsPath: Bool {
            self != .columnKeys && self != .splits && self != .restoredSession
                && self != .palette && self != .tree && self != .treeExpandAll
        }
    }

    /// The items the `palette` scenario ranks on each key: B11's 50k candidates.
    public static let paletteCandidates = 50_000
    /// The queries the `palette` scenario types, each a key at a time into an empty field.
    /// Letters most of its folders hold in order, so most candidates go through a full match.
    public static let paletteQueries = ["srcmap", "nodpkg", "libidx", "srcmap", "nodpkg"]

    /// Times the `splits` scenario's one launch opens W2 in ten panes, for as many samples as the
    /// CI run's launches give, one each.
    public static let tenPaneOpens = 20

    /// The folders of W2 the `tree` scenario expands, each holding a W1-shaped folder; the
    /// runner names them.
    public static let treeFolders = 20
    /// Sort changes the `tree` scenario makes with those folders expanded.
    public static let treeSortChanges = 20

    /// Presses of each row command other than ↓, in the CI run's launch that presses ↓.
    public static let rowCommandPresses = 200
    /// Cmd-A presses, patches landing with every row selected or after Shift-↓, and clicks
    /// selecting half the rows, in the same launch.
    public static let allSelectedSamples = 100
    /// Reloads of W2 with every row selected, and after Cmd-A on the first batch, in the same
    /// launch. Each lists the folder again.
    public static let reloadSamples = 20
    /// Type-to-select queries in the same launch, each after a pause that starts a new one.
    public static let typeSelectQueries = 2
    /// Keys typed per type-to-select query.
    public static let typeSelectLength = 12
    /// Characters typed into the filter field per launch, before the Esc that clears it.
    public static let filterQueryLength = 5
    /// ↓ presses at most in each column the `column-walk` scenario walks.
    public static let columnWalkPresses = 100

    /// What the name of every temporary file, folder and pasteboard the benches make starts
    /// with, and the folder in `$TMPDIR` that holds the fixtures. `scripts/bench` spells it
    /// again for the disk images it makes, since a shell script can't import it.
    public static let benchPrefix = "searcher-bench"

    /// Where the app writes its `UIBenchRecord`.
    public let output: String
    /// The folders opened as W1, W2 and W3. A scenario that times `--path` gets it as each.
    public let w1: String
    public let w2: String
    public let w3: String
    /// Synthetic ↓ presses on W2; zero for a launch that times everything else.
    public let keyPresses: Int
    /// The app's `TempRoot` prefix, chosen by the runner so it can remove what a launch it had to
    /// kill left behind.
    public let tempPrefix: String
    /// Nil for the CI run.
    public let scenario: Scenario?
    /// The subfolders `cold` and `revisit` open, and the folders of W2 `tree` expands, chosen
    /// by the runner; empty otherwise.
    public let folders: [String]
    /// The W8 folder the CI run's launch that presses keys copies, and the mount point of the
    /// disk image it copies to; nil in every other launch.
    public let w8: String?
    public let image: String?

    public init(
        output: String, w1: String, w2: String, w3: String, keyPresses: Int, tempPrefix: String,
        scenario: Scenario?, folders: [String], w8: String? = nil, image: String? = nil
    ) {
        self.output = output
        self.w1 = w1
        self.w2 = w2
        self.w3 = w3
        self.keyPresses = keyPresses
        self.tempPrefix = tempPrefix
        self.scenario = scenario
        self.folders = folders
        self.w8 = w8
        self.image = image
    }

    /// The spelling of a nil `scenario`, `w8` or `image`.
    private static let none = "-"

    /// The variable the runner sets in a bench launch's environment. The options name an output
    /// file, folders to open and a prefix of temporary entries to delete, so the app takes them
    /// only from a launch that has it, not from any launch's arguments.
    public static let runnerVariable = "SEARCHER_BENCH_UI"
    /// What the runner adds to a bench launch's environment.
    public static let runnerEnvironment = [runnerVariable: "1"]

    /// The options in `arguments`, or nil when `flag` isn't there or `environment` doesn't hold
    /// `runnerEnvironment`. Traps on a malformed set: only the runner writes them.
    public init?(arguments: [String], environment: [String: String]) {
        guard environment[Self.runnerVariable] == Self.runnerEnvironment[Self.runnerVariable],
            let start = arguments.firstIndex(of: Self.flag)
        else { return nil }
        let rest = arguments[arguments.index(after: start)...]
        let values = Array(rest.prefix(10))
        guard values.count == 10, let keyPresses = Int(values[4]), keyPresses >= 0,
            values[6] == Self.none || Scenario(rawValue: values[6]) != nil,
            let folderCount = Int(values[9]), folderCount >= 0,
            rest.count >= 10 + folderCount
        else {
            preconditionFailure(
                "\(Self.flag) needs <output> <w1> <w2> <w3> <key presses> <temp prefix> "
                    + "<scenario> <w8> <image> <folder count> <folders…>, got \(Array(rest))")
        }
        self.init(
            output: values[0], w1: values[1], w2: values[2], w3: values[3],
            keyPresses: keyPresses, tempPrefix: values[5], scenario: Scenario(rawValue: values[6]),
            folders: Array(rest.dropFirst(10).prefix(folderCount)),
            w8: values[7] == Self.none ? nil : values[7],
            image: values[8] == Self.none ? nil : values[8])
    }

    public var arguments: [String] {
        [
            Self.flag, output, w1, w2, w3, String(keyPresses), tempPrefix,
            scenario?.rawValue ?? Self.none, w8 ?? Self.none, image ?? Self.none,
            String(folders.count),
        ] + folders
    }
}
