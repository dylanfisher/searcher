import Base
import BrowserTestSupport
import Darwin
import Foundation
import TestSupport
import Testing

@testable import Browser

// Compress through the queue, on the real file system with the real ditto, and its undo and
// redo (docs/decisions/0146-compress.md). Each archive is expanded with `ditto -x -k`, as
// Archive Utility expands it, and compared with what it was made from.

/// A queue over the real file system, or `fileSystem`, and the history that follows it, as the
/// app's windows make them.
@MainActor
private final class Harness {
    let queue: FileOperationQueue
    let history = UndoHistory(log: { _ in })

    init(fileSystem: FileOperationQueue.FileSystem = .real) {
        let (finished, feed) = AsyncStream.makeStream(of: FileOperationQueue.Snapshot.self)
        history.follow(finished)
        queue = FileOperationQueue(
            fileSystem: fileSystem, prompts: .unexpected, clock: ContinuousClock(),
            onChange: { _ in }, onAnyFinish: { feed.yield($0) })
    }

    /// Runs `operation` and waits until the history has taken it in.
    @discardableResult
    func perform(_ operation: FileOperation) async -> OperationState {
        let state = await queue.perform(operation)
        await history.catchUp(with: queue)
        return state
    }

    func undo() async throws -> OperationState {
        try #require(await history.undo(with: queue).value, "the undo did nothing")
    }

    func redo() async throws -> OperationState {
        try #require(await history.redo(with: queue).value, "the redo did nothing")
    }
}

/// Gives the item at `path` the extended attribute `name`, without following a link.
private func setAttribute(_ name: String, _ value: String, at path: String) throws {
    let bytes = Array(value.utf8)
    guard setxattr(path, name, bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0 else {
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
}

/// In `root`: a folder with a nested file that has an extended attribute and a link to it, a
/// file whose name has a space and an accent and an extended attribute, and an executable.
/// Returns the three items' paths.
private func makeItems(in root: String) throws -> [String] {
    try FileManager.default.createDirectory(
        atPath: root + "/Folder A/nested", withIntermediateDirectories: true)
    try Data("hello\n".utf8).write(to: URL(fileURLWithPath: root + "/Folder A/nested/inner.txt"))
    try setAttribute(
        "com.example.inner", "on the nested file", at: root + "/Folder A/nested/inner.txt")
    try FileManager.default.createSymbolicLink(
        atPath: root + "/Folder A/link", withDestinationPath: "nested/inner.txt")
    try Data("data\n".utf8).write(to: URL(fileURLWithPath: root + "/Café notes.txt"))
    try setAttribute("com.example.notes", "xattr value", at: root + "/Café notes.txt")
    try Data("#!/bin/sh\necho hi\n".utf8).write(to: URL(fileURLWithPath: root + "/run.sh"))
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: root + "/run.sh")
    return [root + "/Folder A", root + "/Café notes.txt", root + "/run.sh"]
}

/// The names in `folder`, hidden ones included.
private func names(in folder: String) throws -> Set<String> {
    Set(try FileManager.default.contentsOfDirectory(atPath: folder))
}

/// The manifest of what `archive` expands to, in a new folder `out` beside it.
private func expanded(_ archive: String, into out: String) async throws -> TreeManifest {
    try makeFolder(out)
    try await unzip(archive, into: out)
    return try TreeManifest(out)
}

/// The manifest of `folder` without the items whose paths start with any of `left`.
private func manifest(of folder: String, leaving left: [String]) throws -> [String: TreeManifest
    .Item]
{
    try TreeManifest(folder).items.filter { path, _ in
        !left.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}

/// An executable shell script named `name` in `folder` that runs `body`; its URL.
private func script(_ name: String, _ body: String, in folder: String) throws -> URL {
    let url = URL(fileURLWithPath: folder).appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// The real file system, archiving with `tool` instead of ditto.
private func archiving(with tool: URL) -> FileOperationQueue.FileSystem {
    var fileSystem = FileOperationQueue.FileSystem.real
    fileSystem.makeArchiver = { ZipArchiver(executable: tool) }
    return fileSystem
}

@MainActor @Test func compressingAFolderMakesAnArchiveThatExpandsToTheSameFolder() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path + "/items"
    try makeFolder(root)
    let items = try makeItems(in: root)
    let before = try names(in: root)

    let state = await Harness().perform(.compress([items[0]]))

    #expect(state.phase == .done)
    let archive = root + "/Folder A.zip"
    #expect(state.record.changes == [.created(archive, from: .compress(of: [items[0]]))])
    // Nothing else is left beside it, such as the hidden folder it was written in.
    #expect(try names(in: root) == before.union(["Folder A.zip"]))
    let out = try await expanded(archive, into: folder.url.path + "/out")
    #expect(
        out.items
            == (try manifest(of: root, leaving: ["Café notes.txt", "run.sh", "Folder A.zip"])))
    #expect(out.items["Folder A/link"]?.link == "nested/inner.txt")
    #expect(out.items["Folder A/nested/inner.txt"]?.attributes["com.example.inner"] != nil)
}

@MainActor @Test func compressingThreeItemsMakesArchiveZipThatExpandsToTheSameItems() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path + "/items"
    try makeFolder(root)
    let items = try makeItems(in: root)
    let before = try names(in: root)

    let state = await Harness().perform(.compress(items))

    #expect(state.phase == .done)
    let archive = root + "/Archive.zip"
    #expect(state.record.changes == [.created(archive, from: .compress(of: items))])
    #expect(try names(in: root) == before.union(["Archive.zip"]))
    let out = try await expanded(archive, into: folder.url.path + "/out")
    #expect(out.items == (try manifest(of: root, leaving: ["Archive.zip"])))
    #expect(out.items["run.sh"]?.mode == S_IFREG | 0o755)
    #expect(
        out.items["Café notes.txt"]?.attributes["com.example.notes"] == Data("xattr value".utf8))
}

@MainActor @Test func aSecondCompressOfTheSameItemsTakesTheNextName() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path
    let items = try makeItems(in: root)
    let harness = Harness()

    let first = await harness.perform(.compress([items[1]]))
    let second = await harness.perform(.compress([items[1]]))
    let several = await harness.perform(.compress(items))
    let again = await harness.perform(.compress(items))

    #expect(
        first.record.changes == [
            .created(root + "/Café notes.txt.zip", from: .compress(of: [items[1]]))
        ])
    #expect(
        second.record.changes == [
            .created(root + "/Café notes.txt 2.zip", from: .compress(of: [items[1]]))
        ])
    #expect(several.record.changes == [.created(root + "/Archive.zip", from: .compress(of: items))])
    #expect(again.record.changes == [.created(root + "/Archive 2.zip", from: .compress(of: items))])
}

/// ditto follows a link it is given, so a link alone is archived from a copy of it, and stays a
/// link, as a link inside a folder does.
@MainActor @Test func aLinkAloneIsArchivedAsALink() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path + "/items"
    try makeFolder(root)
    _ = try makeItems(in: root)
    try FileManager.default.createSymbolicLink(
        atPath: root + "/shortcut", withDestinationPath: "Folder A")

    let state = await Harness().perform(.compress([root + "/shortcut"]))

    #expect(state.phase == .done)
    let out = try await expanded(root + "/shortcut.zip", into: folder.url.path + "/out")
    #expect(Set(out.items.keys) == ["shortcut"])
    #expect(out.items["shortcut"]?.link == "Folder A")
}

/// The archiver is stopped part way, once it has written some of the archive: the queue ends it,
/// and the hidden folder with the partial archive goes, so nothing is left.
@MainActor @Test func aCancelledCompressLeavesNothingBehind() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path + "/items"
    try makeFolder(root)
    let items = try makeItems(in: root)
    let before = try names(in: root)
    let tool = try script(
        "tool", "for last; do :; done\nprintf partial > \"$last\"\nexec /bin/sleep 600",
        in: folder.url.path)
    let queue = FileOperationQueue(
        fileSystem: archiving(with: tool), prompts: .unexpected, clock: ContinuousClock(),
        onChange: { _ in })
    let (states, finished) = AsyncStream.makeStream(of: OperationState.self)
    var ended = states.makeAsyncIterator()

    for operation in [FileOperation.compress([items[0]]), .compress(items)] {
        let id = await queue.enqueue(operation) { finished.yield($0.state) }
        // The partial archive is in a hidden folder beside the items.
        #expect(
            await poll {
                let hidden = (try? names(in: root))?.first {
                    $0.hasPrefix(FileOperationQueue.compressFolderPrefix)
                }
                return hidden.map { exists(root + "/" + $0 + "/Archive.zip") } == true
            })
        await queue.cancel(id)
        let state = await ended.next()
        #expect(state?.phase == .cancelled(leftBehind: nil))
        #expect(state?.record.changes == [])
        #expect(try names(in: root) == before)
    }
}

@MainActor @Test func aFailingArchiverFailsNamingWhatItPrintedAndLeavesNothing() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path + "/items"
    try makeFolder(root)
    let items = try makeItems(in: root)
    let before = try names(in: root)
    let tool = try script("tool", "echo 'ditto: broken' >&2\nexit 1", in: folder.url.path)
    let harness = Harness(fileSystem: archiving(with: tool))

    let one = await harness.perform(.compress([items[1]]))
    let several = await harness.perform(.compress(items))

    #expect(one.phase == .failed)
    #expect(
        one.errors == [
            FileOperationError(reason: .archiveFailed("ditto: broken"), path: items[1], errno: nil)
        ])
    // Several items are archived from hidden copies; the error names their folder.
    #expect(
        several.errors == [
            FileOperationError(reason: .archiveFailed("ditto: broken"), path: root, errno: nil)
        ])
    #expect(try names(in: root) == before)
    #expect(!harness.history.canUndo)
}

@MainActor @Test func aFolderThatCantBeWrittenFailsNamingIt() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path + "/locked"
    try makeFolder(root)
    let items = try makeItems(in: root)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root)
    }

    let state = await Harness().perform(.compress(items))

    #expect(state.phase == .failed)
    #expect(
        state.errors == [FileOperationError(reason: .permissionDenied, path: root, errno: EACCES)])
    #expect(try names(in: root) == ["Folder A", "Café notes.txt", "run.sh"])
}

@MainActor @Test func aSourceThatIsGoneFailsTheCompressBeforeAnythingIsWritten() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path
    let items = try makeItems(in: root)
    let before = try names(in: root)

    let state = await Harness().perform(.compress([items[1], root + "/gone.txt"]))

    #expect(state.phase == .failed)
    #expect(
        state.errors == [
            FileOperationError(reason: .sourceGone, path: root + "/gone.txt", errno: ENOENT)
        ])
    #expect(try names(in: root) == before)
}

/// The undo checks the archive is the one it made before trashing it: moved since, the undo
/// changes nothing, names it, and is dropped, as for a copy (0072, edge case 7).
@MainActor @Test func anArchiveMovedBeforeTheUndoFailsItNamingTheArchive() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path
    let items = try makeItems(in: root)
    let harness = Harness()
    await harness.perform(.compress([items[1]]))
    let archive = root + "/Café notes.txt.zip"
    try FileManager.default.moveItem(atPath: archive, toPath: root + "/elsewhere.zip")

    let undone = try await harness.undo()

    #expect(
        undone.errors == [FileOperationError(reason: .sourceGone, path: archive, errno: ENOENT)])
    #expect(exists(root + "/elsewhere.zip"))
    #expect(!harness.history.canUndo)
}

/// On a volume without a Trash the undo's trash fails, deletes nothing and is dropped, as for a
/// copy (0072, edge case 17).
@MainActor @Test func onAVolumeWithoutATrashTheUndoKeepsTheArchive() async throws {
    let folder = try TemporaryFolder("FileOperationCompressTests")
    let root = folder.url.path
    let items = try makeItems(in: root)
    var fileSystem = FileOperationQueue.FileSystem.real
    fileSystem.trash = { path throws(FileOperationError) in
        throw FileOperationError(reason: .noTrash, path: path, errno: nil)
    }
    let harness = Harness(fileSystem: fileSystem)
    await harness.perform(.compress(items))
    let archive = root + "/Archive.zip"

    let undone = try await harness.undo()

    #expect(undone.errors == [FileOperationError(reason: .noTrash, path: archive, errno: nil)])
    #expect(exists(archive))
    #expect(!harness.history.canUndo)
}

// MARK: Undo and redo on a volume

/// Trashes only files the test makes on a disk image, so nothing reaches the user's Trash.
@MainActor @Suite(.serialized) struct FileOperationCompressDiskImageTests {
    /// Undo moves the archive to the volume's Trash; Redo compresses the same items again, to
    /// the same path, as Finder makes a copy again rather than putting it back (0072).
    @Test func undoTrashesTheArchiveAndRedoMakesItAgain() async throws {
        let image = try await DiskImage("FileOperationCompressTests", megabytes: 4)
        let root = image.mountPoint + "/items"
        try makeFolder(root)
        let items = try makeItems(in: root)
        let harness = Harness()
        await harness.perform(.compress(items))
        let archive = root + "/Archive.zip"
        #expect(harness.history.undoTitle == "Undo Compress")

        let undone = try await harness.undo()

        guard
            case .uncreated(archive, .compress(of: items), let trashed) = undone.record.changes
                .first
        else {
            Issue.record("the undo recorded \(undone.record.changes) \(undone.errors)")
            return
        }
        #expect(!exists(archive))
        #expect(exists(trashed.path))
        #expect(harness.history.redoTitle == "Redo Compress")

        let redone = try await harness.redo()

        #expect(redone.record.changes == [.created(archive, from: .compress(of: items))])
        // Expanded off the image, which has room for little more than the items.
        let out = try TemporaryFolder("FileOperationCompressTests")
        let expandedItems = try await expanded(archive, into: out.url.path + "/out")
        #expect(expandedItems.items == (try manifest(of: root, leaving: ["Archive.zip"])))
        try await image.detach()
    }

    /// Redo after an item it compresses is gone fails naming it, makes nothing, and is dropped,
    /// as a copy's redo is (0072, edge case 12).
    @Test func redoAfterAnItemIsGoneFailsNamingItAndMakesNothing() async throws {
        let image = try await DiskImage("FileOperationCompressTests")
        let root = image.mountPoint + "/items"
        try makeFolder(root)
        let items = try makeItems(in: root)
        let harness = Harness()
        await harness.perform(.compress([items[2]]))
        _ = try await harness.undo()
        try FileManager.default.removeItem(atPath: items[2])

        let redone = try await harness.redo()

        #expect(
            redone.errors == [
                FileOperationError(reason: .sourceGone, path: items[2], errno: ENOENT)
            ])
        #expect(!exists(root + "/run.sh.zip"))
        #expect(!harness.history.canRedo)
        try await image.detach()
    }
}
