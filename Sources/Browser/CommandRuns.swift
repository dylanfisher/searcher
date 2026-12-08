import Base
import Darwin
import Foundation

/// The runs of the user's commands (`UserCommand`), for the app: each one a program started with
/// no shell in a pane's folder, at once, beside the file operations and any other run, and
/// listed by the window that started it until it ends. A run that ends well leaves the list; a
/// run that fails, to start or with a status or a signal, stays with why until it is cleared; a
/// run the user stops leaves it once its process has ended. Nothing is undone: a command does
/// what its program does (docs/decisions/0141-config-commands.md).
///
/// Each program is started and waited for on `BlockingCallThread`s as a `ChildProcess`, so it
/// is always reaped (docs/decisions/0115-server-shares.md, "The subprocess, exactly"). Only the
/// list lives on the main actor.
@MainActor
public final class CommandRuns {
    /// How long a stopped run has to end before it is killed.
    public nonisolated static let killDelay: Duration = .seconds(2)
    /// How long reading the login shell's `PATH` may take before the shell is stopped.
    public nonisolated static let pathTimeout: Duration = .seconds(10)
    /// The most of a run's stderr kept, from its end.
    nonisolated static let errorsKept = 4096
    /// The most lines of stderr a failure shows, from its end.
    nonisolated static let errorLines = 6

    /// Where a program named without a `/` is looked for.
    public enum SearchPath: Sendable {
        /// The `PATH` the shell at the URL has as a login shell, or the user's own login shell
        /// for nil, read at the first run that needs it and kept once a read succeeds: an app
        /// started from the Finder gets launchd's short `PATH`, which has none of Homebrew's
        /// folders.
        case loginShell(URL?)
        /// This `PATH`, as a test gives it.
        case fixed(String)
    }

    /// One run's place in the list.
    public struct ID: Hashable, Sendable, CustomStringConvertible {
        let value: Int
        public var description: String { "command run \(value)" }
    }

    /// Why a run failed: a reason, such as "exited with status 1", and the end of what the
    /// program wrote to stderr, empty when it wrote nothing.
    public struct Failure: Error, Equatable, Sendable {
        public let reason: String
        public let errors: String
    }

    public enum Phase: Equatable, Sendable {
        case running
        /// The user stopped it; its process hasn't ended yet.
        case stopping
        /// The user stopped a run whose work may outlive it (`Run.outlivesStop`) and its
        /// process ended; the work may still be going. It stays until it is cleared.
        case stopped
        case failed(Failure)
    }

    public struct Run: Equatable, Sendable {
        public let id: ID
        /// The command's title.
        public let title: String
        /// The workspace of the window that lists the run; nil for none, and the most recently
        /// active window lists it.
        public internal(set) var workspace: UUID?
        public internal(set) var phase: Phase
        /// Whether its program hands the work to a process outside the run, which a stop
        /// doesn't end, as `automator` hands a workflow to Automator's runner
        /// (docs/decisions/0147-quick-actions.md).
        public internal(set) var outlivesStop = false
    }

    /// The runs not yet ended, and those that failed or are `stopped` and aren't cleared, in
    /// the order started.
    public private(set) var runs: [Run] = []

    private let searchPath: SearchPath
    private let startWait: DeadlineWait.Start
    /// The `PATH` read for the first run that needed one, shared by every later run.
    private var readPath: Task<Result<String, Failure>, Never>?
    /// Each unfinished run's work, until it ends.
    private var tasks: [ID: Task<Void, Never>] = [:]
    /// Each unfinished run's process, once it has started.
    private var processes: [ID: ChildProcess] = [:]
    private var nextID = 0
    /// Whether `stopAll` ran, after which nothing starts.
    private var isStopped = false
    private var observers: [Observer] = []

    private struct Observer {
        weak var owner: AnyObject?
        let handler: @MainActor () -> Void
    }

    /// Runs that look a program up in `searchPath`, and kill a stopped run `killDelay` after
    /// its stop on `clock`.
    public init<C: Clock<Duration>>(
        searchPath: SearchPath = .loginShell(nil), clock: C = ContinuousClock()
    ) {
        self.searchPath = searchPath
        startWait = DeadlineWait.make(on: clock)
    }

    /// Runs `handler` after each change of `runs`, for as long as `owner` exists.
    public func observe(for owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        observers.removeAll { $0.owner == nil }
        observers.append(Observer(owner: owner, handler: handler))
    }

    /// Starts `arguments`, the program first, in `folder`, for the command titled `title`,
    /// listed by the window of `workspace`. A program named without a `/` is looked for in
    /// the search path, and one with a `/` that doesn't start with one is in `folder`. With
    /// `outlivesStop`, the program's work may go on after a stop ends it, and the stopped run
    /// stays, `stopped`, until it is cleared.
    @discardableResult
    public func start(
        title: String, arguments: [String], in folder: String, workspace: UUID?,
        outlivesStop: Bool = false
    ) -> ID {
        precondition(!arguments.isEmpty, "a command run with no program")
        nextID += 1
        let id = ID(value: nextID)
        runs.append(
            Run(
                id: id, title: title, workspace: workspace, phase: .running,
                outlivesStop: outlivesStop))
        notify()
        tasks[id] = Task { await perform(id, arguments: arguments, in: folder) }
        return id
    }

    /// Stops run `id`: its process is sent `SIGTERM`, then `SIGKILL` `killDelay` later if it
    /// is still running, and the run leaves the list once it has ended. A run whose process
    /// hasn't started, as while the `PATH` is read, leaves at once, and its process is ended as
    /// soon as it starts. A run that has ended changes nothing.
    public func stop(_ id: ID) {
        guard let index = runs.firstIndex(where: { $0.id == id }), runs[index].phase == .running
        else { return }
        if let process = processes[id] {
            runs[index].phase = .stopping
            process.terminate()
        } else {
            runs.remove(at: index)
        }
        notify()
    }

    /// Takes failed or stopped run `id` out of the list.
    public func clear(_ id: ID) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        switch runs[index].phase {
        case .failed, .stopped: break
        case .running, .stopping: return
        }
        runs.remove(at: index)
        notify()
    }

    /// Gives the runs listed by the window of `workspace`, which closed, to the window of
    /// `heir`, or to none.
    public func handOver(from workspace: UUID, to heir: UUID?) {
        var changed = false
        for index in runs.indices where runs[index].workspace == workspace {
            runs[index].workspace = heir
            changed = true
        }
        if changed { notify() }
    }

    /// Stops every run as the app quits, without waiting: each process is sent `SIGTERM`, and
    /// nothing starts after.
    public func stopAll() {
        isStopped = true
        for process in processes.values { process.terminate() }
    }

    /// The work of run `id`, which tests wait for; nil once it has ended.
    func task(of id: ID) -> Task<Void, Never>? {
        tasks[id]
    }

    /// The process of run `id`, once it has started and until it ends.
    func process(of id: ID) -> ChildProcess? {
        processes[id]
    }

    private func perform(_ id: ID, arguments: [String], in folder: String) async {
        defer { tasks[id] = nil }
        let path: String
        switch await self.path() {
        case .success(let read): path = read
        case .failure(let failure):
            end(id, failing: failure)
            return
        }
        guard !isStopped, runs.first(where: { $0.id == id })?.phase == .running else {
            end(id, failing: nil)
            return
        }
        let startWait = startWait
        let started = await BlockingCallThread.run { () -> Result<ChildProcess, Failure> in
            Self.launch(arguments, in: folder, path: path, startWait: startWait)
        }
        let process: ChildProcess
        switch started {
        case .success(let launched): process = launched
        case .failure(let failure):
            end(id, failing: failure)
            return
        }
        processes[id] = process
        // Stopped while it started: it has left the list already.
        if isStopped || runs.first(where: { $0.id == id })?.phase != .running {
            process.terminate()
        }
        let ended = await BlockingCallThread.run { process.wait() }
        processes[id] = nil
        let stopped = runs.first(where: { $0.id == id })?.phase != .running
        end(id, failing: stopped ? nil : Self.failure(of: ended))
    }

    /// Ends run `id`: it leaves the list, or with `failure` stays failed, or stopped when its
    /// work may outlive the stop.
    private func end(_ id: ID, failing failure: Failure?) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        if runs[index].phase == .stopping, runs[index].outlivesStop {
            runs[index].phase = .stopped
        } else if let failure, runs[index].phase != .stopping {
            runs[index].phase = .failed(failure)
        } else {
            runs.remove(at: index)
        }
        notify()
    }

    /// The search path: the fixed one, or the login shell's, read once it reads. A read that
    /// fails fails the runs waiting for it, and the next run reads again.
    private func path() async -> Result<String, Failure> {
        switch searchPath {
        case .fixed(let path):
            return .success(path)
        case .loginShell(let shell):
            let read: Task<Result<String, Failure>, Never>
            if let readPath {
                read = readPath
            } else {
                let startWait = startWait
                read = Task {
                    await BlockingCallThread.run { () -> Result<String, Failure> in
                        Self.loginShellPath(shell, startWait: startWait)
                    }
                }
                readPath = read
            }
            let result = await read.value
            if case .failure = result, readPath == read { readPath = nil }
            return result
        }
    }

    /// What marks the start of the `PATH` in what the login shell prints, after anything its
    /// startup files print.
    nonisolated static let pathMarker = "__SEARCHER_PATH__"

    /// The `PATH` of `shell`, or the user's login shell for nil, run as a login shell. One that
    /// takes longer than `pathTimeout` is stopped. Blocks, so it runs on a `BlockingCallThread`.
    nonisolated static func loginShellPath(_ shell: URL?, startWait: @escaping DeadlineWait.Start)
        -> Result<String, Failure>
    {
        guard let shell = shell ?? userShell() else {
            return .failure(Failure(reason: "couldn't find your login shell", errors: ""))
        }
        func failed(_ why: String, errors: Data = Data()) -> Result<String, Failure> {
            .failure(
                Failure(
                    reason: "couldn't read the PATH from \(shell.path): \(why)",
                    errors: tail(of: errors)))
        }
        let process: ChildProcess
        do {
            process = try ChildProcess.launch(
                shell, arguments: ["-l", "-c", "printf '\\n\(pathMarker)%s' \"$PATH\""],
                keepingOutput: .last(1 << 16), errors: .last(errorsKept), killDelay: killDelay,
                startWait: startWait)
        } catch {
            switch error {
            case .missing: return failed("it isn't there")
            case .failed(let reason): return failed(reason)
            }
        }
        let timedOut = Flag()
        let timeout = Task {
            guard await DeadlineWait.reached(startWait(pathTimeout)) else { return }
            timedOut.set()
            // Ends the wait even when the shell has exited and something it started in the
            // background holds its output open.
            process.terminate()
        }
        let ended = process.wait()
        timeout.cancel()
        if timedOut.isSet || ended.isSignal {
            return failed("it didn't answer", errors: ended.errors)
        }
        guard ended.status == 0 else {
            return failed("it exited with status \(ended.status)", errors: ended.errors)
        }
        let printed = String(decoding: ended.output, as: UTF8.self)
        guard let marker = printed.range(of: pathMarker, options: .backwards) else {
            return failed("it printed no PATH", errors: ended.errors)
        }
        return .success(String(printed[marker.upperBound...]))
    }

    /// The login shell the user database gives the user.
    private nonisolated static func userShell() -> URL? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else {
            return nil
        }
        let path = String(cString: shell)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// Starts `arguments` in `folder`, its program found as `start` says, with `path` as the
    /// child's `PATH`. Blocks, so it runs on a `BlockingCallThread`.
    private nonisolated static func launch(
        _ arguments: [String], in folder: String, path: String,
        startWait: @escaping DeadlineWait.Start
    ) -> Result<ChildProcess, Failure> {
        BlockingCallThread.requireCurrent()
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder),
            isFolder.boolValue
        else {
            return .failure(Failure(reason: "the folder \(folder) isn't there", errors: ""))
        }
        let program = arguments[0]
        let executable: URL
        if program.contains("/") {
            executable = URL(fileURLWithPath: program, relativeTo: directory).absoluteURL
        } else if let found = find(program, in: path) {
            executable = found
        } else {
            return .failure(
                Failure(reason: "\"\(program)\" isn't in the PATH: \(path)", errors: ""))
        }
        // A script whose #! names a program that isn't there fails to start as if the script
        // weren't there.
        if let interpreter = interpreter(of: executable),
            !FileManager.default.fileExists(atPath: interpreter)
        {
            return .failure(
                Failure(
                    reason: "\(executable.path) runs \(interpreter), which isn't there",
                    errors: ""))
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        do {
            return .success(
                try ChildProcess.launch(
                    executable, arguments: Array(arguments.dropFirst()),
                    environment: environment, directory: directory, keepingOutput: .first(0),
                    errors: .last(errorsKept), killDelay: killDelay, startWait: startWait))
        } catch {
            switch error {
            case .missing:
                return .failure(Failure(reason: "\(executable.path) isn't there", errors: ""))
            case .failed(let reason):
                return .failure(Failure(reason: reason, errors: ""))
            }
        }
    }

    /// The program the `#!` line of the script at `url` names; nil for a file without one, or
    /// none there.
    private nonisolated static func interpreter(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 512), start.starts(with: Array("#!".utf8))
        else { return nil }
        let line = String(decoding: start.dropFirst(2).prefix { $0 != 0x0A }, as: UTF8.self)
        return line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
    }

    /// The first executable file named `program` in `path`'s folders, in order.
    private nonisolated static func find(_ program: String, in path: String) -> URL? {
        let files = FileManager.default
        for folder in path.split(separator: ":", omittingEmptySubsequences: true) {
            let candidate = URL(fileURLWithPath: String(folder), isDirectory: true)
                .appending(path: program)
            var isFolder: ObjCBool = false
            if files.fileExists(atPath: candidate.path, isDirectory: &isFolder),
                !isFolder.boolValue, files.isExecutableFile(atPath: candidate.path)
            {
                return candidate
            }
        }
        return nil
    }

    /// Why `ended` is a failure; nil for a status of 0.
    private nonisolated static func failure(of ended: ChildProcess.End) -> Failure? {
        let errors = tail(of: ended.errors)
        if let readFailure = ended.readFailure {
            return Failure(reason: readFailure, errors: errors)
        }
        if ended.isSignal {
            return Failure(reason: "ended by signal \(ended.status)", errors: errors)
        }
        guard ended.status != 0 else { return nil }
        return Failure(reason: "exited with status \(ended.status)", errors: errors)
    }

    /// The last `errorLines` lines of `errors`, its blank start and end trimmed.
    private nonisolated static func tail(of errors: Data) -> String {
        let text = String(decoding: errors, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(errorLines).joined(separator: "\n")
    }

    private func notify() {
        observers.removeAll { $0.owner == nil }
        for observer in observers { observer.handler() }
    }
}

/// A flag one thread sets and another reads.
private final class Flag: @unchecked Sendable {
    // `lock` guards `value`.
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() {
        lock.withLock { value = true }
    }
}
