import AppKit
import Base
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

/// An operations panel that is never shown, on a clock the test moves, logging the calls its
/// buttons send and each time it asks to be shown.
@MainActor
private struct Fixture {
    enum Call: Equatable {
        case pause(FileOperationQueue.ID)
        case resume(FileOperationQueue.ID)
        case cancel(FileOperationQueue.ID)
    }

    @MainActor final class Log {
        var calls: [Call] = []
        var attention = 0
    }

    let controller: OperationsViewController
    let clock = ManualClock()
    let log = Log()

    /// A panel whose command run rows send to `commandRuns`, or to none.
    init(commandRuns: CommandRuns? = nil) {
        let log = log
        let clock = clock
        controller = OperationsViewController(
            control: OperationsViewController.Control(
                pause: { log.calls.append(.pause($0)) },
                resume: { log.calls.append(.resume($0)) },
                cancel: { log.calls.append(.cancel($0)) }),
            commandControl: commandRuns.map(OperationsViewController.CommandControl.sending(to:))
                ?? .none,
            clock: clock)
        controller.onNeedsAttention = { log.attention += 1 }
        controller.view.layoutSubtreeIfNeeded()
    }

    func row(_ id: Int) throws -> OperationRowView {
        try #require(controller.row(for: FileOperationQueue.ID(id)))
    }
}

private let copy = FileOperation.copy(["/src/a.mov", "/src/b.mov"], into: "/dst")

private func snapshot(
    _ id: Int, _ phase: OperationState.Phase, operation: FileOperation = copy,
    copied: CopyProgress = CopyProgress(bytes: 0, files: 0),
    total: TreeSizeWalker.Total? = nil, errors: [FileOperationError] = []
) -> FileOperationQueue.Snapshot {
    FileOperationQueue.Snapshot(
        id: FileOperationQueue.ID(id), operation: operation,
        state: OperationState(
            phase: phase,
            progress: OperationState.Progress(
                itemsDone: 0, itemCount: 2, copied: copied, total: total),
            errors: errors, record: OperationRecord()))
}

@MainActor @Test func stubSnapshotsUpdateARowsProgressTextAndBar() throws {
    let fixture = Fixture()
    let total = TreeSizeWalker.Total(bytes: 2_000_000, files: 4, isPartial: false)
    let sizes = EntryCellFormatter()

    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 500_000, files: 1), total: total)
    ])
    let row = try fixture.row(1)
    #expect(row.titleLabel.stringValue == "Copying 2 items to “dst”")
    #expect(
        row.detailLabel.stringValue
            == "\(sizes.bytes(500_000)) of \(sizes.bytes(2_000_000)), 1 of 4 files")
    #expect(!row.bar.isIndeterminate)
    #expect(row.bar.doubleValue == 0.25)

    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 1_500_000, files: 3), total: total)
    ])
    #expect(try fixture.row(1) === row)
    #expect(
        row.detailLabel.stringValue
            == "\(sizes.bytes(1_500_000)) of \(sizes.bytes(2_000_000)), 3 of 4 files")
    #expect(row.bar.doubleValue == 0.75)
}

/// The rect of what `row` shows, its labels, bar and buttons, in `view`'s coordinates: their
/// alignment rects, the edges stack views line up, without a text field's inset.
@MainActor
private func content(of row: OperationRowView, in view: NSView) -> NSRect {
    let parts: [NSView] = [
        row.titleLabel, row.bar, row.detailLabel, row.pauseButton, row.cancelButton,
    ]
    return parts.map { part in
        view.convert(part.alignmentRect(forFrame: part.frame), from: part.superview)
    }.reduce(NSRect.null) { $0.union($1) }
}

/// The panel's top margin, the gaps between rows and the bottom margin all match the rows' side
/// margin (Dylan, 2026-10-26: "update so top and bottom margins, and gaps between multiple
/// operations, match the left margin").
@MainActor @Test func rowsSitTheSideMarginFromThePanelsTopAndBottomAndFromEachOther() throws {
    let fixture = Fixture()
    let container = host(fixture, width: 400)

    fixture.controller.show([snapshot(1, .running), snapshot(2, .running)])
    container.layoutSubtreeIfNeeded()

    let scroll = try #require(try fixture.row(1).enclosingScrollView)
    let document = try #require(scroll.documentView)
    let first = content(of: try fixture.row(1), in: document)
    let second = content(of: try fixture.row(2), in: document)
    let (upper, lower) = first.minY < second.minY ? (first, second) : (second, first)
    let row = try fixture.row(1)
    let left = content(of: row, in: row).minX
    #expect(left == Margin.standard)
    #expect(upper.minY == Margin.standard)
    #expect(lower.minY - upper.maxY == Margin.standard)
    #expect(document.bounds.maxY - lower.maxY == Margin.standard)
    // The scroll view shows the whole document, so the margins are what the panel shows.
    #expect(scroll.frame.height == document.frame.height)
}

/// Each row button fills a rounded shape under the mouse, a darker one while pressed, and none
/// while disabled, and its tracking area tells it when the mouse comes and goes.
/// A button hidden with an ancestor, or taken out of its window, gets no `mouseExited`, so it
/// drops the hover itself; shown again, it has no fill until the mouse comes back.
@MainActor @Test func aHoverButtonDropsItsHoverWhenHiddenOrMovedOutOfItsWindow() throws {
    let window = testWindow(size: NSSize(width: 200, height: 100))
    let container = NSView()
    let button = HoverButton()
    container.addSubview(button)
    try #require(window.contentView).addSubview(container)
    let entered = try #require(
        NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))

    button.mouseEntered(with: entered)
    container.isHidden = true
    #expect(!button.isHovered)
    container.isHidden = false
    #expect(button.fill == nil)

    button.mouseEntered(with: entered)
    container.removeFromSuperview()
    #expect(!button.isHovered)
}

@MainActor @Test func theRowButtonsShowHoverPressedAndDisabledStates() throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running)])
    let row = try fixture.row(1)

    for button in [row.pauseButton, row.cancelButton] {
        #expect(
            button.trackingAreas.contains {
                $0.owner === button && $0.options.contains(.mouseEnteredAndExited)
            })
        #expect(button.fill == nil)
        let entered = try #require(
            NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        button.mouseEntered(with: entered)
        #expect(button.isHovered)
        #expect(button.fill == HoverButton.hoverFill)
        button.highlight(true)
        #expect(button.fill == HoverButton.pressedFill)
        button.highlight(false)
        button.isEnabled = false
        #expect(button.fill == nil)
        button.isEnabled = true
        let exited = try #require(
            NSEvent.enterExitEvent(
                with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        button.mouseExited(with: exited)
        #expect(!button.isHovered)
        #expect(button.fill == nil)
    }
}

@MainActor @Test func aRowWithoutATotalShowsAMovingBar() throws {
    let fixture = Fixture()

    fixture.controller.show([snapshot(1, .preparing)])

    let row = try fixture.row(1)
    #expect(row.bar.isIndeterminate)
    #expect(row.detailLabel.stringValue == "Preparing…")
}

/// A queued operation, waiting for its lane, shows a dimmed bar that stands still, not one that
/// moves or fills like work going on (Dylan, 2026-10-26: "use a different style of loading
/// indicator for when multiple operations are waiting to queue").
@MainActor @Test func aQueuedRowShowsAStillDimmedBarAndAWorkingRowAMovingOrFillingOne() throws {
    let fixture = Fixture()
    let total = TreeSizeWalker.Total(bytes: 2_000_000, files: 4, isPartial: false)

    fixture.controller.show([
        snapshot(1, .preparing),
        snapshot(2, .queued),
        snapshot(3, .running, copied: CopyProgress(bytes: 500_000, files: 1), total: total),
    ])

    let preparing = try fixture.row(1).bar
    #expect(preparing.isIndeterminate)
    #expect(preparing.alphaValue == 1)
    #expect(preparing.accessibilityValueDescription() == nil)
    let queued = try fixture.row(2).bar
    #expect(!queued.isIndeterminate)
    #expect(queued.doubleValue == 0)
    #expect(queued.alphaValue == Opacity.dimmed)
    #expect(queued.accessibilityValueDescription() == "Waiting")
    let running = try fixture.row(3).bar
    #expect(!running.isIndeterminate)
    #expect(running.doubleValue == 0.25)
    #expect(running.alphaValue == 1)
    #expect(running.accessibilityValueDescription() == nil)

    fixture.controller.show([
        snapshot(2, .running, copied: CopyProgress(bytes: 500_000, files: 1), total: total)
    ])
    #expect(queued.alphaValue == 1)
    #expect(queued.accessibilityValueDescription() == nil)
}

/// The media times the moving cycles in `bar` count from.
@MainActor
private func cycleStarts(of bar: NSProgressIndicator) -> [CFTimeInterval] {
    IndeterminateBars.cycles(of: bar).map { layer, _, animation in
        layer.convertTime(animation.beginTime, to: nil)
    }
}

/// Moving bars started at different moments move in step (Dylan, 2026-10-26: "make sure the
/// progress indicators for those multiple items are synced"). The panel sits in a window that
/// is never shown, so each flush commits the animations as a shown one would.
@MainActor @Test func movingBarsStartedApartShareOneCycle() throws {
    let fixture = Fixture()
    let window = testWindow(size: NSSize(width: 400, height: 300), deferred: false)
    window.contentView = fixture.controller.view

    fixture.controller.show([snapshot(1, .preparing)])
    CATransaction.flush()
    fixture.controller.show([snapshot(1, .preparing), snapshot(2, .preparing)])
    CATransaction.flush()

    let first = cycleStarts(of: try fixture.row(1).bar)
    let second = cycleStarts(of: try fixture.row(2).bar)
    #expect(!first.isEmpty)
    #expect(first == second)
    #expect(first.allSatisfy { $0 == IndeterminateBars.epoch })

    // A wider panel lays the bars out again; they keep their cycle.
    window.setContentSize(NSSize(width: 600, height: 300))
    window.contentView?.layoutSubtreeIfNeeded()
    CATransaction.flush()
    #expect(cycleStarts(of: try fixture.row(1).bar) == first)
    #expect(cycleStarts(of: try fixture.row(2).bar) == first)
}

@MainActor @Test func pauseAndCancelSendThoseCallsForThatOperationID() throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running), snapshot(2, .running)])

    try fixture.row(2).pauseButton.performClick(nil)
    fixture.controller.show([snapshot(1, .running), snapshot(2, .paused)])
    try fixture.row(2).pauseButton.performClick(nil)
    try fixture.row(1).cancelButton.performClick(nil)

    let first = FileOperationQueue.ID(1)
    let second = FileOperationQueue.ID(2)
    #expect(fixture.log.calls == [.pause(second), .resume(second), .cancel(first)])
    #expect(try fixture.row(2).detailLabel.stringValue.hasPrefix("Paused"))
}

@MainActor @Test func aRowSetsItsButtonImagesOnlyWhenThePhaseChanges() throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running)])
    let row = try fixture.row(1)
    let pause = try #require(row.pauseButton.image)
    let cancel = try #require(row.cancelButton.image)

    fixture.controller.show([snapshot(1, .running, copied: CopyProgress(bytes: 10, files: 1))])
    #expect(row.pauseButton.image === pause)
    #expect(row.cancelButton.image === cancel)

    fixture.controller.show([snapshot(1, .paused)])
    #expect(row.pauseButton.image !== pause)
    #expect(row.cancelButton.image === cancel)
}

@MainActor @Test func aFinishedOperationLeavesThePanelAndAFailedOneShowsItsErrorWithThePath()
    throws
{
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running), snapshot(2, .running)])

    let denied = FileOperationError(reason: .permissionDenied, path: "/dst/b.mov", errno: 13)
    fixture.controller.show([snapshot(1, .done), snapshot(2, .failed, errors: [denied])])
    // A finished operation is in one snapshot, then leaves the list.
    fixture.controller.show([])

    #expect(fixture.controller.row(for: FileOperationQueue.ID(1)) == nil)
    let failed = try fixture.row(2)
    #expect(failed.detailLabel.stringValue.contains("/dst/b.mov"))
    #expect(failed.pauseButton.isHidden)
    #expect(fixture.log.attention == 1)

    failed.cancelButton.performClick(nil)

    #expect(fixture.controller.row(for: FileOperationQueue.ID(2)) == nil)
    #expect(fixture.log.calls.isEmpty)
}

/// A move to another volume that kept a source because it changed says so, naming it.
@MainActor @Test func aMoveThatKeptAChangedSourceSaysWhyInItsRow() throws {
    let fixture = Fixture()
    let changed = FileOperationError(reason: .changedDuringMove, path: "/src/a.mov", errno: nil)

    fixture.controller.show([
        snapshot(
            1, .failed, operation: .move(["/src/a.mov"], into: "/dst"), errors: [changed])
    ])

    #expect(
        try fixture.row(1).detailLabel.stringValue
            == "“/src/a.mov” changed while it was copied, so it was kept, and the copy may be "
            + "older.")
}

@MainActor @Test func aRefusedOperationSaysWhichPathIsInUse() throws {
    let fixture = Fixture()

    fixture.controller.show([
        snapshot(1, .refused(.inUse(path: "/src/a.mov")), operation: .trash(["/src/a.mov"]))
    ])

    #expect(try fixture.row(1).detailLabel.stringValue.contains("/src/a.mov"))
    #expect(fixture.log.attention == 1)
}

@MainActor @Test func aShortOperationNeverShowsThePanel() async throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }

    fixture.controller.show([snapshot(1, .done)])
    fixture.controller.show([])
    // The finish cancelled the wait, so no advance can end it.
    #expect(fixture.clock.waitingSleeps == 0)
    fixture.clock.advance(by: .seconds(2))

    #expect(fixture.log.attention == 0)
}

@MainActor @Test func anOperationRunningPastOneSecondShowsThePanel() async throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }

    fixture.clock.advance(by: .milliseconds(999))
    // The wait goes on, so the panel can't be asked for before the next advance.
    #expect(fixture.clock.waitingSleeps == 1)
    #expect(fixture.log.attention == 0)
    fixture.clock.advance(by: .milliseconds(1))

    await settle { fixture.log.attention == 1 }
}

/// An undo whose entry is dropped says so; one kept to try again once its drive is back doesn't.
@MainActor @Test func aDroppedUndoSaysSoInItsRow() throws {
    let fixture = Fixture()
    let record = OperationRecord(changes: [.moved(from: "/A/x", to: "/V/in/x")])
    let gone = FileOperationError(reason: .sourceGone, path: "/V", errno: ENOENT)

    fixture.controller.show([
        snapshot(
            1, .failed, operation: .undo(record, title: "Undo Move", isRetry: false), errors: [gone]
        ),
        snapshot(
            2, .failed, operation: .undo(record, title: "Undo Move", isRetry: true), errors: [gone]),
    ])

    #expect(try fixture.row(1).detailLabel.stringValue == "“/V” is gone.")
    #expect(
        try fixture.row(2).detailLabel.stringValue == "“/V” is gone. This undo is dropped.")
}

/// Puts the panel at the bottom of a view `width` wide, with nothing setting its height, as the
/// window does.
@MainActor
private func host(_ fixture: Fixture, width: CGFloat) -> NSView {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
    let panel = fixture.controller.view
    panel.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(panel)
    NSLayoutConstraint.activate([
        panel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        panel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        panel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    container.layoutSubtreeIfNeeded()
    return container
}

@MainActor @Test func thePanelIsAsTallAsItsRowsUpToTheCapThenScrolls() throws {
    let fixture = Fixture()
    let container = host(fixture, width: 600)
    let panel = fixture.controller.view

    fixture.controller.show([snapshot(1, .running)])
    container.layoutSubtreeIfNeeded()
    let rowHeight = try fixture.row(1).frame.height
    let oneRow = panel.frame.height
    #expect(rowHeight > 0)
    // The separator and the margin over the row, and the margin under it.
    let margins = 2 * Margin.standard
    #expect(oneRow > rowHeight + margins && oneRow <= rowHeight + margins + 2)

    fixture.controller.show([snapshot(1, .running), snapshot(2, .running)])
    container.layoutSubtreeIfNeeded()
    #expect(panel.frame.height == oneRow + rowHeight + Margin.standard)

    fixture.controller.show((1...20).map { snapshot($0, .running) })
    container.layoutSubtreeIfNeeded()
    #expect(panel.frame.height == OperationsViewController.maxHeight)
    let scroll = try #require(try fixture.row(1).enclosingScrollView)
    let document = try #require(scroll.documentView)
    #expect(document.frame.height > scroll.contentView.bounds.height)

    fixture.controller.show([snapshot(1, .running)])
    container.layoutSubtreeIfNeeded()
    #expect(panel.frame.height == oneRow)
}

@MainActor @Test func theEmptyPanelIsOneLineSayingSo() throws {
    let fixture = Fixture()
    let container = host(fixture, width: 600)
    let panel = fixture.controller.view

    #expect(!fixture.controller.emptyLabel.isHiddenOrHasHiddenAncestor)
    #expect(panel.frame.height > 0 && panel.frame.height < OperationsViewController.maxHeight)

    fixture.controller.show([snapshot(1, .running)])
    container.layoutSubtreeIfNeeded()
    #expect(fixture.controller.emptyLabel.isHiddenOrHasHiddenAncestor)
}

@MainActor @Test func aRowsBarFillsTheWidthBesideItsButtonsAndTracksResizes() throws {
    let fixture = Fixture()
    let container = host(fixture, width: 600)
    fixture.controller.show([snapshot(1, .running)])
    container.layoutSubtreeIfNeeded()
    let row = try fixture.row(1)

    func gap() -> CGFloat {
        let bar = row.convert(row.bar.bounds, from: row.bar)
        let pause = row.convert(row.pauseButton.bounds, from: row.pauseButton)
        return pause.minX - bar.maxX
    }
    let wide = row.bar.frame.width
    #expect(gap() <= 8)

    container.setFrameSize(NSSize(width: 400, height: 600))
    container.layoutSubtreeIfNeeded()
    #expect(row.bar.frame.width == wide - 200)
    #expect(gap() <= 8)
}

@MainActor @Test func aProgressTickLaysOutNothingAboveTheRow() throws {
    let fixture = Fixture()
    let container = host(fixture, width: 600)
    let total = TreeSizeWalker.Total(bytes: 2_000_000, files: 4, isPartial: false)
    fixture.controller.show([snapshot(1, .running, total: total)])
    container.layoutSubtreeIfNeeded()
    let panel = fixture.controller.view
    let height = panel.frame.height

    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 1_000_000, files: 2), total: total)
    ])

    #expect(!panel.needsLayout)
    #expect(!container.needsLayout)
    container.layoutSubtreeIfNeeded()
    #expect(panel.frame.height == height)
}

@MainActor @Test func thePanelSaysWhenItsLastRowLeavesAndNotBefore() throws {
    let fixture = Fixture()
    var emptied = 0
    fixture.controller.onEmptied = { emptied += 1 }
    fixture.controller.show([])
    #expect(emptied == 0)

    fixture.controller.show([snapshot(1, .running), snapshot(2, .running)])
    fixture.controller.show([snapshot(1, .done), snapshot(2, .running)])
    #expect(emptied == 0)
    fixture.controller.show([snapshot(2, .done)])
    #expect(emptied == 1)

    let denied = FileOperationError(reason: .permissionDenied, path: "/dst/b.mov", errno: 13)
    fixture.controller.show([snapshot(3, .failed, errors: [denied])])
    #expect(emptied == 1)
    fixture.controller.clear(FileOperationQueue.ID(3))
    #expect(emptied == 2)
}

@MainActor @Test func aRowsContentSitsAtTheSharedMargin() throws {
    let fixture = Fixture()
    let container = host(fixture, width: 600)
    fixture.controller.show([snapshot(1, .running)])
    container.layoutSubtreeIfNeeded()
    let row = try fixture.row(1)

    let bar = row.convert(row.bar.bounds, from: row.bar)
    let cancel = row.convert(row.cancelButton.bounds, from: row.cancelButton)
    #expect(bar.minX == Margin.standard)
    #expect(row.bounds.maxX - cancel.maxX == Margin.standard)
}

private let bigTotal = TreeSizeWalker.Total(bytes: 6_000_000_000, files: 700, isPartial: false)

@MainActor @Test func aCopyEstimatedToRunLongShowsThePanelBeforeTheDelay() throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running, total: bigTotal)])
    #expect(fixture.log.attention == 0)

    // 100 MB a second leaves about a minute to go.
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 10_000_000, files: 1), total: bigTotal)
    ])
    #expect(fixture.log.attention == 1)

    // It asks once, not with every tick.
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 20_000_000, files: 2), total: bigTotal)
    ])
    #expect(fixture.log.attention == 1)
}

@MainActor @Test func aBigCopyThatGoesFastNeverShowsThePanel() async throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running, total: bigTotal)])
    await settle { fixture.clock.waitingSleeps == 1 }

    // A clone on one volume: nearly all of it in the first tick.
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([
        snapshot(
            1, .running, copied: CopyProgress(bytes: 5_500_000_000, files: 600), total: bigTotal)
    ])
    fixture.controller.show([snapshot(1, .done)])
    fixture.controller.show([])
    // The finish cancelled the wait, so no advance can end it.
    #expect(fixture.clock.waitingSleeps == 0)
    fixture.clock.advance(by: .seconds(2))

    #expect(fixture.log.attention == 0)
}

@MainActor @Test func anOperationAsksOnceSoAClosedPanelStaysClosed() async throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }
    fixture.clock.advance(by: .seconds(1))
    await settle { fixture.log.attention == 1 }

    // The user closes the panel; the operation goes on ticking.
    fixture.controller.show([snapshot(1, .running)])
    fixture.clock.advance(by: .seconds(1))
    try await waitOutQuietPeriod()
    #expect(fixture.clock.waitingSleeps == 0)
    #expect(fixture.log.attention == 1)

    // Another operation still asks.
    fixture.controller.show([snapshot(1, .running), snapshot(2, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }
    fixture.clock.advance(by: .seconds(1))
    await settle { fixture.log.attention == 2 }
}

@MainActor @Test func anEarlyAskReplacesTheOneSecondWait() async throws {
    let fixture = Fixture()
    fixture.controller.show([snapshot(1, .running, total: bigTotal)])
    await settle { fixture.clock.waitingSleeps == 1 }
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 10_000_000, files: 1), total: bigTotal)
    ])
    #expect(fixture.log.attention == 1)
    // The ask cancelled the one-second wait, so no advance can end it.
    #expect(fixture.clock.waitingSleeps == 0)

    fixture.clock.advance(by: .seconds(1))
    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 20_000_000, files: 2), total: bigTotal)
    ])
    #expect(fixture.log.attention == 1)
}

/// Shows a running copy of `total` bytes at the clock's time zero and then, 100 ms later, with
/// `copied` of them done.
@MainActor private func showTick(
    _ fixture: Fixture, copied: Int64, of total: Int64, phase: OperationState.Phase = .running
) {
    let total = TreeSizeWalker.Total(bytes: total, files: 1, isPartial: false)
    fixture.controller.show([snapshot(1, .running, total: total)])
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([
        snapshot(1, phase, copied: CopyProgress(bytes: copied, files: 0), total: total)
    ])
}

@MainActor @Test func aCopyEstimatedJustUnderTwoSecondsWaits() {
    let fixture = Fixture()
    // 1 GB a second, 1.9 s to go.
    showTick(fixture, copied: 100_000_000, of: 2_000_000_000)

    #expect(fixture.log.attention == 0)
}

@MainActor @Test func aCopyEstimatedJustOverTwoSecondsAsks() {
    let fixture = Fixture()
    // 1 GB a second, 2.1 s to go.
    showTick(fixture, copied: 100_000_000, of: 2_200_000_000)

    #expect(fixture.log.attention == 1)
}

@MainActor @Test func aTickWithNoBytesMovedAsksNothing() {
    let fixture = Fixture()
    showTick(fixture, copied: 0, of: 6_000_000_000)
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([snapshot(1, .running, total: bigTotal)])

    #expect(fixture.log.attention == 0)
}

@MainActor @Test func aPauseStartsTheSamplingOver() {
    let fixture = Fixture()
    // Paused 100 ms in with 10 MB done: no rate is read across the pause.
    showTick(fixture, copied: 10_000_000, of: 6_000_000_000, phase: .paused)
    #expect(fixture.log.attention == 0)

    // Resumed, it copies the rest at once.
    fixture.clock.advance(by: .milliseconds(500))
    fixture.controller.show([
        snapshot(1, .running, copied: CopyProgress(bytes: 10_000_000, files: 0), total: bigTotal)
    ])
    fixture.clock.advance(by: .milliseconds(100))
    fixture.controller.show([
        snapshot(
            1, .running, copied: CopyProgress(bytes: 5_900_000_000, files: 0), total: bigTotal)
    ])
    #expect(fixture.log.attention == 0)
}

// MARK: - Runs of the user's commands (docs/decisions/0141-config-commands.md)

private func commandRun(_ id: Int, _ phase: CommandRuns.Phase) -> CommandRuns.Run {
    CommandRuns.Run(id: CommandRuns.ID(value: id), title: "Pull", workspace: nil, phase: phase)
}

private let exited = CommandRuns.Phase.failed(
    CommandRuns.Failure(reason: "exited with status 1", errors: "fatal: no remote"))

@MainActor @Test func aCommandRunStillGoingAfterTheDelayAsksToBeShownOnce() async throws {
    let fixture = Fixture()
    fixture.controller.show(commandRuns: [commandRun(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }

    fixture.clock.advance(by: OperationsViewController.attentionDelay - .milliseconds(1))
    #expect(fixture.log.attention == 0)
    fixture.clock.advance(by: .milliseconds(1))
    await settle { fixture.log.attention == 1 }

    // Shown again while it runs, it starts no second wait.
    fixture.controller.show(commandRuns: [commandRun(1, .running)])
    fixture.controller.show(commandRuns: [commandRun(1, .stopping)])
    #expect(fixture.clock.waitingSleeps == 0)
    #expect(fixture.log.attention == 1)
}

@MainActor @Test func aCommandRunThatEndsBeforeTheDelayNeverAsks() async throws {
    let fixture = Fixture()
    fixture.controller.show(commandRuns: [commandRun(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }

    fixture.controller.show(commandRuns: [])

    await settle { fixture.clock.waitingSleeps == 0 }
    fixture.clock.advance(by: OperationsViewController.attentionDelay)
    #expect(fixture.log.attention == 0)
    #expect(fixture.controller.isEmpty)
}

@MainActor @Test func aFailedCommandRunAsksOnceAndKeepsItsRow() throws {
    let fixture = Fixture()

    fixture.controller.show(commandRuns: [commandRun(1, exited)])
    fixture.controller.show(commandRuns: [commandRun(1, exited)])

    #expect(fixture.log.attention == 1)
    let row = try #require(fixture.controller.commandRow(for: CommandRuns.ID(value: 1)))
    #expect(row.titleLabel.stringValue == "“Pull” exited with status 1")
    #expect(row.detailLabel.stringValue == "fatal: no remote")
    #expect(row.stopButton.accessibilityLabel() == "Clear")
}

/// A stopped run whose work may go on, as a Quick Action's, says so and keeps its row until
/// it is cleared (docs/decisions/0147-quick-actions.md).
@MainActor @Test func aStoppedRunWhoseWorkMayOutliveItSaysTheWorkMayStillFinish() throws {
    let fixture = Fixture()

    fixture.controller.show(commandRuns: [commandRun(1, .stopped)])

    let row = try #require(fixture.controller.commandRow(for: CommandRuns.ID(value: 1)))
    #expect(row.titleLabel.stringValue == "Stopped waiting for “Pull”")
    #expect(row.detailLabel.stringValue == "It may still finish.")
    #expect(row.detailLabel.stringValue == CommandRunRowView.mayStillFinish)
    #expect(row.bar.isHidden)
    #expect(row.stopButton.isEnabled)
    #expect(row.stopButton.accessibilityLabel() == "Clear")
    #expect(fixture.log.attention == 0)
}

/// A run stopped within `attentionDelay` doesn't bring the panel up: the user stopped it from
/// the panel, and its row stays (docs/decisions/0147-quick-actions.md).
@MainActor @Test func aCommandRunStoppedBeforeTheDelayNeverAsks() async throws {
    let fixture = Fixture()
    fixture.controller.show(commandRuns: [commandRun(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }

    fixture.controller.show(commandRuns: [commandRun(1, .stopped)])

    await settle { fixture.clock.waitingSleeps == 0 }
    fixture.clock.advance(by: OperationsViewController.attentionDelay)
    #expect(fixture.log.attention == 0)
}

/// The arguments of a run that ends `stopped` or `failed`, and whether the test stops it.
private let endedRuns: [(arguments: [String], stops: Bool)] = [
    (["/bin/sleep", "600"], true), (["/usr/bin/false"], false),
]

/// Clear on a stopped or failed run's row takes the run out of the app's runs, through the
/// panel's real route to them.
@MainActor @Test(arguments: endedRuns)
func clearOnAnEndedRunsRowClearsTheRun(arguments: [String], stops: Bool) async throws {
    let folder = try TemporaryFolder("OperationsViewControllerTests")
    let runs = CommandRuns(searchPath: .fixed(""), clock: ManualClock())
    let fixture = Fixture(commandRuns: runs)
    let id = runs.start(
        title: "Run", arguments: arguments, in: folder.url.path, workspace: nil,
        outlivesStop: true)
    if stops {
        await settle { runs.process(of: id) != nil }
        runs.stop(id)
    }
    if let task = runs.task(of: id) { _ = await bounded(task) }
    let phase = try #require(runs.runs.first?.phase)
    #expect(stops ? phase == .stopped : CommandRunRowView.isFailed(phase))
    fixture.controller.show(commandRuns: runs.runs)
    let row = try #require(fixture.controller.commandRow(for: id))

    row.stopButton.performClick(nil)

    #expect(runs.runs.isEmpty)
}

/// A run that brought the panel up by running long asks again when it fails, so the failure
/// shows even if the user closed the panel meanwhile.
@MainActor @Test func aCommandRunThatAskedWhileRunningAsksAgainWhenItFails() async throws {
    let fixture = Fixture()
    fixture.controller.show(commandRuns: [commandRun(1, .running)])
    await settle { fixture.clock.waitingSleeps == 1 }
    fixture.clock.advance(by: OperationsViewController.attentionDelay)
    await settle { fixture.log.attention == 1 }

    fixture.controller.show(commandRuns: [commandRun(1, exited)])
    fixture.controller.show(commandRuns: [commandRun(1, exited)])

    #expect(fixture.log.attention == 2)
}
