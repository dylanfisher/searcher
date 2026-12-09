import Base
import BrowserTestSupport
import Darwin
import Foundation
import TestSupport
import Testing

@testable import Browser

/// An executable shell script named `name` in `folder` that runs `body`.
@discardableResult
private func script(_ name: String, _ body: String, in folder: URL) throws -> URL {
    let url = folder.appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// Whether a process with `pid` exists, a zombie included.
private func exists(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno != ESRCH
}

/// Waits for run `id` of `runs` to end.
@MainActor
private func end(of id: CommandRuns.ID, in runs: CommandRuns) async {
    guard let task = runs.task(of: id) else { return }
    _ = await bounded(task)
}

/// A folder for a test of runs, with `bin` and `work` folders in it.
private struct RunFolder {
    let folder: TemporaryFolder
    var bin: URL { folder.url.appending(path: "bin") }
    var work: URL { folder.url.appending(path: "work") }

    init() throws {
        folder = try TemporaryFolder("CommandRunsTests")
        try makeFolder(bin)
        try makeFolder(work)
    }
}

@MainActor @Test func aProgramIsFoundInTheLoginShellsPathAndRunsInTheFolder() async throws {
    let folder = try RunFolder()
    // Stands in for the login shell: what a startup file prints first, then the command `-c`
    // gives, with a PATH of its own.
    let shell = try script(
        "shell",
        """
        echo "Last login: today"
        echo "$1" >> "\(folder.folder.url.path)/shell-args"
        PATH="/nowhere:\(folder.bin.path)" exec /bin/sh -c "$3"
        """, in: folder.folder.url)
    try script(
        "cc1-mark", #"printf '%s|' "$@" > ran-here; printf '%s' "$PATH" > path-here"#,
        in: folder.bin)
    let runs = CommandRuns(searchPath: .loginShell(shell))

    let first = runs.start(
        title: "Mark", arguments: ["cc1-mark", "a b", "c"], in: folder.work.path, workspace: nil)
    await end(of: first, in: runs)
    let second = runs.start(
        title: "Mark", arguments: ["cc1-mark", "d"], in: folder.work.path, workspace: nil)
    await end(of: second, in: runs)

    #expect(runs.runs.isEmpty)
    let ran = try String(contentsOf: folder.work.appending(path: "ran-here"), encoding: .utf8)
    #expect(ran == "d|")
    let path = try String(contentsOf: folder.work.appending(path: "path-here"), encoding: .utf8)
    #expect(path == "/nowhere:\(folder.bin.path)")
    // Read once, as a login shell.
    let args = try String(
        contentsOf: folder.folder.url.appending(path: "shell-args"), encoding: .utf8)
    #expect(args == "-l\n")
}

@MainActor @Test func aProgramNotInThePathFailsNamingItAndThePath() async throws {
    let folder = try RunFolder()
    let runs = CommandRuns(searchPath: .fixed("/a:\(folder.bin.path)"))

    let id = runs.start(
        title: "Nope", arguments: ["cc1-nope"], in: folder.work.path, workspace: nil)
    await end(of: id, in: runs)

    #expect(
        runs.runs.map(\.phase) == [
            .failed(
                CommandRuns.Failure(
                    reason: "\"cc1-nope\" isn't in the PATH: /a:\(folder.bin.path)", errors: ""))
        ])
}

@MainActor @Test func aFailingCommandKeepsItsStatusAndTheEndOfItsErrors() async throws {
    let folder = try RunFolder()
    let failing = try script(
        "fail",
        "for n in 1 2 3 4 5 6 7 8; do echo \"line $n\" >&2; done; echo out; exit 3",
        in: folder.bin)
    let runs = CommandRuns(searchPath: .fixed(""))

    let id = runs.start(
        title: "Fail", arguments: [failing.path], in: folder.work.path, workspace: nil)
    await end(of: id, in: runs)

    let errors = (3...8).map { "line \($0)" }.joined(separator: "\n")
    #expect(
        runs.runs.map(\.phase) == [
            .failed(CommandRuns.Failure(reason: "exited with status 3", errors: errors))
        ])
    runs.clear(id)
    #expect(runs.runs.isEmpty)
}

@MainActor @Test func aProgramPathThatIsntThereFails() async throws {
    let folder = try RunFolder()
    let runs = CommandRuns(searchPath: .fixed(""))
    let missing = folder.bin.appending(path: "missing").path

    let id = runs.start(title: "Gone", arguments: [missing], in: folder.work.path, workspace: nil)
    await end(of: id, in: runs)

    #expect(
        runs.runs.map(\.phase) == [
            .failed(CommandRuns.Failure(reason: "\(missing) isn't there", errors: ""))
        ])
}

@MainActor @Test func aRunIsListedWhileItRunsAndLeavesWhenItEndsWell() async throws {
    let folder = try RunFolder()
    let runs = CommandRuns(searchPath: .fixed("/usr/bin:/bin"))
    let workspace = UUID()

    let id = runs.start(
        title: "Yes", arguments: ["true"], in: folder.work.path, workspace: workspace)

    #expect(
        runs.runs == [CommandRuns.Run(id: id, title: "Yes", workspace: workspace, phase: .running)])
    await end(of: id, in: runs)
    #expect(runs.runs.isEmpty)
}

@MainActor @Test func stopEndsALongRunWhichIsReapedAndLeaves() async throws {
    let folder = try RunFolder()
    let clock = ManualClock()
    let runs = CommandRuns(searchPath: .fixed(""), clock: clock)

    let id = runs.start(
        title: "Sleep", arguments: ["/bin/sleep", "600"], in: folder.work.path, workspace: nil)
    await settle { runs.process(of: id) != nil }
    let pid = try #require(runs.process(of: id)).pid
    #expect(exists(pid))

    runs.stop(id)
    #expect(runs.runs.map(\.phase) == [.stopping])
    await end(of: id, in: runs)

    #expect(runs.runs.isEmpty)
    #expect(!exists(pid))
}

/// A program that hands its work to a process outside the run, as `automator` hands a
/// workflow to Automator's runner, may leave that work going when it is stopped: the run stays,
/// stopped, until it is cleared, rather than leaving as if the work had ended
/// (docs/decisions/0147-quick-actions.md).
@MainActor @Test func aStoppedRunWhoseWorkMayOutliveItStaysUntilCleared() async throws {
    let folder = try RunFolder()
    let runs = CommandRuns(searchPath: .fixed(""), clock: ManualClock())

    let id = runs.start(
        title: "Sleep", arguments: ["/bin/sleep", "600"], in: folder.work.path, workspace: nil,
        outlivesStop: true)
    #expect(runs.runs.map(\.outlivesStop) == [true])
    await settle { runs.process(of: id) != nil }
    runs.stop(id)
    #expect(runs.runs.map(\.phase) == [.stopping])
    await end(of: id, in: runs)

    #expect(runs.runs.map(\.phase) == [.stopped])
    runs.stop(id)
    #expect(runs.runs.map(\.phase) == [.stopped])
    runs.clear(id)
    #expect(runs.runs.isEmpty)
}

@MainActor @Test func stopKillsARunThatIgnoresItTwoSecondsLater() async throws {
    let folder = try RunFolder()
    let clock = ManualClock()
    let stubborn = try script(
        "stubborn", "trap '' TERM\necho ready\nexec /bin/sleep 600", in: folder.bin)
    let runs = CommandRuns(searchPath: .fixed(""), clock: clock)

    let id = runs.start(
        title: "Stubborn", arguments: [stubborn.path], in: folder.work.path, workspace: nil)
    await settle { runs.process(of: id) != nil }
    let process = try #require(runs.process(of: id))
    // Until the trap is set, a TERM would end it.
    await settle { process.bytesRead.output == 6 }
    runs.stop(id)
    await settle { clock.waitingSleeps == 1 }
    clock.advance(by: CommandRuns.killDelay)
    await end(of: id, in: runs)

    #expect(runs.runs.isEmpty)
    #expect(!exists(process.pid))
}

@MainActor @Test func aLoginShellThatDoesntAnswerFailsTheRun() async throws {
    let folder = try RunFolder()
    let clock = ManualClock()
    let shell = try script("shell", "exec sleep 600", in: folder.folder.url)
    let runs = CommandRuns(searchPath: .loginShell(shell), clock: clock)

    let id = runs.start(title: "Any", arguments: ["ls"], in: folder.work.path, workspace: nil)
    await settle { clock.waitingSleeps == 1 }
    clock.advance(by: CommandRuns.pathTimeout)
    await end(of: id, in: runs)

    #expect(
        runs.runs.map(\.phase) == [
            .failed(
                CommandRuns.Failure(
                    reason: "couldn't read the PATH from \(shell.path): it didn't answer",
                    errors: ""))
        ])
}

@MainActor @Test func handingOverMovesAClosedWindowsRuns() async throws {
    let folder = try RunFolder()
    let runs = CommandRuns(searchPath: .fixed(""))
    let closed = UUID()
    let heir = UUID()
    let id = runs.start(
        title: "Sleep", arguments: ["/bin/sleep", "600"], in: folder.work.path, workspace: closed)

    runs.handOver(from: closed, to: heir)

    #expect(runs.runs.map(\.workspace) == [heir])
    runs.stop(id)
    await end(of: id, in: runs)
}

@MainActor @Test func aLoginShellThatLeavesItsOutputHeldOpenStillTimesOut() async throws {
    let folder = try RunFolder()
    let clock = ManualClock()
    let sleeper = folder.folder.url.appending(path: "sleeper")
    // Exits at once, leaving a program in the background that holds its output open.
    let shell = try script(
        "shell", "/bin/sleep 600 &\necho $! > \"\(sleeper.path)\"\nexit 0", in: folder.folder.url)
    let runs = CommandRuns(searchPath: .loginShell(shell), clock: clock)
    defer {
        if let text = try? String(contentsOf: sleeper, encoding: .utf8),
            let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            kill(pid, SIGKILL)
        }
    }

    let id = runs.start(title: "Any", arguments: ["ls"], in: folder.work.path, workspace: nil)
    await settle { clock.waitingSleeps == 1 }
    await settle { FileManager.default.fileExists(atPath: sleeper.path) }
    clock.advance(by: CommandRuns.pathTimeout)
    await end(of: id, in: runs)

    let text = try String(contentsOf: sleeper, encoding: .utf8)
    let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    #expect(exists(pid), "the program holding the output open still runs")
    #expect(
        runs.runs.map(\.phase) == [
            .failed(
                CommandRuns.Failure(
                    reason: "couldn't read the PATH from \(shell.path): it didn't answer",
                    errors: ""))
        ])
}

@MainActor @Test func stopWhileThePathIsReadEndsTheRunAtOnce() async throws {
    let folder = try RunFolder()
    let clock = ManualClock()
    let shell = try script("shell", "exec /bin/sleep 600", in: folder.folder.url)
    let runs = CommandRuns(searchPath: .loginShell(shell), clock: clock)

    let id = runs.start(title: "Any", arguments: ["ls"], in: folder.work.path, workspace: nil)
    await settle { clock.waitingSleeps == 1 }
    runs.stop(id)

    #expect(runs.runs.isEmpty)
    // The read ends at its time, and the run starts nothing.
    clock.advance(by: CommandRuns.pathTimeout)
    await end(of: id, in: runs)
    #expect(runs.runs.isEmpty)
}

@MainActor @Test func aFailedPathReadIsTriedAgainByTheNextRun() async throws {
    let folder = try RunFolder()
    let tried = folder.folder.url.appending(path: "tried")
    // Fails the first time it is asked, and answers after.
    let shell = try script(
        "shell",
        """
        if [ -e "\(tried.path)" ]; then exec /bin/sh -c "$3"; fi
        touch "\(tried.path)"
        echo 'no profile' >&2
        exit 1
        """, in: folder.folder.url)
    let runs = CommandRuns(searchPath: .loginShell(shell))

    let first = runs.start(title: "One", arguments: ["true"], in: folder.work.path, workspace: nil)
    await end(of: first, in: runs)
    let second = runs.start(
        title: "Two", arguments: ["true"], in: folder.work.path, workspace: nil)
    await end(of: second, in: runs)

    #expect(runs.runs.map(\.id) == [first])
    #expect(
        runs.runs.map(\.phase) == [
            .failed(
                CommandRuns.Failure(
                    reason: "couldn't read the PATH from \(shell.path): it exited with status 1",
                    errors: "no profile"))
        ])
}

@MainActor @Test func aFolderThatIsntThereIsNamed() async throws {
    let folder = try RunFolder()
    let runs = CommandRuns(searchPath: .fixed("/usr/bin:/bin"))
    let gone = folder.work.appending(path: "gone").path

    let id = runs.start(title: "Yes", arguments: ["true"], in: gone, workspace: nil)
    await end(of: id, in: runs)

    #expect(
        runs.runs.map(\.phase) == [
            .failed(CommandRuns.Failure(reason: "the folder \(gone) isn't there", errors: ""))
        ])
}

@MainActor @Test func aScriptWhoseInterpreterIsntThereNamesIt() async throws {
    let folder = try RunFolder()
    let url = folder.bin.appending(path: "orphan")
    try Data("#!/nonexistent/cc1-interp -x\necho hi\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    let runs = CommandRuns(searchPath: .fixed(""))

    let id = runs.start(
        title: "Orphan", arguments: [url.path], in: folder.work.path, workspace: nil)
    await end(of: id, in: runs)

    #expect(
        runs.runs.map(\.phase) == [
            .failed(
                CommandRuns.Failure(
                    reason: "\(url.path) runs /nonexistent/cc1-interp, which isn't there",
                    errors: ""))
        ])
}
