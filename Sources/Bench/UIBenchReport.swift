import Base
import Foundation

/// The UI bench's raw samples checked against their budgets: the p95 of each span. In the CI run
/// and every scenario but `column-walk`, stalls are reported, not budgeted: B10 is about a share
/// that is slow or gone (W6), which those runs don't open, and the plan asks only for the stall
/// count there. `column-walk` walks a share, so a stall outside the launch fails it. The CI run's
/// W8 copy is the exception: its longest stall is a B10 case of its own, from the copy's start to
/// its end, so it passes only with no stall at all. So is `tree-expand-all`'s Option-→, from the
/// key until every folder below is expanded and listed.
struct UIBenchReport {
    /// Relative to the repository root, where `scripts/bench` runs the binary.
    static let path = ".build/bench-ui.json"
    /// App processes per run: each gives one sample of every span but the key presses.
    static let launches = BenchCase.runs
    /// ↓ presses in the first launch, the count docs/performance.md times B6 over. Also the ↓
    /// presses through W2's first column in column view, and in the focused pane of a split.
    static let keyPresses = 500
    /// Keys the `palette` scenario types: every letter of `UIBenchOptions.paletteQueries`.
    static let paletteKeys = UIBenchOptions.paletteQueries.map(\.count).reduce(0, +)
    /// A launch that takes longer than this, in seconds, is stuck and is stopped.
    static let launchTimeout = 120

    /// Where a run writes its record: a scenario's own file, so it never stands in for the CI
    /// run's record that `compare-ui` judges.
    static func path(for scenario: UIBenchOptions.Scenario?) -> String {
        scenario.map { ".build/bench-ui-\($0.rawValue).json" } ?? path
    }

    /// A scenario is one launch: each times a span many times over, or opens folders that are
    /// cold only once. A restored session times the launch itself, and a restored network pane
    /// its restore, once per launch, so they launch as often as the CI run.
    static func launches(for scenario: UIBenchOptions.Scenario?) -> Int {
        switch scenario {
        case nil, .restoredSession, .restoredNetworkPane: launches
        case .columnKeys, .cold, .revisit, .columnWalk, .splits, .palette, .tree, .treeExpandAll:
            1
        }
    }

    /// The ↓ presses launch `launch` (from 0) of a run makes: the CI run's first launch and the
    /// scenarios that press keys on W2 press `keyPresses`, every other launch none.
    static func keyPresses(launch: Int, scenario: UIBenchOptions.Scenario?) -> Int {
        let pressesKeys =
            scenario == nil || scenario == .columnKeys || scenario == .splits || scenario == .tree
        return launch == 0 && pressesKeys ? keyPresses : 0
    }

    /// One case per span, in the order the app times them, then in the CI run the W8 copy's
    /// longest stall, and in `tree-expand-all` the longest stall of the expansion.
    let cases: [BenchReport.Case]
    static let copyStallCase = "longest stall while a W8 copy runs"
    static let expandAllStallCase = "longest stall while Option-→ expands W3"
    /// B1 with restored windows, in the `restored-session` scenario and in the CI run, which
    /// times that scenario's launches after its own, so the history follows one case.
    static let restoredSessionCase =
        "launch → restored windows, key window's focused pane rows frame"
    /// Longest first.
    let stalls: [UIBenchRecord.Stall]
    /// B10 when stalls fail the run, nil when they are reported only.
    let stallBudget: Budget?

    init(record: UIBenchRecord, scenario: UIBenchOptions.Scenario?) throws {
        let columnKeys: [(name: String, budget: String, samples: [Double])] = [
            ("W2 column view ↓ through folders → frame", "B6", record.columnDown),
            ("W2 column view → key → frame", "B6", record.columnRight),
            ("W2 column view ← key → frame", "B6", record.columnLeft),
        ]
        let splits: [(name: String, budget: String, samples: [Double])] = [
            ("W2 two-pane split ↓ key → frame", "B6", record.splitDown),
            ("W2 4-pane grid ↓ key → frame", "B6", record.gridDown),
            ("open W2 in ten panes → focused first rows frame", "B2.W2", record.tenPaneOpen),
        ]
        let spans: [(name: String, budget: String, samples: [Double])]
        switch scenario {
        case nil:
            spans =
                [
                    ("launch → first window frame", "B1", record.launch),
                    ("open W1 → first rows frame", "B2.W1", record.openW1),
                    ("open W2 → first rows frame", "B2.W2", record.openW2),
                    ("W2 ↓ key → frame", "B6", record.keyDown),
                    ("W2 Home/End key → frame", "B6", record.homeEnd),
                    ("W2 Ctrl-Shift-↓ key → frame", "B6", record.controlShiftDown),
                    ("W2 Fn-↓ key → frame", "B6", record.pageDown),
                    ("W2 Shift-↓ key → frame", "B6", record.shiftDown),
                    ("W2 Cmd-A key → frame", "B6", record.selectAll),
                    ("W2 patch, all selected → frame", "B6", record.patchAllSelected),
                    ("W2 reload landing, all selected → frame", "B6", record.reloadAllSelected),
                    (
                        "W2 patch adding a row, all selected → frame", "B6",
                        record.patchAddingAllSelected
                    ),
                    ("W2 click selecting half → frame", "B6", record.clickHalf),
                    ("W2 patch landing after Shift-↓ → frame", "B6", record.patchAfterShiftDown),
                    (
                        "W2 load landing after Cmd-A on first batch → frame", "B6",
                        record.loadAfterSelectAll
                    ),
                    ("W2 type-select key → frame", "B6", record.typeSelect),
                    ("W2 sort change → frame", "B8", record.sortChange),
                    ("W2 Cmd-Shift-. key → frame", "B8", record.hiddenToggle),
                    ("W2 folders first → frame", "B8", record.foldersFirstToggle),
                    ("W2 sort key → frame", "B8", record.sortKey),
                    ("W2 filter key → frame", "B7", record.filterKey),
                    ("W2 ↓ key while a W8 copy runs → frame", "B6", record.queueKeyDown),
                    ("W2 ↓ key with the sidebar shown → frame", "B6", record.sidebarDown),
                ] + columnKeys + splits
                + [(Self.restoredSessionCase, "B1", record.restoredSessionLaunch)]
        case .columnKeys:
            spans = columnKeys
        case .splits:
            spans = splits
        case .cold:
            spans = [("cold open of a subfolder → first rows frame", "B3", record.coldOpen)]
        case .revisit:
            spans = [("revisit → cached rows frame", "B4", record.revisit)]
        case .columnWalk:
            spans = [("column walk key → frame", "B6", record.columnWalkKey)]
        case .restoredSession:
            spans = [(Self.restoredSessionCase, "B1", record.launch)]
        case .restoredNetworkPane:
            spans = [
                ("restored window shown → cached rows frame", "B4", record.restoredCachedRows)
            ]
        case .palette:
            spans = [
                (
                    "palette keystroke → frame, \(UIBenchOptions.paletteCandidates) candidates",
                    "B11", record.paletteKey
                )
            ]
        case .tree:
            spans = [
                ("W2 tree: → on a W1 folder → its first rows frame", "B2.W1", record.treeExpand),
                ("W2 tree: ↓ key across folders → frame", "B6", record.treeDown),
                ("W2 tree: Cmd-A key → frame", "B6", record.treeSelectAll),
                ("W2 tree: sort change → frame", "B8", record.treeSortChange),
            ]
        case .treeExpandAll:
            spans = []
        }
        var cases = try spans.map { span in
            guard !span.samples.isEmpty else { throw NoSamples(span: span.name) }
            return BenchReport.Case(
                name: span.name, budget: try Budget.named(span.budget), unit: .milliseconds,
                samples: Samples(span.samples))
        }
        // Every stall is over B10's 50 ms, the watchdog's threshold, so none passes and 0
        // stands for none.
        func longestStall(_ name: String, in spans: Set<String>) throws -> BenchReport.Case {
            let longest = record.stalls.filter { spans.contains($0.span) }.map(\.milliseconds)
                .max()
            return BenchReport.Case(
                name: name, budget: try Budget.named("B10"), unit: .milliseconds,
                samples: Samples([longest ?? 0]))
        }
        if scenario == nil {
            cases.append(try longestStall(Self.copyStallCase, in: UIBenchRecord.queueCopySpans))
        }
        if scenario == .treeExpandAll {
            cases.append(
                try longestStall(Self.expandAllStallCase, in: UIBenchRecord.treeExpandAllSpans))
        }
        self.cases = cases
        stalls = record.stalls.sorted { $0.milliseconds > $1.milliseconds }
        stallBudget = scenario == .columnWalk ? try Budget.named("B10") : nil
        timesTenPanes = scenario == nil || scenario == .splits
    }

    /// Whether the run opens ten panes at once, whose stalls are counted on their own line.
    let timesTenPanes: Bool

    var overBudget: [BenchReport.Case] { cases.filter(\.overBudget) }

    /// The stalls that fail the run: none unless stalls are budgeted, and never the launch's,
    /// up to the end of its warm-up, which open no share.
    var stallsOverBudget: [UIBenchRecord.Stall] {
        guard stallBudget != nil else { return [] }
        return stalls.filter { !UIBenchRecord.launchSpans.contains($0.span) }
    }

    var passed: Bool { overBudget.isEmpty && stallsOverBudget.isEmpty }

    /// One line per span, as the harness prints them, then the stalls with the span each fell in.
    var text: String {
        var lines = cases.map { line(for: $0) }
        let longest = stalls.first.map { ", longest \(format($0.milliseconds)) ms" } ?? ""
        let judged =
            stallBudget.map { budget in
                "(\(describe(budget)))" + (stallsOverBudget.isEmpty ? "" : "  OVER BUDGET")
            } ?? "(B10, reported only)"
        lines.append("stalls: \(stalls.count)\(longest) \(judged)")
        lines += stalls.map { "  \(format($0.milliseconds)) ms in \($0.span)" }
        if timesTenPanes {
            // B10 while ten panes load, as the plan asks; reported, since no share is opened.
            let during = stalls.filter { UIBenchRecord.tenPaneSpans.contains($0.span) }
            let longest = during.first.map { ", longest \(format($0.milliseconds)) ms" } ?? ""
            lines.append(
                "stalls during the ten-pane load: \(during.count)\(longest) (B10, reported only)")
        }
        return lines.joined(separator: "\n")
    }

    struct NoSamples: Error, CustomStringConvertible {
        let span: String
        var description: String { "the UI bench recorded no samples for \(span)" }
    }
}
