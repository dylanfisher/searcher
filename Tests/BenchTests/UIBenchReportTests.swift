import Base
import Testing

@testable import Bench

/// A record with every span under its budget and no stalls; tests change one span.
private func underBudget() -> UIBenchRecord {
    UIBenchRecord(
        launch: [200, 210], openW1: [10, 12], openW2: [30, 40],
        keyDown: Array(repeating: 4, count: 500),
        homeEnd: Array(repeating: 5, count: UIBenchOptions.rowCommandPresses),
        controlShiftDown: Array(repeating: 5, count: UIBenchOptions.rowCommandPresses),
        pageDown: Array(repeating: 6, count: UIBenchOptions.rowCommandPresses),
        shiftDown: Array(repeating: 5, count: UIBenchOptions.rowCommandPresses),
        selectAll: Array(repeating: 6, count: UIBenchOptions.allSelectedSamples),
        patchAllSelected: Array(repeating: 7, count: UIBenchOptions.allSelectedSamples),
        reloadAllSelected: Array(repeating: 8, count: UIBenchOptions.reloadSamples),
        patchAddingAllSelected: Array(repeating: 7, count: UIBenchOptions.allSelectedSamples),
        clickHalf: Array(repeating: 9, count: UIBenchOptions.allSelectedSamples),
        patchAfterShiftDown: Array(repeating: 9, count: UIBenchOptions.allSelectedSamples),
        loadAfterSelectAll: Array(repeating: 9, count: UIBenchOptions.reloadSamples),
        typeSelect: Array(
            repeating: 5, count: UIBenchOptions.typeSelectQueries * UIBenchOptions.typeSelectLength),
        sortChange: [90, 100],
        hiddenToggle: [40, 50], foldersFirstToggle: [40, 50], sortKey: [60, 70],
        filterKey: Array(repeating: 20, count: 24), columnDown: Array(repeating: 6, count: 500),
        columnRight: Array(repeating: 6, count: UIBenchOptions.rowCommandPresses / 2),
        columnLeft: Array(repeating: 6, count: UIBenchOptions.rowCommandPresses / 2),
        splitDown: Array(repeating: 5, count: 500), gridDown: Array(repeating: 5, count: 500),
        tenPaneOpen: Array(repeating: 70, count: 20),
        queueKeyDown: Array(repeating: 5, count: 500),
        sidebarDown: Array(repeating: 5, count: 500),
        restoredSessionLaunch: Array(repeating: 300, count: 20), stalls: [])
}

@Test func filterKeysAreTheirOwnB7Case() throws {
    var record = underBudget()
    record.filterKey = Array(repeating: 60, count: 24)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == ["W2 filter key → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B7"])
}

@Test func keyDownUnderB6Passes() throws {
    let report = try UIBenchReport(record: underBudget(), scenario: nil)
    #expect(report.passed)
    #expect(report.cases.first { $0.budget?.id == "B6" }?.samples.count == 500)
}

@Test func keyDownOverB6FailsNamingIt() throws {
    var record = underBudget()
    // 30 of 500 over 16 ms puts the p95 over.
    record.keyDown = Array(repeating: 4, count: 470) + Array(repeating: 25, count: 30)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(!report.passed)
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
}

@Test func eachRowCommandIsItsOwnB6Case() throws {
    var record = underBudget()
    record.pageDown = Array(repeating: 25, count: 200)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.cases.filter { $0.budget?.id == "B6" }.count == 20)
    #expect(report.overBudget.map(\.name) == ["W2 Fn-↓ key → frame"])
}

@Test func typeSelectKeysAreTheirOwnB6Case() throws {
    var record = underBudget()
    record.typeSelect = Array(repeating: 25, count: 24)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == ["W2 type-select key → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
}

@Test func stallsAreReportedWithTheirSpanAndDontFail() throws {
    var record = underBudget()
    record.stalls = [
        UIBenchRecord.Stall(milliseconds: 55, span: "launch"),
        UIBenchRecord.Stall(milliseconds: 72, span: "open W2"),
    ]
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.passed)
    #expect(report.text.contains("stalls: 2, longest 72.00 ms"), "\(report.text)")
    #expect(report.text.contains("72.00 ms in open W2"), "\(report.text)")
    #expect(report.text.contains("55.00 ms in launch"), "\(report.text)")
    #expect(!report.text.contains("OVER BUDGET"), "\(report.text)")
}

@Test func spanWithNoSamplesIsAnError() {
    var record = underBudget()
    record.openW2 = []
    #expect {
        try UIBenchReport(record: record, scenario: nil)
    } throws: { error in
        String(describing: error).contains("open W2")
    }
}

@Test func columnViewKeysAreTheirOwnB6Cases() throws {
    var record = underBudget()
    // 30 of 500 over 16 ms puts the p95 over.
    record.columnDown = Array(repeating: 4, count: 470) + Array(repeating: 25, count: 30)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == ["W2 column view ↓ through folders → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
}

@Test func keysInASplitAreTheirOwnB6Cases() throws {
    var record = underBudget()
    // 30 of 500 over 16 ms puts the p95 over.
    record.splitDown = Array(repeating: 4, count: 470) + Array(repeating: 25, count: 30)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == ["W2 two-pane split ↓ key → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
}

@Test func keysWithTheSidebarShownAreTheirOwnB6Case() throws {
    var record = underBudget()
    // 30 of 500 over 16 ms puts the p95 over.
    record.sidebarDown = Array(repeating: 4, count: 470) + Array(repeating: 25, count: 30)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == ["W2 ↓ key with the sidebar shown → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
    #expect(report.overBudget.first?.samples.count == 500)
}

@Test func theCIRunTimesTheRestoredSessionAsItsOwnB1Case() throws {
    var record = underBudget()
    record.restoredSessionLaunch = Array(repeating: 300, count: 18) + [600, 700]
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == [UIBenchReport.restoredSessionCase])
    #expect(report.overBudget.map { $0.budget?.id } == ["B1"])
    #expect(report.overBudget.first?.samples.count == 20)
    // The cold launch's own B1 case is judged on its own samples.
    #expect(report.cases.first { $0.name == "launch → first window frame" }?.p95 == 210)
}

@Test func theCIRunAndTheScenarioNameTheRestoredSessionCaseAlike() throws {
    let scenario = try UIBenchReport(
        record: UIBenchRecord(launch: [300]), scenario: .restoredSession)
    #expect(scenario.cases.map(\.name) == [UIBenchReport.restoredSessionCase])
}

@Test func gridKeysAreJudgedOnTheGridSamplesAlone() throws {
    var record = underBudget()
    record.splitDown = Array(repeating: 4, count: 500)
    record.gridDown = Array(repeating: 25, count: 500)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.overBudget.map(\.name) == ["W2 4-pane grid ↓ key → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
}

@Test func tenPaneOpenOverB2FailsNamingIt() throws {
    var record = underBudget()
    record.tenPaneOpen = Array(repeating: 70, count: 18) + [140, 150]
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(!report.passed)
    #expect(report.overBudget.map(\.name) == ["open W2 in ten panes → focused first rows frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B2.W2"])
}

@Test func stallsDuringTheTenPaneLoadAreCountedAndDontFail() throws {
    var record = underBudget()
    record.stalls = [
        UIBenchRecord.Stall(milliseconds: 55, span: "\(UIBenchRecord.tenPaneOpenSpan)"),
        UIBenchRecord.Stall(milliseconds: 80, span: UIBenchRecord.tenPaneRestSpan),
        UIBenchRecord.Stall(milliseconds: 90, span: "open W2"),
    ]
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.passed)
    #expect(
        report.text.contains(
            "stalls during the ten-pane load: 2, longest 80.00 ms (B10, reported only)"),
        "\(report.text)")
}

@Test func noStallsDuringTheTenPaneLoadIsStated() throws {
    let report = try UIBenchReport(record: underBudget(), scenario: nil)
    #expect(
        report.text.contains("stalls during the ten-pane load: 0 (B10, reported only)"),
        "\(report.text)")
}

@Test func keysWhileTheW8CopyRunsUnderB6Pass() throws {
    let report = try UIBenchReport(record: underBudget(), scenario: nil)
    #expect(report.passed, "\(report.text)")
    let keys = try #require(
        report.cases.first { $0.name == "W2 ↓ key while a W8 copy runs → frame" })
    #expect(keys.budget?.id == "B6")
    #expect(keys.samples.count == 500)
}

@Test func keysWhileTheW8CopyRunsOverB6FailNamingThem() throws {
    var record = underBudget()
    // 30 of 500 over 16 ms puts the p95 over.
    record.queueKeyDown = Array(repeating: 4, count: 470) + Array(repeating: 25, count: 30)
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(!report.passed)
    #expect(report.overBudget.map(\.name) == ["W2 ↓ key while a W8 copy runs → frame"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B6"])
}

@Test(arguments: ["\(UIBenchRecord.queueCopySpan)", "\(UIBenchRecord.queueKeySpan)"])
func aStallWhileTheW8CopyRunsFailsAgainstB10(span: String) throws {
    var record = underBudget()
    record.stalls = [UIBenchRecord.Stall(milliseconds: 51, span: span)]
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(!report.passed)
    #expect(report.overBudget.map(\.name) == ["longest stall while a W8 copy runs"])
    #expect(report.overBudget.map { $0.budget?.id } == ["B10"])
    #expect(report.overBudget.first?.p95 == 51)
}

@Test func stallsOutsideTheW8CopyDontFailIt() throws {
    var record = underBudget()
    record.stalls = [
        UIBenchRecord.Stall(milliseconds: 90, span: "open W2"),
        UIBenchRecord.Stall(milliseconds: 70, span: UIBenchRecord.tenPaneRestSpan),
    ]
    let report = try UIBenchReport(record: record, scenario: nil)
    #expect(report.passed, "\(report.text)")
    let stall = try #require(
        report.cases.first { $0.name == "longest stall while a W8 copy runs" })
    #expect(stall.samples == [0])
}
