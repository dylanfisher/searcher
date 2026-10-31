import Base
import Darwin
import Foundation

/// Lists a server's shares as a user sees them. `ServerShares` runs one; tests pass a gated one.
public protocol ShareEnumerator: Sendable {
    /// Starts listing `request`'s shares and returns the run. It can block, so it is called on a
    /// `BlockingCallThread`.
    func start(_ request: ShareRequest) throws(ShareListError) -> any ShareEnumeration
}

/// One run of a `ShareEnumerator`.
public protocol ShareEnumeration: Sendable {
    /// Blocks until the run has ended, and returns the disk shares it listed. Called once, on a
    /// `BlockingCallThread`.
    func wait() -> Result<ShareList, ShareListError>
    /// Ends the run early, after which `wait` returns soon. Safe from any thread, any number of
    /// times.
    func terminate()
}

/// Lists a server's shares with `smbutil view -N`, which reuses the session a mounted share
/// holds and never prompts. The tool runs as a `ChildProcess`, with no shell and its output in
/// UTF-8, and is always waited for, so it is reaped and never left a zombie
/// (docs/decisions/0115-server-shares.md).
public struct SmbutilShares: ShareEnumerator {
    /// Where the system installs `smbutil`.
    public static let tool = URL(fileURLWithPath: "/usr/bin/smbutil")
    /// How long a run has after `terminate()` to end before it is killed.
    public static let killDelay: Duration = .seconds(2)
    /// The most output a run keeps; more is `unparsable`. Eight shares take 600 bytes.
    static let outputCap = 1 << 20

    private let executable: URL
    /// Starts a wait of the given length on the clock, taking the deadline at once, and returns
    /// the wait.
    private let startWait: DeadlineWait.Start

    /// A runner of `executable`, `smbutil` unless a test passes a script, that kills a run
    /// `killDelay` after its termination on `clock`.
    public init<C: Clock<Duration>>(executable: URL = tool, clock: C = ContinuousClock()) {
        self.executable = executable
        startWait = DeadlineWait.make(on: clock)
    }

    /// `smbutil`'s arguments for `request`: `view -N //[user@]host`, the target as
    /// `ShareRequest.urlAuthority` writes it.
    public static func arguments(for request: ShareRequest) -> [String] {
        ["view", "-N", "//" + request.urlAuthority]
    }

    public func start(_ request: ShareRequest) throws(ShareListError) -> any ShareEnumeration {
        try launch(request)
    }

    /// Starts `smbutil` for `request`. A missing tool throws `toolMissing`.
    func launch(_ request: ShareRequest) throws(ShareListError) -> SmbutilRun {
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "en_US.UTF-8"
        do {
            return SmbutilRun(
                process: try ChildProcess.launch(
                    executable, arguments: Self.arguments(for: request), environment: environment,
                    keepingOutput: .first(Self.outputCap), errors: .first(Self.outputCap),
                    killDelay: Self.killDelay, startWait: startWait))
        } catch {
            switch error {
            case .missing: throw .toolMissing
            case .failed(let reason): throw .failed(reason)
            }
        }
    }
}

/// One `smbutil` process, its end read as a share list.
final class SmbutilRun: ShareEnumeration, Sendable {
    private let process: ChildProcess

    init(process: ChildProcess) {
        self.process = process
    }

    /// The process's id, once it has started.
    var pid: pid_t { process.pid }

    /// The bytes read so far from stdout and from stderr.
    var bytesRead: (output: Int, errors: Int) { process.bytesRead }

    func wait() -> Result<ShareList, ShareListError> {
        let end = process.wait()
        if let readFailure = end.readFailure { return .failure(.failed(readFailure)) }
        if end.isSignal { return .failure(.unreachable) }
        switch end.status {
        case 0:
            guard end.outputCount <= SmbutilShares.outputCap else { return .failure(.unparsable) }
            return Result { () throws(ShareListError) in try ShareNames.parse(end.output) }
        case 77:
            return .failure(.rejected)
        case let status:
            let firstLine = String(decoding: end.errors, as: UTF8.self)
                .split(separator: "\n").first.map(String.init)
            return .failure(.failed(firstLine ?? "smbutil exited with status \(status)"))
        }
    }

    /// Sends the process `SIGTERM`, and `SIGKILL` if it is still running `killDelay` later.
    func terminate() {
        process.terminate()
    }
}
