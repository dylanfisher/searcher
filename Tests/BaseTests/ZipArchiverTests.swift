import Base
import Darwin
import Foundation
import TestSupport
import Testing

/// An executable shell script named `name` in `folder` that runs `body`.
private func script(_ name: String, _ body: String, in folder: URL) throws -> URL {
    let url = folder.appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// What `archiver` did with `source`: nil once it wrote `archive`, or the error it threw.
private func zip(
    _ archiver: ZipArchiver, _ source: String, keepingParent: Bool, to archive: String
) async -> (any Error)? {
    await BlockingCallThread.run { () -> (any Error)? in
        do {
            try archiver.zip(source, keepingParent: keepingParent, to: archive)
            return nil
        } catch {
            return error
        }
    }
}

@Test func aFolderIsArchivedUnderItsNameAndAFileOnItsOwn() async throws {
    let folder = try TemporaryFolder("ZipArchiverTests")
    let root = folder.url.path
    try FileManager.default.createDirectory(
        atPath: root + "/Photos/2024", withIntermediateDirectories: true)
    try Data("beach".utf8).write(to: URL(fileURLWithPath: root + "/Photos/2024/beach.jpg"))
    try Data("notes".utf8).write(to: URL(fileURLWithPath: root + "/notes.txt"))
    let archiver = ZipArchiver()

    #expect(
        await zip(archiver, root + "/Photos", keepingParent: true, to: root + "/Photos.zip")
            == nil)
    #expect(
        await zip(archiver, root + "/notes.txt", keepingParent: false, to: root + "/notes.zip")
            == nil)

    try FileManager.default.createDirectory(
        atPath: root + "/out", withIntermediateDirectories: false)
    try await unzip(root + "/Photos.zip", into: root + "/out")
    try await unzip(root + "/notes.zip", into: root + "/out")
    let expanded = try TreeManifest(root + "/out")
    #expect(
        Set(expanded.items.keys) == ["Photos", "Photos/2024", "Photos/2024/beach.jpg", "notes.txt"])
    #expect(expanded.items["notes.txt"]?.bytes == Data("notes".utf8))
}

@Test func aRunThatFailsThrowsWhatItPrinted() async throws {
    let folder = try TemporaryFolder("ZipArchiverTests")
    let tool = try script("tool", "echo 'ditto: no room' >&2\nexit 3", in: folder.url)

    let error = await zip(
        ZipArchiver(executable: tool), "/S/a", keepingParent: false, to: "/S/a.zip")

    #expect(
        error as? FileOperationError
            == FileOperationError(
                reason: .archiveFailed("ditto: no room"), path: "/S/a", errno: nil))
}

@Test func aRunThatFailsSilentlyNamesItsStatus() async throws {
    let folder = try TemporaryFolder("ZipArchiverTests")
    let tool = try script("tool", "exit 3", in: folder.url)

    let error = await zip(
        ZipArchiver(executable: tool), "/S/a", keepingParent: false, to: "/S/a.zip")

    #expect(
        error as? FileOperationError
            == FileOperationError(
                reason: .archiveFailed("tool exited with status 3"), path: "/S/a", errno: nil))
}

@Test func aMissingToolFails() async throws {
    let error = await zip(
        ZipArchiver(executable: URL(fileURLWithPath: "/nonexistent/ditto")), "/S/a",
        keepingParent: false, to: "/S/a.zip")

    #expect(
        error as? FileOperationError
            == FileOperationError(
                reason: .archiveFailed("/nonexistent/ditto isn’t there"), path: "/S/a",
                errno: nil))
}

/// A cancel ends the tool's run, which the archiver waits for, so nothing is left running.
@Test func cancelEndsTheRunAndThrows() async throws {
    let folder = try TemporaryFolder("ZipArchiverTests")
    let started = folder.url.appending(path: "started").path
    let tool = try script("tool", "echo $$ > '\(started)'\nexec /bin/sleep 600", in: folder.url)
    let archiver = ZipArchiver(executable: tool)

    let run = Task { await zip(archiver, "/S/a", keepingParent: false, to: "/S/a.zip") }
    // The script writes its pid before it waits.
    #expect(
        await poll {
            (try? String(contentsOfFile: started, encoding: .utf8))?.hasSuffix("\n") == true
        })
    let pid = try #require(
        pid_t(
            try String(contentsOfFile: started, encoding: .utf8).trimmingCharacters(
                in: .whitespacesAndNewlines)))
    archiver.cancel()

    let error = try #require(await bounded(run))
    #expect(error is CancellationError)
    // Reaped: not even a zombie is left.
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
}

@Test func aCancelBeforeTheRunMeansItNeverStarts() async throws {
    let folder = try TemporaryFolder("ZipArchiverTests")
    let ran = folder.url.appending(path: "ran").path
    let tool = try script("tool", "touch '\(ran)'", in: folder.url)
    let archiver = ZipArchiver(executable: tool)

    archiver.cancel()
    let error = await zip(archiver, "/S/a", keepingParent: false, to: "/S/a.zip")

    #expect(error is CancellationError)
    #expect(!FileManager.default.fileExists(atPath: ran))
}
