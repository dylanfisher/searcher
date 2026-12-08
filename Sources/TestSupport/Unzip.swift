import Foundation

/// Why `unzip` failed: `ditto -x -k` exited with an error, and what it printed.
public struct UnzipFailure: Error, CustomStringConvertible {
    public let description: String
}

/// Expands the zip archive at `archive` into the folder `folder` with `ditto -x -k`, as Archive
/// Utility does, putting back what a `__MACOSX` folder holds as extended attributes. The call
/// waits for it without blocking a thread. ditto prints nothing when it succeeds, and a line
/// when it fails, well under a pipe's buffer, so reading after it exits can't stall it.
public func unzip(_ archive: String, into folder: String) async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", archive, folder]
    let errors = Pipe()
    process.standardError = errors
    try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        process.terminationHandler = { _ in continuation.resume() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
    guard process.terminationStatus == 0 else {
        let message = String(
            decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        throw UnzipFailure(
            description: "ditto -x -k \(archive) exited \(process.terminationStatus): \(message)")
    }
}
