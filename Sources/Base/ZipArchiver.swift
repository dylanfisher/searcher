import Darwin
import Foundation

/// Writes zip archives as Finder's Compress does, with `/usr/bin/ditto -c -k --sequesterRsrc`:
/// ditto's manual gives that command, with `--keepParent`, for Finder's Compress, and it is
/// built on Bom.framework, as Archive Utility is. Extended attributes and resource forks go in
/// a `__MACOSX` folder, and links stay links. The tool runs as a `ChildProcess`, so it is
/// waited for and reaped, never left a zombie (docs/decisions/0146-compress.md).
///
/// One archiver serves one operation: `cancel` acts on the run in progress and on every later
/// one, from any thread.
public final class ZipArchiver: @unchecked Sendable {
    public static let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
    /// How long after `SIGTERM` a run still going gets `SIGKILL`.
    static let killDelay: Duration = .seconds(2)
    /// The stderr kept from a run, from its end.
    static let errorsKept = 4096

    private let executable: URL
    private let startWait: DeadlineWait.Start

    // `lock` guards everything below.
    private let lock = NSLock()
    private var isCancelled = false
    private var process: ChildProcess?

    /// An archiver that runs `executable`, ditto outside tests, and waits on `startWait`'s clock
    /// before it kills a run that a cancel didn't end.
    public init(
        executable: URL = ditto,
        startWait: @escaping DeadlineWait.Start = DeadlineWait.make(
            on: ContinuousClock())
    ) {
        self.executable = executable
        self.startWait = startWait
    }

    /// Writes a zip of the item at `source` to `archive`, which must not exist. With
    /// `keepingParent`, for a folder, its entries sit under the folder's name; without it, a
    /// file's entry is its name, and a folder's entries are what is in it. A top-level link is
    /// followed, so a caller archives a link from a folder holding it. Blocks its thread, which
    /// must be a `BlockingCallThread`, until the run ends. A run stopped part way leaves what
    /// it wrote of `archive`; the caller removes it.
    ///
    /// - Throws: `CancellationError` once `cancel` is called; `FileOperationError` with the
    ///   reason `archiveFailed`, naming `source`, with the tool's last line of stderr or how it
    ///   ended.
    public func zip(_ source: String, keepingParent: Bool, to archive: String) throws {
        BlockingCallThread.requireCurrent()
        let arguments =
            ["-c", "-k", "--sequesterRsrc"] + (keepingParent ? ["--keepParent"] : [])
            + [source, archive]
        func failure(_ message: String) -> FileOperationError {
            FileOperationError(reason: .archiveFailed(message), path: source, errno: nil)
        }
        // Launched under the lock, so a cancel either comes before and stops the launch, or
        // after and finds the process to terminate.
        let launched: Result<ChildProcess, ChildProcess.LaunchError>? = lock.withLock {
            guard !isCancelled else { return nil }
            let result = Result { () throws(ChildProcess.LaunchError) in
                try ChildProcess.launch(
                    executable, arguments: arguments, keepingOutput: .first(0),
                    errors: .last(Self.errorsKept), killDelay: Self.killDelay,
                    startWait: startWait)
            }
            if case .success(let started) = result { process = started }
            return result
        }
        guard let launched else { throw CancellationError() }
        let process: ChildProcess
        switch launched {
        case .success(let started): process = started
        case .failure(.missing): throw failure("\(executable.path) isn’t there")
        case .failure(.failed(let reason)): throw failure(reason)
        }
        let ended = process.wait()
        let cancelled = lock.withLock {
            self.process = nil
            return isCancelled
        }
        if cancelled { throw CancellationError() }
        let name = executable.lastPathComponent
        let printed = String(decoding: ended.errors, as: UTF8.self)
            .split(separator: "\n").last.map(String.init)
        if let readFailure = ended.readFailure { throw failure(readFailure) }
        if ended.isSignal { throw failure(printed ?? "\(name) ended by signal \(ended.status)") }
        guard ended.status == 0 else {
            throw failure(printed ?? "\(name) exited with status \(ended.status)")
        }
    }

    /// Ends the run in progress, if any, and keeps every later one from starting.
    public func cancel() {
        let running = lock.withLock {
            isCancelled = true
            return process
        }
        running?.terminate()
    }
}
