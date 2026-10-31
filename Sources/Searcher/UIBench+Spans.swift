import AppKit
import Base
import Browser
import Interface
import os

extension UIBench {
    /// Navigates the pane to `path` and times it to the frame with the first rows: its cached
    /// rows when `cached`, which fails when the folder's own rows come first. `others` are
    /// navigated there first, in the same pass, so their loads are asked before the pane's.
    func open(
        _ path: String, _ name: StaticString, cached: Bool = false, others: [Pane] = []
    ) async throws -> Double {
        try requireVisible()
        let pane = try requirePane()
        let window = try requireWindow()
        let start = FrameCommitTimer.now
        let interval = begin(name)
        let shown: Result<Double, Failure> = await withCheckedContinuation { continuation in
            whenShown = { [self] pane in
                let listing: Listing
                switch pane.state {
                case .loading, .slow:
                    return false
                case .partial(let rows), .loaded(let rows):
                    guard !cached else {
                        continuation.resume(
                            returning: .failure(
                                Failure(
                                    "\(path) showed its own rows before cached ones: it isn't on a "
                                        + "network volume, or the cache didn't keep it")))
                        return true
                    }
                    listing = rows
                case .cachedRefreshing(let rows, _):
                    guard cached else {
                        preconditionFailure(
                            "only the revisit scenario's listing service has a cache")
                    }
                    listing = rows
                case .offline, .denied, .failed, .notConnected, .serverListed:
                    continuation.resume(
                        returning: .failure(Self.failure(of: pane.state, at: path)))
                    return true
                }
                guard listing.count > 0 else {
                    continuation.resume(
                        returning: .failure(Failure("\(path) is empty, so no rows were timed")))
                    return true
                }
                timeFrame(from: start, in: window, name, interval) {
                    continuation.resume(returning: .success($0))
                }
                return true
            }
            for other in others {
                other.navigate(to: Location(path: path))
            }
            pane.navigate(to: Location(path: path))
        }
        return try shown.get()
    }

    /// The time from `start` to the commit of the window's next drawn frame, ending `interval`
    /// there.
    func frame(
        from start: TimeInterval, _ name: StaticString, _ interval: OSSignpostIntervalState
    ) async throws -> Double {
        let window = try requireWindow()
        return await withCheckedContinuation { continuation in
            timeFrame(from: start, in: window, name, interval) {
                continuation.resume(returning: $0)
            }
        }
    }

    /// Starts timing the frame now, in the pass that made the change.
    func timeFrame(
        from start: TimeInterval, in window: NSWindow, _ name: StaticString,
        _ interval: OSSignpostIntervalState, _ done: @escaping @MainActor (Double) -> Void
    ) {
        FrameCommitTimer.time(from: start, in: window) { [self] elapsed in
            signposter.endInterval(name, interval)
            spans.append(TimedSpan(name: "\(name)", start: spanStart, end: .now))
            done(Self.milliseconds(elapsed))
        }
    }

    /// Starts the signpost interval for a span and notes when it started, to file stalls by.
    func begin(_ name: StaticString) -> OSSignpostIntervalState {
        spanStart = .now
        return signposter.beginInterval(name)
    }

    func paneShown() {
        guard let check = whenShown, let pane = controller?.paneViewController.pane else { return }
        if check(pane) { whenShown = nil }
    }

    /// Waits until the window has drawn everything it needed to.
    func waitUntilDrawn() async throws {
        let window = try requireWindow()
        await withCheckedContinuation { continuation in
            FrameCommitTimer.time(from: FrameCommitTimer.now, in: window) { _ in
                continuation.resume()
            }
        }
    }

    /// Waits for `target`, else the window's pane, to hold its complete listing.
    func waitUntilLoaded(_ target: Pane? = nil) async throws {
        let pane = try target ?? requirePane()
        try await poll(
            timeout: .seconds(30), every: .milliseconds(5),
            failure: "\(pane.location.folderPath) did not finish loading in 30 s"
        ) {
            switch pane.state {
            case .loaded: return true
            case .denied, .failed, .offline, .notConnected, .serverListed:
                throw Self.failure(of: pane.state, at: pane.location.folderPath)
            case .loading, .partial, .cachedRefreshing, .slow: return false
            }
        }
    }

    /// Waits for `trail` to show `count` columns, as it does once the keys pause for
    /// `ColumnTrail.openDelay`.
    func waitForColumns(_ count: Int, in trail: ColumnTrail) async throws {
        try await poll(
            timeout: .seconds(30), every: .milliseconds(5),
            failure: "column view did not reach \(count) columns in 30 s: "
                + "\(trail.columns.map(\.pane.location.folderPath))"
        ) { trail.columns.count == count }
    }

    /// Waits for `target`, else the window's pane, to finish naming or resolving a selection off
    /// the main thread.
    func waitUntilSettled(_ target: Pane? = nil) async throws {
        let pane = try target ?? requirePane()
        try await poll(
            timeout: .seconds(30), every: .milliseconds(5),
            failure: "the selection did not settle in 30 s: \(pane.selection)"
        ) { pane.selection.isSettled }
    }
}
