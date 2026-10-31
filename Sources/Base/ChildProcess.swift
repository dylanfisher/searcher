import Darwin
import Foundation

/// A program run with no shell, stdin `/dev/null`, and always waited for, so it is reaped and
/// never left a zombie. Its stdout and stderr are each drained to their end on a thread of their
/// own, since a full pipe would stall it, keeping only the bytes `Kept` says; its end is waited
/// for with a semaphore its termination handler signals, not `waitUntilExit`, which runs the run
/// loop (docs/decisions/0115-server-shares.md, "The subprocess, exactly"). Once `terminate()`
/// has run, the wait stops at the process's exit rather than at its pipes' ends: a process it
/// started in the background can hold them open for as long as it runs.
public final class ChildProcess: @unchecked Sendable {
    /// Which of a stream's bytes a run keeps; the rest are read and dropped.
    public enum Kept: Sendable {
        /// The first bytes, at most the count.
        case first(Int)
        /// The last bytes, at most the count.
        case last(Int)
    }

    /// Why the program didn't start.
    public enum LaunchError: Error, Equatable {
        /// Nothing is at its path.
        case missing
        /// It is there and didn't start, as when it can't be executed.
        case failed(String)
    }

    /// How a run ended, and what it printed.
    public struct End: Sendable {
        /// The exit status, or the signal's number when a signal ended it.
        public let status: Int32
        /// Whether a signal ended it.
        public let isSignal: Bool
        /// The stdout and stderr bytes kept, and how many of each were read.
        public let output: Data
        public let outputCount: Int
        public let errors: Data
        public let errorCount: Int
        /// Why reading a pipe failed, if it did.
        public let readFailure: String?
    }

    private let process: Process
    private let name: String
    private let keptOutput: Kept
    private let keptErrors: Kept
    private let killDelay: Duration
    private let startWait: DeadlineWait.Start
    /// Signalled once the process has exited and been reaped.
    private let exitedSignal = DispatchSemaphore(value: 0)
    /// Signalled once per pipe drained to its end, and when `terminate()` runs.
    private let drainedSignal = DispatchSemaphore(value: 0)

    // `lock` guards everything below.
    private let lock = NSLock()
    private var output = Data()
    private var errors = Data()
    private var counts = (output: 0, errors: 0)
    private var readFailure: String?
    private var exited = false
    private var terminated = false
    /// The pipes not yet drained to their end.
    private var drainsLeft = 2
    /// Whether `terminate()` ran, after which `wait` doesn't wait for the pipes.
    private var released = false

    private init(
        process: Process, keptOutput: Kept, keptErrors: Kept, killDelay: Duration,
        startWait: @escaping DeadlineWait.Start
    ) {
        self.process = process
        name = process.executableURL?.lastPathComponent ?? "the program"
        self.keptOutput = keptOutput
        self.keptErrors = keptErrors
        self.killDelay = killDelay
        self.startWait = startWait
        process.terminationHandler = { process in
            // The handler holds the run, which holds the process: let go of it.
            process.terminationHandler = nil
            self.lock.withLock { self.exited = true }
            self.exitedSignal.signal()
        }
    }

    /// Starts `executable` with `arguments`, in `directory` when one is given, with
    /// `environment` as its whole environment, or the app's when nil. `terminate()` kills it if
    /// it is still running `killDelay` after, on the clock `startWait` waits on. Starting can
    /// block, so it is called on a `BlockingCallThread`.
    public static func launch(
        _ executable: URL, arguments: [String], environment: [String: String]? = nil,
        directory: URL? = nil, keepingOutput: Kept, errors: Kept, killDelay: Duration,
        startWait: @escaping DeadlineWait.Start
    ) throws(LaunchError) -> ChildProcess {
        BlockingCallThread.requireCurrent()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let run = ChildProcess(
            process: process, keptOutput: keepingOutput, keptErrors: errors,
            killDelay: killDelay, startWait: startWait)
        do {
            try process.run()
        } catch {
            // The handler holds the run, which holds the process: let go of it.
            process.terminationHandler = nil
            if let error = error as? CocoaError, error.code == .fileNoSuchFile {
                throw .missing
            }
            throw .failed("\(executable.path) didn't start: \(error.localizedDescription)")
        }
        run.drain(outputPipe.fileHandleForReading, isOutput: true)
        run.drain(errorPipe.fileHandleForReading, isOutput: false)
        return run
    }

    /// The process's id, once it has started.
    public var pid: pid_t { process.processIdentifier }

    /// The bytes read so far from stdout and from stderr.
    public var bytesRead: (output: Int, errors: Int) {
        lock.withLock { counts }
    }

    /// Reads `handle` to its end on a thread of its own, keeping what `Kept` says.
    private func drain(_ handle: FileHandle, isOutput: Bool) {
        BlockingCallThread.start { [self] in
            defer {
                lock.withLock { drainsLeft -= 1 }
                drainedSignal.signal()
            }
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                // `read(2)`, not `FileHandle.read(upToCount:)`, which waits for a full buffer.
                let count = buffer.withUnsafeMutableBytes {
                    read(handle.fileDescriptor, $0.baseAddress, $0.count)
                }
                if count < 0, errno == EINTR { continue }
                if count < 0 {
                    let code = errno
                    lock.withLock {
                        readFailure =
                            "reading \(name)'s output failed: \(String(cString: strerror(code)))"
                    }
                    return
                }
                if count == 0 { return }
                let chunk = Data(buffer[..<count])
                lock.withLock {
                    if isOutput {
                        counts.output += chunk.count
                        Self.keep(chunk, in: &output, keptOutput)
                    } else {
                        counts.errors += chunk.count
                        Self.keep(chunk, in: &errors, keptErrors)
                    }
                }
            }
        }
    }

    private static func keep(_ chunk: Data, in data: inout Data, _ kept: Kept) {
        switch kept {
        case .first(let count):
            if data.count < count { data.append(chunk.prefix(count - data.count)) }
        case .last(let count):
            data.append(chunk)
            if data.count > count { data = Data(data.suffix(count)) }
        }
    }

    /// Blocks until the process has exited and both pipes are drained, or, once `terminate()`
    /// has run, until it has exited, and returns how it ended with what was read by then.
    /// Called once, on a `BlockingCallThread`.
    public func wait() -> End {
        BlockingCallThread.requireCurrent()
        exitedSignal.wait()
        // Each drain's end and `terminate()` signal once, so a state seen here isn't missed.
        while !lock.withLock({ drainsLeft == 0 || released }) {
            drainedSignal.wait()
        }
        return lock.withLock {
            End(
                status: process.terminationStatus,
                isSignal: process.terminationReason == .uncaughtSignal, output: output,
                outputCount: counts.output, errors: errors, errorCount: counts.errors,
                readFailure: readFailure)
        }
    }

    /// Sends the process `SIGTERM`, and `SIGKILL` if it is still running `killDelay` later,
    /// and has `wait` return once it has exited, whatever holds its pipes. Safe from any thread,
    /// any number of times.
    public func terminate() {
        let release = lock.withLock {
            guard !released else { return false }
            released = true
            return true
        }
        if release { drainedSignal.signal() }
        let first = lock.withLock {
            guard !exited, !terminated else { return false }
            terminated = true
            process.terminate()
            return true
        }
        guard first else { return }
        let wait = startWait(killDelay)
        Task { [self] in
            guard await DeadlineWait.reached(wait) else { return }
            lock.withLock {
                guard !exited else { return }
                kill(pid, SIGKILL)
            }
        }
    }
}
