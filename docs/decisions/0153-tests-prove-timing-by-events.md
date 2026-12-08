# 0153. Tests prove timing by a clock or an event, and the disk-bound suites stay in the parallel run

- **Date:** 2026-12-08
- **Status:** accepted
- **Amends:** [0064](0064-serial-interface-tests.md): the disk-bound suites outside
  `InterfaceTests` don't join it in the serial pass

## Context

TS.2. In a parallel run, `cancelAll` took from 30 ms to 800 ms within one run, dozens of fast
tests reported about 10 s, and four tests that bounded real time each failed once:
`cancelAllFinishesAtOnce`'s callers (fixed in 146dfde),
`FileEventStreamTests.stopSilencesTheStream`,
`StallWatchdogTests.blockUnderTheThresholdIsNotReported` and
`aFlushWritesAnInsertStartedJustBeforeIt`. A sample 12 s into such a run showed all 15
cooperative threads in the bodies of disk-bound tests (`FileCopierTests`, `TrasherTests`,
`FileOperationQueueDiskTests`, `FileMoverTests`, `UndoHistoryDiskImageTests`), which suggested
those bodies hold the pool and should either move their blocking work to `BlockingCallThread`
or run serialized, as `InterfaceTests` do.

Separately, interface tests that asked the listing's delegate for row 0's cell after a `settle`
that timed out hit its `preconditionFailure` (`ListingViewController.swift`, "no cell for
column"), which ended the test process.

### Measurement (M1 Max, 10 cores, macOS 27.2, 2026-12-08)

`./scripts/test --skip InterfaceTests`, with a probe test that for 40 s started a
`Task.detached` from a thread of its own every 10 ms and timed how long the task took to start.
Configuration B also skipped the five suites, which is as much as either remedy could gain.
Another builder was running tests on the Mac at the same time: load averages were 11 to 23 on
10 cores throughout, so the numbers are of a loaded machine, which is when the tests failed. Each
configuration ran twice, and the two differ by less than one run differs from the next, so a
small effect would not show.

| Run | Tests | Task start p50 | p99 | max | starts over 100 ms | tests reporting over 5 s | wall |
|---|---|---|---|---|---|---|---|
| A1, all | 2094 | 0.01 ms | 23 ms | 760 ms | 5 | 661 | 52.7 s |
| A2, all | 2094 | 0.02 ms | 19 ms | 791 ms | 3 | 635 | 51.8 s |
| B1, five skipped | 2033 | 0.03 ms | 17 ms | 1083 ms | 3 | 638 | 40.1 s |
| B2, five skipped | 2033 | 0.02 ms | 19 ms | 3019 ms | 6 | 932 | 41.1 s |

B's wall time is the probe's 40 s. Without the probe: everything but `InterfaceTests` took
47.7 s, everything but those and the five suites 17.8 s, and the five suites alone 37.1 s, of
which `UndoHistoryDiskImageTests` took 37.1 s (47.5 s in the full run), `FileCopierTests`
19.9 s, `FileOperationQueueDiskTests` 10.3 s, `TrasherTests` 7.9 s and `FileMoverTests` 7.1 s.
Each suite is `.serialized` already, so together they hold at most five threads at a time.

## Decision

- **No test's result depends on how long the pool or the scheduler takes.** Each of the four
  proves its point by an injected clock or by an event:
  - `cancelAllFinishesAtOnce`'s callers hold their operation back until after the call, so a
    cancel-all that waited for it runs into a 30 s deadline (146dfde).
  - `blockUnderTheThresholdIsNotReported` moves a `ManualClock` 30 ms inside the pass; the
    watchdog takes `now`, defaulting to the continuous clock.
  - `stopSilencesTheStream` looks only for the file written after the stop: the folder's own
    creation can arrive before a late stop. A second stream started after the stop must name
    the file first, so the write did make an event.
  - `aFlushWritesAnInsertStartedJustBeforeIt` gives the flush a deadline on a `ManualClock`
    that is never moved.
- **A missing row fails the test, not the process.** Tests ask
  `ListingViewController.cell(row:column:)`, which requires the row before calling the
  delegate.
- **The disk-bound suites stay in the parallel pass, as they are.** Skipping them entirely left
  the time to start a task the same (p99 17 to 19 ms against 19 to 23 ms) and stalls of up to
  3 s still happened, so moving their work off the pool or out of the run would not remove what
  slows the other tests: the machine's load. Serializing them after the parallel pass would add
  their own time, about 37 s, to every run.

## Alternatives considered

- **Move the blocking work in those test bodies to `BlockingCallThread`** — rejected: the pool
  wasn't measurably freer without them, and it would add a thread per call to the hundreds a
  run already starts.
- **Run them in the serial pass with `InterfaceTests`** — rejected: no gain to measure, and the
  run gets longer by their time.
- **Longer real-time bounds** — rejected for the reason 0064 gives: they still fail under
  heavier load.
- **Make `settle` throw on a timeout** — rejected: it changes hundreds of call sites for the one
  shape that traps; other waits that time out fail at their next `#require` or `#expect`.

## Consequences

- The run's wall time is set by `UndoHistoryDiskImageTests`, 37 to 47 s against 18 s for the
  rest of the parallel pass. Splitting that suite would shorten every run; it isn't done here.
- `busyBlockIsReportedOnceWithItsStack` and `everyStallFrom60To200MillisecondsIsReported` still
  busy-wait in real time: the first needs a real stack captured during the pass, and both can
  count an extra stall if an empty pass is kept off a core for 50 ms. Neither has been seen
  failing.
- A cancel-all test that fails waits out its 30 s deadline.
