import Base
import BrowserTestSupport
import Darwin
import Foundation
import TestSupport
import Testing

@testable import Browser

let volumeA = VolumeIdentity(device: "/dev/fakeA", mountPoint: "/A", kind: .local)
let volumeB = VolumeIdentity(device: "/dev/fakeB", mountPoint: "/B", kind: .local)
let volumeS = VolumeIdentity(device: "/dev/fakeS", mountPoint: "/S", kind: .local)

/// A file system for queue tests that touches no disk: paths under `/A`, `/B` and `/S` are on
/// three volumes, and every call is logged. A volume's mount point and a folder holding a placed
/// item are folders that exist. A copy logs its start, reports `progressSteps`
/// changes, then waits until its source is released or the copy is cancelled. A pre-scan of a
/// held path waits until it is let go, as one on a share that stopped answering does. Every
/// path under `/S` exists, and every path in a volume's Trash, where a trash puts an item;
/// elsewhere only what a test places does, so a copy or move into another volume has no
/// conflict unless the test places one.
final class FakeFiles: @unchecked Sendable {
    let events = EventLog<String>()
    private let condition = NSCondition()
    private var volumes = [volumeA, volumeB, volumeS]
    private var caseSensitive: Set<VolumeIdentity> = []
    private var caseSensitivityFailures: [VolumeIdentity: ListingError] = [:]
    private var volumeFailures: [String: ListingError] = [:]
    private var placed: [String: ConflictRequest.Item] = [:]
    private var hasNoTrash = false
    private var heldScans: Set<String> = []
    private var heldNewFolders: Set<String> = []
    private var heldVolumes: Set<String> = []
    private var released: Set<String> = []
    private var allReleased = false
    private var copyFailures: [String: FileOperationError] = [:]
    private var cancelFailures: [String: FileOperationError] = [:]
    private var moveFailures: [String: FileOperationError] = [:]
    private var deleteFailures: [String: FileOperationError] = [:]
    private var finishesDespiteCancel: Set<String> = []
    private var progressSteps = 0
    private var contents: [String: [String]] = [:]
    private var filled: Set<String> = []
    private var identities: [String: OperationRecord.ItemIdentity] = [:]
    private var identityFailures: [String: FileOperationError] = [:]
    private var lost: Set<String> = []
    private var changedByCopy: Set<String> = []
    private var deletedByCopy: Set<String> = []
    private var deleted: Set<String> = []
    /// How many times each path has changed, which its stamp reads.
    private var versions: [String: Int64] = [:]

    init(releasingAll: Bool = false) {
        allReleased = releasingAll
    }

    func release(_ source: String) {
        condition.withLock {
            released.insert(source)
            condition.broadcast()
        }
    }

    func releaseAll() {
        condition.withLock {
            allReleased = true
            condition.broadcast()
        }
    }

    /// The copy of `source` throws `error` once released.
    func failCopy(of source: String, with error: FileOperationError) {
        condition.withLock { copyFailures[source] = error }
    }

    /// A cancelled copy of `source` throws `error`, as `FileCopier` does when it can't remove
    /// what it wrote.
    func failCancel(of source: String, with error: FileOperationError) {
        condition.withLock { cancelFailures[source] = error }
    }

    /// The next move to `destination` throws `error`.
    func failMove(to destination: String, with error: FileOperationError) {
        condition.withLock { moveFailures[destination] = error }
    }

    /// The next delete of `path` throws `error`.
    func failDelete(of path: String, with error: FileOperationError) {
        condition.withLock { deleteFailures[path] = error }
    }

    /// The copy of `source` returns as if it had finished when it is cancelled: a cancel that
    /// arrives as the copy returns.
    func finishDespiteCancel(of source: String) {
        condition.withLock { _ = finishesDespiteCancel.insert(source) }
    }

    /// Reading the volume of `path` waits until it is let go, as on a share that stopped
    /// answering.
    func holdVolume(of path: String) {
        condition.withLock { _ = heldVolumes.insert(path) }
    }

    func letVolumeGo(of path: String) {
        condition.withLock {
            heldVolumes.remove(path)
            condition.broadcast()
        }
    }

    func holdScan(of path: String) {
        condition.withLock { _ = heldScans.insert(path) }
    }

    func letScanGo(of path: String) {
        condition.withLock {
            heldScans.remove(path)
            condition.broadcast()
        }
    }

    /// Making a new folder in `folder` waits until it is let go.
    func holdNewFolder(in folder: String) {
        condition.withLock { _ = heldNewFolders.insert(folder) }
    }

    func letNewFolderGo(in folder: String) {
        condition.withLock {
            heldNewFolders.remove(folder)
            condition.broadcast()
        }
    }

    func reportProgress(steps: Int) {
        condition.withLock { progressSteps = steps }
    }

    /// Adds a volume, for tests that unmount one no other test uses.
    func add(_ volume: VolumeIdentity) {
        condition.withLock { volumes.append(volume) }
    }

    /// Makes `volume` one that tells names apart by case. Placed items are told apart by case
    /// on every volume, so a test of a volume that doesn't places the other case's path too.
    func tellCaseApart(on volume: VolumeIdentity) {
        condition.withLock { _ = caseSensitive.insert(volume) }
    }

    /// Reading whether `volume` tells case apart throws `error`, as where the file system
    /// doesn't answer `_PC_CASE_SENSITIVE`.
    func failCaseSensitivity(of volume: VolumeIdentity, with error: ListingError) {
        condition.withLock { caseSensitivityFailures[volume] = error }
    }

    /// Reading the volume of the folder at `path` throws `error`.
    func failVolume(of path: String, with error: ListingError) {
        condition.withLock { volumeFailures[path] = error }
    }

    /// Puts an item at `path`, so a copy or move onto it is a conflict.
    func place(_ path: String, isFolder: Bool = false) {
        condition.withLock { placed[path] = Self.item(path, isFolder: isFolder) }
    }

    /// What the identifier reads for a path without its own identity or failure: the files
    /// don't track items as they move, so every path has the same one.
    static let identity = OperationRecord.ItemIdentity.persistent(volume: "fake", inode: 0)

    /// The identifier reads `identity` at `path`.
    func identify(_ path: String, as identity: OperationRecord.ItemIdentity) {
        condition.withLock { identities[path] = identity }
    }

    /// The identifier throws `error` at `path`.
    func failIdentity(of path: String, with error: FileOperationError) {
        condition.withLock { identityFailures[path] = error }
    }

    /// The identifier finds nothing at `path`.
    func lose(_ path: String) {
        condition.withLock { _ = lost.insert(path) }
    }

    /// The copy of `source` changes it as the copy finishes, as a sync tool writing to it
    /// would, so its stamp differs from the one read before the copy.
    func changeDuringCopy(of source: String) {
        condition.withLock { _ = changedByCopy.insert(source) }
    }

    /// The copy of `source` deletes it as the copy finishes, as another app would, so its
    /// stamp finds nothing there.
    func deleteDuringCopy(of source: String) {
        condition.withLock { _ = deletedByCopy.insert(source) }
    }

    /// Takes away an item `place` put at `path`.
    func remove(_ path: String) {
        condition.withLock { _ = placed.removeValue(forKey: path) }
    }

    /// Puts items named `names` in `folder`, for a listing of it.
    func put(_ names: [String], in folder: String) {
        condition.withLock { contents[folder] = names }
    }

    /// Removing the folder at `path` as an empty one fails with `ENOTEMPTY`.
    func fill(_ path: String) {
        condition.withLock { _ = filled.insert(path) }
    }

    /// Makes every volume one without a trash: a trash throws `noTrash`.
    func removeTrash() {
        condition.withLock { hasNoTrash = true }
    }

    static func item(_ path: String, isFolder: Bool = false) -> ConflictRequest.Item {
        ConflictRequest.Item(
            path: path, isFolder: isFolder, bytes: isFolder ? nil : 10,
            modified: Date(timeIntervalSince1970: 1_000_000))
    }

    func fileSystem() -> FileOperationQueue.FileSystem {
        // A put back is the move it ends in, here.
        let move: @Sendable (String, String) throws(FileOperationError) -> Void = {
            source, destination throws(FileOperationError) in
            if let failure = self.condition.withLock({
                self.moveFailures.removeValue(forKey: destination)
            }) {
                self.events.append("move failed \(source) to \(destination)")
                throw failure
            }
            self.events.append("move \(source) to \(destination)")
        }
        // Deleting what the queue made, and a moved source whole, is the same delete here.
        let delete: @Sendable (String) throws(FileOperationError) -> Void = {
            path throws(FileOperationError) in
            if let failure = self.condition.withLock({
                self.deleteFailures.removeValue(forKey: path)
            }) {
                self.events.append("delete failed \(path)")
                throw failure
            }
            self.events.append("delete \(path)")
        }
        return FileOperationQueue.FileSystem(
            volumeOf: { path throws(ListingError) in
                let (volumes, failure) = self.condition.withLock {
                    if self.heldVolumes.contains(path) {
                        self.events.append("holding volume \(path)")
                    }
                    while self.heldVolumes.contains(path) { self.condition.wait() }
                    return (self.volumes, self.volumeFailures[path])
                }
                if let failure { throw failure }
                for volume in volumes where isPath(path, atOrUnder: volume.mountPoint) {
                    return volume
                }
                throw ListingError(path: path, code: ENOENT)
            },
            isCaseSensitive: { volume throws(ListingError) in
                self.events.append("case sensitivity of \(volume.mountPoint)")
                let (failure, isSensitive) = self.condition.withLock {
                    (self.caseSensitivityFailures[volume], self.caseSensitive.contains(volume))
                }
                if let failure { throw failure }
                return isSensitive
            },
            measure: { path, _ in
                self.condition.withLock {
                    if self.heldScans.contains(path) { self.events.append("holding scan \(path)") }
                    while self.heldScans.contains(path) { self.condition.wait() }
                }
                return TreeSizeWalker.Total(bytes: 10, files: 1, isPartial: false)
            },
            makeCopier: { FakeCopier(files: self) },
            move: move,
            trash: { path throws(FileOperationError) in
                if self.condition.withLock({ self.hasNoTrash }) {
                    throw FileOperationError(reason: .noTrash, path: path, errno: nil)
                }
                self.events.append("trash \(path)")
                // In the Trash of the item's volume, as the system puts it.
                let volume = self.condition.withLock { self.volumes }.first {
                    isPath(path, atOrUnder: $0.mountPoint)
                }
                return URL(
                    fileURLWithPath: (volume?.mountPoint ?? "/S") + "/.Trashes/501/"
                        + (path as NSString).lastPathComponent)
            },
            putBack: { url, destination throws(FileOperationError) in
                try move(url.path, destination)
            },
            deletePermanently: delete,
            makeUntitledFolder: { folder throws(FileOperationError) in
                self.condition.withLock {
                    if self.heldNewFolders.contains(folder) {
                        self.events.append("holding new folder in \(folder)")
                    }
                    while self.heldNewFolders.contains(folder) { self.condition.wait() }
                }
                self.events.append("new folder in \(folder)")
                return folder + "/untitled folder"
            },
            makeFolder: { name, folder throws(FileOperationError) in
                self.events.append("make folder \(folder)/\(name)")
                return folder + "/" + name
            },
            isTaken: { name, folder throws(FileOperationError) in
                self.condition.withLock { self.placed[folder + "/" + name] != nil }
            },
            inspect: { path throws(FileOperationError) in
                self.events.append("inspect \(path)")
                let (item, isFolder) = self.condition.withLock {
                    (
                        self.placed[path],
                        self.volumes.contains { $0.mountPoint == path }
                            || self.placed.keys.contains { $0.hasPrefix(path + "/") }
                    )
                }
                if let item { return item }
                if isFolder { return Self.item(path, isFolder: true) }
                return isPath(path, atOrUnder: "/S") || path.contains("/.Trashes/")
                    ? Self.item(path) : nil
            },
            listNames: { folder throws(FileOperationError) in
                self.events.append("list \(folder)")
                return self.condition.withLock { self.contents[folder] ?? [] }
            },
            removeEmptyFolder: { folder throws(FileOperationError) in
                if self.condition.withLock({ self.filled.contains(folder) }) {
                    self.events.append("not empty \(folder)")
                    throw FileOperationError(errno: ENOTEMPTY, path: folder)
                }
                self.events.append("remove folder \(folder)")
            },
            makeIdentifier: {
                { path throws(FileOperationError) in
                    let (failure, identity, isLost) = self.condition.withLock {
                        (
                            self.identityFailures[path], self.identities[path],
                            self.lost.contains(path)
                        )
                    }
                    if let failure { throw failure }
                    if isLost { return nil }
                    return identity ?? Self.identity
                }
            },
            stamp: { path, isCancelled in
                if isCancelled() { throw CancellationError() }
                let (version, isDeleted) = self.condition.withLock {
                    (self.versions[path] ?? 0, self.deleted.contains(path))
                }
                if isDeleted { return nil }
                return FileOperationQueue.SourceStamp(items: [
                    path: .read(device: 1, inode: 1, type: 0, size: 10, modified: version)
                ])
            },
            sourceHolding: { _, _ throws(FileOperationError) in nil },
            log: { self.events.append("log \($0)") }, deleteMade: delete,
            deleteWhole: delete)
    }

    /// Runs on the copy's thread.
    fileprivate func copy(
        _ source: String, to destination: String, copier: FakeCopier,
        progress: (CopyProgress) -> Void
    ) throws -> CopyProgress {
        events.append("copy \(source)")
        let steps = condition.withLock { progressSteps }
        for step in 0..<steps { progress(CopyProgress(bytes: Int64(step + 1), files: 0)) }
        if steps > 0 { events.append("reported \(source)") }
        let outcome: Result<Void, any Error> = condition.withLock {
            while !allReleased, !released.contains(source), !copier.isCancelled {
                condition.wait()
            }
            if copier.isCancelled, !finishesDespiteCancel.contains(source) {
                return .failure(cancelFailures[source] ?? CancellationError())
            }
            if let failure = copyFailures[source] { return .failure(failure) }
            return .success(())
        }
        do {
            try outcome.get()
        } catch {
            events.append("copy failed \(source)")
            throw error
        }
        events.append("copied \(source) to \(destination)")
        condition.withLock {
            if changedByCopy.contains(source) { versions[source, default: 0] += 1 }
            if deletedByCopy.contains(source) { deleted.insert(source) }
        }
        return CopyProgress(bytes: 10, files: 1)
    }

    fileprivate func wake() {
        condition.withLock { condition.broadcast() }
    }
}

final class FakeCopier: FileOperationQueue.Copier, @unchecked Sendable {
    private let files: FakeFiles
    private let lock = NSLock()
    private var cancelled = false

    init(files: FakeFiles) {
        self.files = files
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func copy(
        _ source: String, to destination: String, progress: (CopyProgress) -> Void
    ) throws -> CopyProgress {
        try files.copy(source, to: destination, copier: self, progress: progress)
    }

    func pause() { files.events.append("pause") }
    func resume() { files.events.append("resume") }

    func cancel() {
        lock.withLock { cancelled = true }
        files.wake()
    }
}

/// Answers the queue's questions with the answers a test gives, in order, and logs each one.
/// A question with no answer given waits for one.
final class Prompter: @unchecked Sendable {
    let conflicts = EventLog<ConflictRequest>()
    let confirms = EventLog<ConfirmRequest>()
    private let lock = NSLock()
    private var resolutions: [ConflictResolution] = []
    private var confirmations: [Bool] = []

    func answer(_ resolution: ConflictResolution) {
        lock.withLock { resolutions.append(resolution) }
    }

    func answer(confirming: Bool) {
        lock.withLock { confirmations.append(confirming) }
    }

    var prompts: FileOperationQueue.Prompts {
        FileOperationQueue.Prompts(
            resolve: { request in
                self.conflicts.append(request)
                while true {
                    if let answer = self.lock.withLock({ self.resolutions.popFirst() }) {
                        return answer
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            },
            confirm: { request in
                self.confirms.append(request)
                while true {
                    if let answer = self.lock.withLock({ self.confirmations.popFirst() }) {
                        return answer
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            })
    }
}

extension Array {
    fileprivate mutating func popFirst() -> Element? {
        isEmpty ? nil : removeFirst()
    }
}

/// What the queue told its observer and each operation's `onFinish`.
final class Watcher: @unchecked Sendable {
    let snapshots = EventLog<[FileOperationQueue.Snapshot]>()
    let finished = EventLog<FileOperationQueue.Snapshot>()

    func state(of id: FileOperationQueue.ID) -> OperationState? {
        finished.all.first { $0.id == id }?.state
    }

    func waitUntilFinished(_ ids: FileOperationQueue.ID...) async -> Bool {
        await finished.wait { done in ids.allSatisfy { id in done.contains { $0.id == id } } }
    }

    /// Waits until a snapshot has shown the operation in `phase`.
    func waitUntil(_ id: FileOperationQueue.ID, is phase: OperationState.Phase) async -> Bool {
        await snapshots.wait { sent in
            sent.contains { $0.contains { $0.id == id && $0.state.phase == phase } }
        }
    }
}

func makeQueue<C: Clock<Duration>>(
    _ files: FakeFiles, _ watcher: Watcher, prompter: Prompter = Prompter(),
    clock: C = ContinuousClock()
) -> FileOperationQueue {
    FileOperationQueue(fileSystem: files.fileSystem(), prompts: prompter.prompts, clock: clock) {
        watcher.snapshots.append($0)
    }
}

func enqueue(
    _ queue: FileOperationQueue, _ operation: FileOperation, _ watcher: Watcher
) async -> FileOperationQueue.ID {
    await queue.enqueue(operation) { watcher.finished.append($0) }
}

/// Lets work that would break an expectation have the time to do it.
func pause() async throws {
    try await Task.sleep(for: .milliseconds(100))
}

@Test func copiesToOneVolumeRunOneAfterAnotherAndToTwoVolumesAtOnce() async throws {
    let files = FakeFiles()
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let first = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    let second = await enqueue(queue, .copy(["/S/b"], into: "/A/inner"), watcher)
    let move = await enqueue(queue, .move(["/S/c"], into: "/A"), watcher)
    let otherVolume = await enqueue(queue, .copy(["/S/d"], into: "/B"), watcher)

    // An operation still being planned can be overtaken by a later one, so any of the three on
    // `/A` may go first; one at a time does.
    let onA = ["/S/a", "/S/b", "/S/c"]
    var released: Set<String> = []
    for count in 1...3 {
        #expect(
            await files.events.wait { events in
                events.contains("copy /S/d")
                    && onA.filter { events.contains("copy \($0)") }.count == count
            })
        try await pause()
        let started = onA.filter { files.events.all.contains("copy \($0)") }
        #expect(started.count == count)
        let running = try #require(started.first { !released.contains($0) })
        released.insert(running)
        files.release(running)
    }
    files.release("/S/d")
    #expect(await watcher.waitUntilFinished(first, second, move, otherVolume))
    for id in [first, second, move, otherVolume] {
        #expect(watcher.state(of: id)?.phase == .done)
    }
    #expect(
        watcher.state(of: move)?.record.changes == [.moved(from: "/S/c", to: "/A/c")])
}

@Test func aRenameDuringALongCopyFinishesFirstOutsideTheLanes() async throws {
    let files = FakeFiles()
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let copy = await enqueue(queue, .copy(["/S/album"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/album") })

    let rename = await enqueue(queue, .rename("/S/notes.txt", to: "todo.txt"), watcher)
    let renameOnTheCopysVolume = await enqueue(queue, .rename("/A/notes.txt", to: "b.txt"), watcher)
    let move = await enqueue(queue, .move(["/A/x"], into: "/A/sorted"), watcher)
    let trash = await enqueue(queue, .trash(["/A/old"]), watcher)
    let newFolder = await enqueue(queue, .newFolder(in: "/A"), watcher)

    #expect(await watcher.waitUntilFinished(rename, renameOnTheCopysVolume, move, trash, newFolder))
    #expect(watcher.state(of: renameOnTheCopysVolume)?.phase == .done)
    #expect(watcher.state(of: copy) == nil)
    #expect(
        watcher.state(of: rename)?.record.changes == [
            .moved(from: "/S/notes.txt", to: "/S/todo.txt")
        ])
    #expect(watcher.state(of: move)?.record.changes == [.moved(from: "/A/x", to: "/A/sorted/x")])
    #expect(
        watcher.state(of: trash)?.record.changes == [
            .trashed(from: "/A/old", to: URL(fileURLWithPath: "/A/.Trashes/501/old"))
        ])
    #expect(
        watcher.state(of: newFolder)?.record.changes == [
            .created("/A/untitled folder", from: .newFolder)
        ])
    #expect(!files.events.all.contains { $0.hasPrefix("copy failed") })

    files.releaseAll()
    #expect(await watcher.waitUntilFinished(copy))
    #expect(
        watcher.state(of: copy)?.record.changes == [
            .created("/A/album", from: .copy(of: "/S/album"))
        ])
}

@Test func anOperationTouchingAnItemACopyReadsOrWritesIsRefusedNamingIt() async throws {
    let files = FakeFiles()
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let copy = await enqueue(queue, .copy(["/S/album"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/album") })

    let refused: [(FileOperation, String)] = [
        (.rename("/S/album/01.flac", to: "one.flac"), "/S/album/01.flac"),
        (.trash(["/S/album"]), "/S/album"),
        (.move(["/S"], into: "/B"), "/S"),
        (.rename("/A/album", to: "Album"), "/A/album"),
        (.copy(["/B/album"], into: "/A"), "/A/album"),
        // APFS compares names without case, so these name the same items.
        (.rename("/s/ALBUM/01.flac", to: "one.flac"), "/s/ALBUM/01.flac"),
        (.trash(["/S/Album/"]), "/S/Album/"),
    ]
    for (operation, path) in refused {
        let id = await enqueue(queue, operation, watcher)
        #expect(await watcher.waitUntilFinished(id))
        #expect(watcher.state(of: id)?.phase == .refused(.inUse(path: path)), "\(operation)")
    }
    // Reading the same items doesn't change them, so a second copy may run beside the first.
    let secondCopy = await enqueue(queue, .copy(["/S/album"], into: "/B"), watcher)
    let unrelated = await enqueue(queue, .rename("/S/other", to: "renamed"), watcher)
    #expect(await watcher.waitUntilFinished(unrelated))
    #expect(watcher.state(of: unrelated)?.phase == .done)
    #expect(!files.events.all.contains { $0.hasPrefix("trash") || $0.contains("01.flac") })

    files.releaseAll()
    #expect(await watcher.waitUntilFinished(copy, secondCopy))
    #expect(watcher.state(of: secondCopy)?.phase == .done)
}

@Test func aFolderIntoItsOwnSubfolderIsRefusedAtPlanTime() async throws {
    let files = FakeFiles(releasingAll: true)
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .copy(["/S/album"], into: "/S/album/disc 1"), watcher)

    #expect(await watcher.waitUntilFinished(id))
    #expect(watcher.state(of: id)?.phase == .refused(.intoItself(source: "/S/album")))
    #expect(files.events.all.isEmpty)
}

@Test func aCrossVolumeMoveRemovesEachSourceOnlyAfterItsCopySucceeds() async throws {
    let files = FakeFiles(releasingAll: true)
    let denied = FileOperationError(reason: .permissionDenied, path: "/S/b", errno: EACCES)
    files.failCopy(of: "/S/b", with: denied)
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .move(["/S/a", "/S/b", "/S/c"], into: "/A"), watcher)

    #expect(await watcher.waitUntilFinished(id))
    #expect(
        files.events.all.filter { !$0.hasPrefix("inspect") } == [
            "copy /S/a", "copied /S/a to /A/a", "delete /S/a",
            "copy /S/b", "copy failed /S/b",
            "copy /S/c", "copied /S/c to /A/c", "delete /S/c",
        ])
    let state = try #require(watcher.state(of: id))
    #expect(state.phase == .failed)
    #expect(state.errors == [denied])
    #expect(
        state.record.changes == [
            .moved(from: "/S/a", to: "/A/a"), .moved(from: "/S/c", to: "/A/c"),
        ])
    #expect(state.progress.itemsDone == 3)
}

/// A source that changed while it was copied to another volume is kept and reported, and its
/// copy stays, recorded as made, so an undo trashes the copy; the next item moves as usual.
@Test func aCrossVolumeMoveKeepsASourceThatChangedWhileItWasCopied() async throws {
    let files = FakeFiles(releasingAll: true)
    files.changeDuringCopy(of: "/S/a")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .move(["/S/a", "/S/b"], into: "/A"), watcher)

    #expect(await watcher.waitUntilFinished(id))
    #expect(
        files.events.all.filter { !$0.hasPrefix("inspect") } == [
            "copy /S/a", "copied /S/a to /A/a",
            "copy /S/b", "copied /S/b to /A/b", "delete /S/b",
        ])
    let state = try #require(watcher.state(of: id))
    #expect(state.phase == .failed)
    #expect(
        state.errors == [FileOperationError(reason: .changedDuringMove, path: "/S/a", errno: nil)])
    #expect(
        state.record.changes == [
            .created("/A/a", from: .copy(of: "/S/a")), .moved(from: "/S/b", to: "/A/b"),
        ])
}

/// A copy that is gone by the time its source would be deleted keeps the source.
@Test func aCrossVolumeMoveKeepsItsSourceWhenItsCopyIsGone() async throws {
    let files = FakeFiles(releasingAll: true)
    files.lose("/A/a")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .move(["/S/a"], into: "/A"), watcher)

    #expect(await watcher.waitUntilFinished(id))
    #expect(!files.events.all.contains { $0.hasPrefix("delete") })
    let state = try #require(watcher.state(of: id))
    #expect(state.errors == [FileOperationError(reason: .sourceGone, path: "/A/a", errno: ENOENT)])
    #expect(state.record.changes.isEmpty)
}

/// A source someone else deleted while it was copied is reported gone, not changed, and its
/// copy stays.
@Test func aCrossVolumeMoveReportsASourceDeletedWhileItWasCopiedAsGone() async throws {
    let files = FakeFiles(releasingAll: true)
    files.deleteDuringCopy(of: "/S/a")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .move(["/S/a"], into: "/A"), watcher)

    #expect(await watcher.waitUntilFinished(id))
    #expect(!files.events.all.contains { $0.hasPrefix("delete") })
    let state = try #require(watcher.state(of: id))
    #expect(state.errors == [FileOperationError(reason: .sourceGone, path: "/S/a", errno: ENOENT)])
    #expect(state.record.changes == [.created("/A/a", from: .copy(of: "/S/a"))])
}

/// A cancel that arrives as the copy returns stops the check of the source, so neither the
/// source nor the copy is deleted, and the copy is recorded as made, for an undo to trash.
@Test func aCancelAsACrossVolumeMovesCopyReturnsKeepsTheSourceAndTheCopy() async throws {
    let files = FakeFiles()
    files.finishDespiteCancel(of: "/S/a")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .move(["/S/a"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/a") })
    await queue.cancel(id)

    #expect(await watcher.waitUntilFinished(id))
    #expect(files.events.all.contains("copied /S/a to /A/a"))
    #expect(!files.events.all.contains { $0.hasPrefix("delete") })
    let state = try #require(watcher.state(of: id))
    #expect(state.phase == .cancelled(leftBehind: nil))
    #expect(state.record.changes == [.created("/A/a", from: .copy(of: "/S/a"))])
}

@Test func aVolumeErrorStopsTheItemsLeftAfterIt() async throws {
    let files = FakeFiles(releasingAll: true)
    let full = FileOperationError(reason: .noSpace, path: "/A/a", errno: ENOSPC)
    files.failCopy(of: "/S/a", with: full)
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)

    let id = await enqueue(queue, .copy(["/S/a", "/S/b"], into: "/A"), watcher)

    #expect(await watcher.waitUntilFinished(id))
    #expect(!files.events.all.contains("copy /S/b"))
    #expect(watcher.state(of: id)?.phase == .failed)
    #expect(watcher.state(of: id)?.errors == [full])
}

@Test func aCancelSaysWhetherItLeftPartOfTheCopyBehind() async throws {
    let files = FakeFiles()
    let locked = FileOperationError(
        reason: .permissionDenied, path: "/A/locked/file", errno: EPERM)
    files.failCancel(of: "/S/locked", with: locked)
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let clean = await enqueue(queue, .copy(["/S/clean"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/clean") })
    let partial = await enqueue(queue, .copy(["/S/locked"], into: "/B"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/locked") })
    let waiting = await enqueue(queue, .copy(["/S/waiting"], into: "/A"), watcher)
    #expect(await watcher.waitUntil(waiting, is: .queued))

    await queue.cancel(waiting)
    await queue.cancel(clean)
    await queue.cancel(partial)

    #expect(await watcher.waitUntilFinished(clean, partial, waiting))
    #expect(watcher.state(of: clean)?.phase == .cancelled(leftBehind: nil))
    #expect(watcher.state(of: partial)?.phase == .cancelled(leftBehind: locked))
    #expect(watcher.state(of: waiting)?.phase == .cancelled(leftBehind: nil))
    #expect(!files.events.all.contains("copy /S/waiting"))
}

@Test func aLaneStartsItsWaitingOperationsInTheOrderQueued() async throws {
    let files = FakeFiles()
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let first = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/a") })
    files.holdScan(of: "/S/b")
    let second = await enqueue(queue, .copy(["/S/b"], into: "/A"), watcher)
    let third = await enqueue(queue, .copy(["/S/c"], into: "/A"), watcher)
    // The third's plan finishes first; the second is planned before the lane frees.
    #expect(await watcher.waitUntil(third, is: .queued))
    files.letScanGo(of: "/S/b")
    #expect(await watcher.waitUntil(second, is: .queued))

    files.release("/S/a")

    #expect(await files.events.wait { $0.contains("copy /S/b") })
    try await pause()
    #expect(!files.events.all.contains("copy /S/c"))
    files.releaseAll()
    #expect(await watcher.waitUntilFinished(first, second, third))
}

@Test func cancelFinishesAnOperationWhosePlanIsStuckAtOnce() async throws {
    let files = FakeFiles(releasingAll: true)
    files.holdScan(of: "/S/stuck")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let stuck = await enqueue(queue, .copy(["/S/stuck"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("holding scan /S/stuck") })

    await queue.cancel(stuck)

    #expect(await watcher.waitUntilFinished(stuck))
    #expect(watcher.state(of: stuck)?.phase == .cancelled(leftBehind: nil))
    // The lane was never taken, and the plan's late result is dropped.
    let next = await enqueue(queue, .copy(["/S/next"], into: "/A"), watcher)
    #expect(await watcher.waitUntilFinished(next))
    files.letScanGo(of: "/S/stuck")
    try await pause()
    #expect(!files.events.all.contains("copy /S/stuck"))
    #expect(watcher.finished.all.filter { $0.id == stuck }.count == 1)
}

@Test func pauseAndResumeReachTheCopierAndShowInTheState() async throws {
    let files = FakeFiles()
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let id = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/a") })

    await queue.pause(id)
    #expect(await files.events.wait { $0.contains("pause") })
    #expect(
        await watcher.snapshots.wait { $0.last?.first { $0.id == id }?.state.phase == .paused })
    await queue.resume(id)
    #expect(await files.events.wait { $0.contains("resume") })
    #expect(
        await watcher.snapshots.wait { $0.last?.first { $0.id == id }?.state.phase == .running })

    files.releaseAll()
    #expect(await watcher.waitUntilFinished(id))
}

@Test func snapshotsReachTheObserverAtMostTenTimesASecond() async throws {
    let files = FakeFiles()
    files.reportProgress(steps: 200)
    let watcher = Watcher()
    let clock = ManualClock()
    let queue = makeQueue(files, watcher, clock: clock)

    let id = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("reported /S/a") })
    try await pause()

    // The first change goes out at once; everything after it waits for the interval.
    #expect(watcher.snapshots.all.count == 1)
    clock.advance(by: FileOperationQueue.snapshotInterval - .milliseconds(1))
    try await pause()
    #expect(watcher.snapshots.all.count == 1)
    clock.advance(by: .milliseconds(1))
    #expect(await watcher.snapshots.wait { $0.count == 2 })
    let latest = try #require(watcher.snapshots.all.last?.first { $0.id == id })
    #expect(latest.state.phase == .running)
    #expect(latest.state.progress.copied == CopyProgress(bytes: 200, files: 0))
    #expect(
        latest.state.progress.total == TreeSizeWalker.Total(bytes: 10, files: 1, isPartial: false))

    files.releaseAll()
    #expect(await watcher.waitUntilFinished(id))
    try await pause()
    #expect(watcher.snapshots.all.count == 2)
    clock.advance(by: FileOperationQueue.snapshotInterval)
    #expect(await watcher.snapshots.wait { $0.count == 3 })
    let last = try #require(watcher.snapshots.all.last)
    #expect(last.map(\.id) == [id])
    #expect(last.first?.state.phase == .done)
    #expect(last.first?.state.progress.copied == CopyProgress(bytes: 10, files: 1))
    // Nothing is running, so nothing more is sent, not even an empty list.
    clock.advance(by: FileOperationQueue.snapshotInterval)
    clock.advance(by: FileOperationQueue.snapshotInterval)
    try await pause()
    #expect(watcher.snapshots.all.count == 3)
    // A finished operation is in one snapshot, then leaves the list.
    await queue.enqueue(.newFolder(in: "/A"))
    clock.advance(by: FileOperationQueue.snapshotInterval)
    #expect(
        await watcher.snapshots.wait { $0.count >= 4 && $0.last?.contains { $0.id == id } == false }
    )
}

/// Real volumes: trashes only files the test makes on a disk image, and removes them from the
/// image's trash afterwards.
@Suite(.serialized) struct FileOperationQueueDiskTests {
    @Test func trashOnADiskImageRecordsEachTrashURL() async throws {
        let image = try await DiskImage("FileOperationQueueTests")
        let paths = ["one.txt", "two.txt"].map { image.mountPoint + "/" + $0 }
        for path in paths { try Data(path.utf8).write(to: URL(fileURLWithPath: path)) }
        let queue = FileOperationQueue(prompts: .unexpected) { _ in }

        let state = await queue.perform(.trash(paths))

        #expect(state.phase == .done)
        let trashed = state.record.changes.compactMap { change -> URL? in
            guard case .trashed(_, let url) = change else { return nil }
            return url
        }
        #expect(trashed.count == 2)
        for url in trashed {
            #expect(url.path.hasPrefix(image.mountPoint + "/.Trashes/"))
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        for path in paths { #expect(!FileManager.default.fileExists(atPath: path)) }
        for url in trashed { try FileManager.default.removeItem(at: url) }
        try await image.detach()
    }

    @Test func aMoveToADiskImageCopiesThenRemovesEachSourceAndKeepsOneThatFailed() async throws {
        let folder = try TemporaryFolder("FileOperationQueueTests")
        let image = try await DiskImage("FileOperationQueueTests")
        let source = folder.url.path
        try Data("readable".utf8).write(to: URL(fileURLWithPath: source + "/readable.txt"))
        try Data("unreadable".utf8).write(to: URL(fileURLWithPath: source + "/unreadable.txt"))
        #expect(chmod(source + "/unreadable.txt", 0) == 0)
        let queue = FileOperationQueue(prompts: .unexpected) { _ in }

        let state = await queue.perform(
            .move([source + "/readable.txt", source + "/unreadable.txt"], into: image.mountPoint))

        #expect(state.phase == .failed)
        #expect(state.errors.map(\.reason) == [.permissionDenied])
        #expect(
            state.record.changes == [
                .moved(from: source + "/readable.txt", to: image.mountPoint + "/readable.txt")
            ])
        #expect(
            try String(contentsOfFile: image.mountPoint + "/readable.txt", encoding: .utf8)
                == "readable")
        #expect(!FileManager.default.fileExists(atPath: source + "/readable.txt"))
        #expect(FileManager.default.fileExists(atPath: source + "/unreadable.txt"))
        #expect(!FileManager.default.fileExists(atPath: image.mountPoint + "/unreadable.txt"))
        try await image.detach()
    }

    /// A folder holding a read-only folder with a file in it copies whole to another volume,
    /// and duplicates whole on APFS and off it, the read-only folder keeping its mode
    /// (docs/decisions/0150-copying-read-only-folders.md).
    @Test func copiesAndDuplicatesOfAFolderHoldingAReadOnlyOneAreWhole() async throws {
        let folder = try TemporaryFolder("FileOperationQueueTests")
        defer { reopen(under: folder.url.path) }
        let image = try await DiskImage("FileOperationQueueTests")
        defer { reopen(under: image.mountPoint) }
        let source = try makeReadOnlyTree(in: folder.url.path)
        let onImage = image.mountPoint + "/Folder"
        let queue = FileOperationQueue(prompts: .unexpected) { _ in }

        let states = [
            (source + " copy", await queue.perform(.duplicate([source]))),
            (onImage, await queue.perform(.copy([source], into: image.mountPoint))),
            (onImage + " copy", await queue.perform(.duplicate([onImage]))),
        ]

        let expected = try TreeManifest(source)
        #expect(expected.items["sub"]?.mode == UInt16(S_IFDIR | 0o555))
        for (copy, state) in states {
            #expect(state.phase == .done, "\(copy)")
            #expect(state.errors == [], "\(copy)")
            #expect(try TreeManifest(copy) == expected, "\(copy)")
        }
        try await image.detach()
    }

    /// Undo of a duplicate holding a read-only folder trashes the copy whole, as it trashes
    /// any made item (docs/decisions/0072-undo.md).
    @MainActor @Test func undoingADuplicateHoldingAReadOnlyFolderTrashesIt() async throws {
        let image = try await DiskImage("FileOperationQueueTests")
        defer { reopen(under: image.mountPoint) }
        let source = try makeReadOnlyTree(in: image.mountPoint)
        let history = UndoHistory(log: { _ in })
        let queue = followedQueue(history)
        #expect(await queue.perform(.duplicate([source])).phase == .done)
        await history.catchUp(with: queue)

        let undone = try #require(await history.undo(with: queue).value)

        #expect(undone.phase == .done)
        guard case .uncreated(source + " copy", _, let trashed) = undone.record.changes.first
        else {
            Issue.record("the undo recorded \(undone.record.changes) \(undone.errors)")
            return
        }
        #expect(!exists(source + " copy"))
        #expect(try TreeManifest(trashed.path) == TreeManifest(source))
        try await image.detach()
    }

    /// A move to another volume of a tree holding a read-only folder the user owns is a move:
    /// the source goes whole, and Undo brings it back whole with the folder's mode
    /// (docs/decisions/0150-copying-read-only-folders.md).
    @MainActor @Test func aCrossVolumeMoveOfAReadOnlyFolderMovesItAndUndoBringsItBack()
        async throws
    {
        let folder = try TemporaryFolder("FileOperationQueueTests")
        defer { reopen(under: folder.url.path) }
        let image = try await DiskImage("FileOperationQueueTests")
        defer { reopen(under: image.mountPoint) }
        let source = try makeReadOnlyTree(in: folder.url.path)
        for name in ["a.txt", "z.txt"] {
            try Data(name.utf8).write(to: URL(fileURLWithPath: source + "/" + name))
        }
        let before = try TreeManifest(source)
        let moved = image.mountPoint + "/Folder"
        let history = UndoHistory(log: { _ in })
        let queue = followedQueue(history)

        let state = await queue.perform(.move([source], into: image.mountPoint))
        await history.catchUp(with: queue)

        #expect(state.phase == .done)
        #expect(state.errors == [])
        #expect(state.record.changes == [.moved(from: source, to: moved)])
        #expect(!exists(source))
        #expect(try TreeManifest(moved) == before)
        #expect(before.items["sub"]?.mode == UInt16(S_IFDIR | 0o555))

        let undone = try #require(await history.undo(with: queue).value)

        #expect(undone.phase == .done)
        #expect(undone.errors == [])
        #expect(try TreeManifest(source) == before)
        #expect(!exists(moved))
        try await image.detach()
    }

    /// A move to another volume of a tree holding a locked file keeps the whole source, the
    /// lock included, and the copy, recorded as a copy; the failure names the locked file.
    /// Undo trashes the copy and leaves the source whole.
    @MainActor @Test func aCrossVolumeMoveOfATreeHoldingALockedFileKeepsTheSourceWhole()
        async throws
    {
        let folder = try TemporaryFolder("FileOperationQueueTests")
        let source = folder.url.path + "/Folder"
        let locked = source + "/locked.txt"
        try makeFolder(source)
        for name in ["a.txt", "locked.txt", "z.txt"] {
            try Data(name.utf8).write(to: URL(fileURLWithPath: source + "/" + name))
        }
        #expect(chflags(locked, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(locked, 0) }
        let before = try TreeManifest(source)
        let image = try await DiskImage("FileOperationQueueTests")
        let copy = image.mountPoint + "/Folder"
        let history = UndoHistory(log: { _ in })
        let queue = followedQueue(history)

        let state = await queue.perform(.move([source], into: image.mountPoint))
        await history.catchUp(with: queue)

        #expect(state.phase == .failed)
        #expect(state.errors == [FileOperationError(errno: EPERM, path: locked)])
        #expect(state.record.changes == [.created(copy, from: .copy(of: source))])
        #expect(try TreeManifest(source) == before)
        var info = stat()
        #expect(lstat(locked, &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE) != 0)
        #expect(try TreeManifest(copy) == before)

        let undone = try #require(await history.undo(with: queue).value)

        #expect(undone.phase == .done)
        #expect(!exists(copy))
        #expect(try TreeManifest(source) == before)
        try await image.detach()
    }

    /// A replace declined where the volume has no Trash takes its staged copy away whole, a
    /// read-only folder in it included, and leaves the original.
    @Test func aDeclinedReplaceRemovesAStagedCopyHoldingAReadOnlyFolder() async throws {
        let folder = try TemporaryFolder("FileOperationQueueTests")
        defer { reopen(under: folder.url.path) }
        let target = folder.url.path + "/to"
        try makeFolder(folder.url.path + "/from")
        try makeFolder(target + "/Folder")
        try Data("old".utf8).write(to: URL(fileURLWithPath: target + "/Folder/old.txt"))
        let source = try makeReadOnlyTree(in: folder.url.path + "/from")
        var fileSystem = FileOperationQueue.FileSystem.real
        fileSystem.trash = { path throws(FileOperationError) in
            throw FileOperationError(reason: .noTrash, path: path, errno: nil)
        }
        let prompter = Prompter()
        prompter.answer(ConflictResolution(choice: .replace, appliesToAll: false))
        prompter.answer(confirming: false)
        let queue = FileOperationQueue(
            fileSystem: fileSystem, prompts: prompter.prompts, clock: ContinuousClock(),
            onChange: { _ in })

        let state = await queue.perform(.copy([source], into: target))

        #expect(state.phase == .cancelled(leftBehind: nil))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target) == ["Folder"])
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: target + "/Folder") == ["old.txt"])
    }
}

/// A queue over the real file system whose finished operations `history` follows, as the
/// app's windows make theirs.
@MainActor
private func followedQueue(_ history: UndoHistory) -> FileOperationQueue {
    let (finished, feed) = AsyncStream.makeStream(of: FileOperationQueue.Snapshot.self)
    history.follow(finished)
    return FileOperationQueue(
        fileSystem: .real, prompts: .unexpected, clock: ContinuousClock(),
        onChange: { _ in }, onAnyFinish: { feed.yield($0) })
}

/// In `root`, a folder `Folder` holding a read-only folder `sub` that holds a file; its path.
private func makeReadOnlyTree(in root: String) throws -> String {
    try makeFolder(root + "/Folder/sub")
    try Data("inside".utf8).write(to: URL(fileURLWithPath: root + "/Folder/sub/file"))
    guard chmod(root + "/Folder/sub", 0o555) == 0 else {
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
    return root + "/Folder"
}

/// Gives the owner write on every folder under `root`, so the test's folder can go.
private func reopen(under root: String) {
    let found = FileManager.default.enumerator(atPath: root)
    while let relative = found?.nextObject() as? String {
        var info = stat()
        let path = root + "/" + relative
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
        _ = chmod(path, 0o755)
    }
}

// MARK: Drop folders

@Test func aDropFolderIsMadeHiddenInTheTargetAndRemovedWhenEmpty() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())

    let dropFolder = try await queue.makeDropFolder(in: "/A/photos")
    let name = (dropFolder.path as NSString).lastPathComponent
    #expect(dropFolder.path == "/A/photos/" + name)
    #expect(name.hasPrefix(FileOperationQueue.dropFolderPrefix))
    #expect(await queue.removeDropFolder(dropFolder).isEmpty)

    #expect(
        files.events.all == [
            "list /A/photos", "make folder /A/photos/\(name)", "list \(dropFolder.path)",
            "remove folder \(dropFolder.path)",
        ])
}

@Test func whatADropLeftInItsFolderGoesToTheTrashNotAway() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())
    let dropFolder = try await queue.makeDropFolder(in: "/A")
    files.put(["skipped.jpg"], in: dropFolder.path)

    #expect(await queue.removeDropFolder(dropFolder).isEmpty)

    #expect(files.events.all.contains("trash \(dropFolder.path)/skipped.jpg"))
    #expect(files.events.all.last == "remove folder \(dropFolder.path)")
    #expect(!files.events.all.contains { $0.hasPrefix("delete ") })
}

@Test func withNoTrashADropFolderIsLeftAndTheFailureReturned() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())
    let dropFolder = try await queue.makeDropFolder(in: "/A")
    files.put(["skipped.jpg"], in: dropFolder.path)
    files.removeTrash()

    let errors = await queue.removeDropFolder(dropFolder)

    #expect(
        errors == [
            FileOperationError(
                reason: .noTrash, path: dropFolder.path + "/skipped.jpg", errno: nil)
        ])
    #expect(!files.events.all.contains { $0.hasPrefix("remove folder") || $0.hasPrefix("delete ") })
}

@Test func pendingDropFoldersAreRemovedTogetherOnce() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())
    let first = try await queue.makeDropFolder(in: "/A")
    let second = try await queue.makeDropFolder(in: "/B")
    let removed = try await queue.makeDropFolder(in: "/A")
    _ = await queue.removeDropFolder(removed)

    #expect(await queue.removePendingDropFolders().isEmpty)
    #expect(await queue.removePendingDropFolders().isEmpty)

    let removals = files.events.all.filter { $0.hasPrefix("remove folder") }
    #expect(
        Set(removals) == Set([first, second, removed].map { "remove folder \($0.path)" }))
    #expect(removals.count == 3)
}

@Test func aReportedFailureShowsAsAFinishedFailedOperation() async throws {
    let watcher = Watcher()
    let queue = makeQueue(FakeFiles(), watcher)
    let error = FileOperationError(reason: .permissionDenied, path: "/A", errno: EACCES)
    let operation = FileOperation.receive(name: nil, app: "Mail", into: "/A")

    await queue.report(operation, errors: [error])

    #expect(
        await watcher.snapshots.wait { sent in
            sent.contains { snapshots in
                snapshots.contains {
                    $0.operation == operation && $0.state.phase == .failed
                        && $0.state.errors == [error]
                }
            }
        })
}

@Test func aDropFolderRemovedAtQuitIsLeftAloneByItsDropLater() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())
    let dropFolder = try await queue.makeDropFolder(in: "/A")

    #expect(await queue.removePendingDropFolders().isEmpty)
    #expect(await queue.removeDropFolder(dropFolder).isEmpty)

    #expect(files.events.all.filter { $0.hasPrefix("remove folder") }.count == 1)
}

@Test func aDropFolderItsDropRemovedIsLeftAloneAtQuit() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())
    let first = try await queue.makeDropFolder(in: "/A")
    let second = try await queue.makeDropFolder(in: "/B")

    // Both at once: the quit's removal and the drop's, in either order.
    async let atQuit = queue.removePendingDropFolders()
    async let byDrop = queue.removeDropFolder(second)
    #expect(await atQuit.isEmpty)
    #expect(await byDrop.isEmpty)

    let removals = files.events.all.filter { $0.hasPrefix("remove folder") }
    #expect(removals.sorted() == ["remove folder \(first.path)", "remove folder \(second.path)"])
}

@Test func aDropFolderIsListedWithoutFollowingASymlinkInItsPlace() throws {
    let root = try TemporaryFolder("FileOperationQueueTests")
    let real = root.url.appending(path: "real")
    try makeFolder(real)
    try Data("x".utf8).write(to: real.appending(path: "x"))
    let link = root.url.appending(path: "link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real.path)
    let listNames = FileOperationQueue.FileSystem.real.listNames

    #expect(try listNames(real.path) == ["x"])
    #expect(throws: FileOperationError.self) { try listNames(link) }
}

@Test func makingADropFolderFirstRemovesEmptyFoldersEarlierRunsLeftBesideIt() async throws {
    let files = FakeFiles()
    let queue = makeQueue(files, Watcher())
    let staging = FileOperationQueue.stagingFolderPrefix + "stale"
    let drop = FileOperationQueue.dropFolderPrefix + "stale"
    let full = FileOperationQueue.dropFolderPrefix + "full"
    files.put(["photo.jpg", staging, drop, full, ".searcher-other"], in: "/A")
    files.fill("/A/" + full)

    let dropFolder = try await queue.makeDropFolder(in: "/A")

    #expect(
        files.events.all == [
            "list /A", "remove folder /A/\(staging)", "remove folder /A/\(drop)",
            "not empty /A/\(full)", "make folder \(dropFolder.path)",
        ])
}

// MARK: Quitting

@Test func cancelAllStopsEveryUnfinishedOperationAndReturnsOnceEachHasFinished() async throws {
    let files = FakeFiles()
    files.holdScan(of: "/S/planning")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let running = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("copy /S/a") })
    let waiting = await enqueue(queue, .copy(["/S/b"], into: "/A"), watcher)
    #expect(await watcher.waitUntil(waiting, is: .queued))
    let planning = await enqueue(queue, .copy(["/S/planning"], into: "/B"), watcher)
    #expect(await files.events.wait { $0.contains("holding scan /S/planning") })

    await queue.cancelAllAndWait()

    for id in [running, waiting, planning] {
        #expect(watcher.state(of: id)?.phase == .cancelled(leftBehind: nil))
    }
    #expect(!files.events.all.contains { $0.hasPrefix("copied") })
    files.letScanGo(of: "/S/planning")
}

/// A copier whose copy ignores a cancel until the test lets it go, as one blocked on a share
/// that stopped answering does.
private final class StuckCopier: FileOperationQueue.Copier, @unchecked Sendable {
    let events: EventLog<String>
    let gate = DispatchSemaphore(value: 0)

    init(events: EventLog<String>) {
        self.events = events
    }

    func copy(
        _ source: String, to destination: String, progress: (CopyProgress) -> Void
    ) throws -> CopyProgress {
        events.append("stuck copy \(source)")
        gate.wait()
        throw CancellationError()
    }

    func pause() {}
    func resume() {}
    func cancel() {}
}

@Test func cancelAllGivesUpAtItsDeadlineWhileACopyIgnoresTheCancel() async throws {
    let files = FakeFiles()
    let copier = StuckCopier(events: files.events)
    var fileSystem = files.fileSystem()
    fileSystem.makeCopier = { copier }
    let watcher = Watcher()
    let queue = FileOperationQueue(
        fileSystem: fileSystem, prompts: Prompter().prompts, clock: ContinuousClock()
    ) { watcher.snapshots.append($0) }
    let id = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    #expect(await files.events.wait { $0.contains("stuck copy /S/a") })
    let clock = ContinuousClock()

    #expect(await !queue.cancelAll(by: clock.now.advanced(by: .milliseconds(50)), clock: clock))

    copier.gate.signal()
    #expect(await watcher.waitUntilFinished(id))
    #expect(await queue.cancelAll(by: clock.now.advanced(by: .seconds(5)), clock: clock))
}

/// Cancels everything and says whether it finished without waiting for what the caller holds
/// back. Each caller keeps its operation from ending by itself until after this returns, so a
/// cancel-all that waited for it would run into the deadline. The deadline is long because a
/// parallel test run can keep the cooperative pool busy for seconds; no bound on the time taken
/// would hold there.
private func cancelAllFinishesAtOnce(_ queue: FileOperationQueue) async -> Bool {
    let clock = ContinuousClock()
    return await queue.cancelAll(by: clock.now.advanced(by: .seconds(30)), clock: clock)
}

/// A cancel finishes an operation still planning at once, before cancel-all waits for it.
@Test func cancelAllReturnsAtOnceWhenOnlyAPlanningCopyIsLeft() async throws {
    let files = FakeFiles()
    files.holdScan(of: "/S/planning")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let planning = await enqueue(queue, .copy(["/S/planning"], into: "/B"), watcher)
    #expect(await files.events.wait { $0.contains("holding scan /S/planning") })

    #expect(await cancelAllFinishesAtOnce(queue))

    #expect(watcher.state(of: planning)?.phase == .cancelled(leftBehind: nil))
    files.letScanGo(of: "/S/planning")
}

/// A cancel finishes an operation waiting for an answer at once, as it does one queued in its
/// lane. A queued one always has a running one ahead of it, whose end would wake the wait, so
/// this is the case where nothing else does.
@Test func cancelAllReturnsAtOnceWhenOnlyAnOperationWaitingForAnAnswerIsLeft() async throws {
    let files = FakeFiles()
    files.place("/A/a")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let asking = await enqueue(queue, .copy(["/S/a"], into: "/A"), watcher)
    #expect(await watcher.waitUntil(asking, is: .waitingForAnswer))

    #expect(await cancelAllFinishesAtOnce(queue))

    #expect(watcher.state(of: asking)?.phase == .cancelled(leftBehind: nil))
}

/// A press marks the queue: a copy, and a move to another volume still in its pre-scan, are
/// skipped; a move within a volume still being planned is awaited, and `finishedCount` waits
/// for it until it finishes or `pressWait` passes on the queue's clock.
@Test(.timeLimit(.minutes(2))) func aPressWaitsOnlyForOperationsThatTakeMilliseconds()
    async throws
{
    let files = FakeFiles()
    let watcher = Watcher()
    let clock = ManualClock()
    let queue = makeQueue(files, watcher, clock: clock)
    let copy = await enqueue(queue, .copy(["/S/album"], into: "/A"), watcher)
    files.holdScan(of: "/A/far")
    let across = await enqueue(queue, .move(["/A/far"], into: "/B"), watcher)
    #expect(await files.events.wait { $0.contains("holding scan /A/far") })
    files.holdVolume(of: "/A/in")
    let within = await enqueue(queue, .move(["/A/near"], into: "/A/in"), watcher)
    #expect(await files.events.wait { $0.contains("holding volume /A/in") })

    let mark = queue.markPress()

    #expect(mark.skipped == [copy, across])
    #expect(mark.awaited == [within])
    let counts = EventLog<Set<FileOperationQueue.ID>>()
    Task { counts.append(await queue.finishedCount(awaiting: mark.awaited).settled) }
    try await pause()
    #expect(counts.all.isEmpty)
    clock.advance(by: FileOperationQueue.pressWait)
    #expect(await counts.wait { $0 == [[within]] })
    files.letScanGo(of: "/A/far")
    files.letVolumeGo(of: "/A/in")
    files.releaseAll()
    #expect(await watcher.waitUntilFinished(copy, across, within))
}

/// Quitting reads `unfinishedCount` the moment Cmd-Q is pressed, before any snapshot of a copy
/// just queued; a reported drop failure, finished as it is made, isn't counted.
@Test func unfinishedCountCountsASubmissionAtOnceUntilItFinishes() async throws {
    let files = FakeFiles()
    files.holdScan(of: "/S/held")
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    #expect(queue.unfinishedCount == 0)

    await queue.report(
        .receive(name: nil, app: "Mail", into: "/A"),
        errors: [FileOperationError(reason: .unreachable, path: "/A", errno: ETIMEDOUT)])
    #expect(queue.unfinishedCount == 0)

    let held = queue.submit(.copy(["/S/held"], into: "/B"))
    #expect(queue.unfinishedCount == 1)
    let trash = queue.submit(.trash(["/A/old"]))
    #expect(queue.unfinishedCount == 2)
    #expect(await files.events.wait { $0.contains("holding scan /S/held") })
    try await pause()
    #expect(queue.unfinishedCount >= 1)

    files.letScanGo(of: "/S/held")
    files.releaseAll()
    _ = await held.value
    _ = await trash.value
    #expect(queue.unfinishedCount == 0)
}

/// An operation leaves the intake before `onAnyFinish` hears of it, so an undo press that finds
/// it unfinished always hears of its end after the press.
@Test(.timeLimit(.minutes(2))) func anOperationLeavesTheIntakeBeforeOnAnyFinishHearsOfIt()
    async throws
{
    let files = FakeFiles()
    let unfinished = EventLog<Int>()
    let box = QueueBox()
    let queue = FileOperationQueue(
        fileSystem: files.fileSystem(), prompts: Prompter().prompts, clock: ContinuousClock(),
        onChange: { _ in },
        onAnyFinish: { _ in unfinished.append(box.queue?.unfinishedCount ?? -1) })
    box.queue = queue

    _ = await queue.perform(.rename("/A/a", to: "b"))

    #expect(await unfinished.wait { !$0.isEmpty })
    #expect(unfinished.all == [0])
}

/// Each way in tags its operation with the window's workspace bound around the call, and the
/// snapshots carry it; one queued outside any window carries none.
@Test func anOperationCarriesTheWorkspaceItWasQueuedIn() async throws {
    let watcher = Watcher()
    let queue = makeQueue(FakeFiles(releasingAll: true), watcher)
    let (first, second, third) = (UUID(), UUID(), UUID())
    let error = FileOperationError(reason: .permissionDenied, path: "/A", errno: EACCES)
    let reported = FileOperation.receive(name: nil, app: "Mail", into: "/A")
    let renamed = FileOperation.rename("/A/a", to: "b")

    let submitted = FileOperationQueue.$workspace.withValue(first) { queue.submit(renamed) }
    let enqueued = await FileOperationQueue.$workspace.withValue(second) {
        await queue.enqueue(.newFolder(in: "/A"))
    }
    await FileOperationQueue.$workspace.withValue(third) {
        await queue.report(reported, errors: [error])
    }
    let untagged = await queue.enqueue(.newFolder(in: "/B"))
    _ = await submitted.value

    #expect(
        await watcher.snapshots.wait { sent in
            let seen = sent.flatMap { $0 }
            return seen.contains { $0.operation == renamed && $0.workspace == first }
                && seen.contains { $0.id == enqueued && $0.workspace == second }
                && seen.contains { $0.operation == reported && $0.workspace == third }
                && seen.contains { $0.id == untagged && $0.workspace == nil }
        })
}

/// The queue names the window an unfinished operation was queued in, for its question's sheet,
/// and forgets it once the operation finishes.
@Test func theQueueNamesTheWorkspaceOfAnUnfinishedOperation() async throws {
    let files = FakeFiles()
    let watcher = Watcher()
    let queue = makeQueue(files, watcher)
    let workspace = UUID()

    let id = await FileOperationQueue.$workspace.withValue(workspace) {
        await enqueue(queue, .copy(["/A/a"], into: "/B"), watcher)
    }

    #expect(queue.workspace(of: id) == workspace)
    files.releaseAll()
    #expect(await watcher.waitUntilFinished(id))
    #expect(queue.workspace(of: id) == nil)
}

/// The queue a callback made before it reads, set once it is made.
private final class QueueBox: @unchecked Sendable {
    // `lock` guards `stored`.
    private let lock = NSLock()
    private var stored: FileOperationQueue?

    var queue: FileOperationQueue? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// MARK: Real files

/// The real copier, then `afterCopy` on the source once each copy returns: a change made as
/// the copy ends, before the source would be deleted.
private final class ChangingCopier: FileOperationQueue.Copier, @unchecked Sendable {
    private let copier = FileCopier()
    private let afterCopy: @Sendable (String) throws -> Void

    init(afterCopy: @escaping @Sendable (String) throws -> Void) {
        self.afterCopy = afterCopy
    }

    func copy(
        _ source: String, to destination: String, progress: (CopyProgress) -> Void
    ) throws -> CopyProgress {
        let copied = try copier.copy(source, to: destination, progress: progress)
        try afterCopy(source)
        return copied
    }

    func pause() { copier.pause() }
    func resume() { copier.resume() }
    func cancel() { copier.cancel() }
}

/// A queue over the real file system, except that paths at or under `other` are on another
/// volume, so a move there copies and then deletes as one between disks does, and that
/// `afterCopy` runs on each source its copy returns.
private func crossVolumeQueue(
    to other: String, afterCopy: @escaping @Sendable (String) throws -> Void = { _ in }
) -> FileOperationQueue {
    var fileSystem = FileOperationQueue.FileSystem.real
    fileSystem.volumeOf = { path throws(ListingError) in
        isPath(path, atOrUnder: other) ? volumeB : volumeA
    }
    fileSystem.makeCopier = { ChangingCopier(afterCopy: afterCopy) }
    return FileOperationQueue(
        fileSystem: fileSystem, prompts: .unexpected, clock: ContinuousClock()
    ) { _ in }
}

private func contents(of path: String) throws -> String {
    try String(contentsOfFile: path, encoding: .utf8)
}

@Test func aCrossVolumeMoveOfRealFilesDeletesEachSourceOnceItsCopyIsThere() async throws {
    let folder = try TemporaryFolder("FileOperationQueueTests")
    let root = folder.url.path
    try makeFolder(root + "/src/album/disc 1")
    try makeFolder(root + "/dst")
    try Data("one".utf8).write(to: URL(fileURLWithPath: root + "/src/album/disc 1/one.txt"))
    try Data("a".utf8).write(to: URL(fileURLWithPath: root + "/src/a.txt"))
    let queue = crossVolumeQueue(to: root + "/dst")

    let state = await queue.perform(
        .move([root + "/src/album", root + "/src/a.txt"], into: root + "/dst"))

    #expect(state.phase == .done)
    #expect(
        state.record.changes == [
            .moved(from: root + "/src/album", to: root + "/dst/album"),
            .moved(from: root + "/src/a.txt", to: root + "/dst/a.txt"),
        ])
    #expect(try FileManager.default.contentsOfDirectory(atPath: root + "/src").isEmpty)
    #expect(try contents(of: root + "/dst/album/disc 1/one.txt") == "one")
    #expect(try contents(of: root + "/dst/a.txt") == "a")
}

/// A file that grew while it was copied is kept with its new bytes, beside the copy of the old.
@Test func aCrossVolumeMoveOfARealFileThatGrewWhileItWasCopiedKeepsIt() async throws {
    let folder = try TemporaryFolder("FileOperationQueueTests")
    let root = folder.url.path
    try makeFolder(root + "/src")
    try makeFolder(root + "/dst")
    let source = root + "/src/a.txt"
    try Data("a".utf8).write(to: URL(fileURLWithPath: source))
    let queue = crossVolumeQueue(to: root + "/dst") { path in
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" and more".utf8))
        try handle.close()
    }

    let state = await queue.perform(.move([source], into: root + "/dst"))

    #expect(state.phase == .failed)
    #expect(
        state.errors == [FileOperationError(reason: .changedDuringMove, path: source, errno: nil)])
    #expect(state.record.changes == [.created(root + "/dst/a.txt", from: .copy(of: source))])
    #expect(try contents(of: source) == "a and more")
    #expect(try contents(of: root + "/dst/a.txt") == "a")
}

/// A folder is checked item by item: a file deep inside that was rewritten at the same size
/// while the folder was copied, told apart only by its modification time, keeps the folder.
@Test func aCrossVolumeMoveKeepsARealFolderAFileInWhichChangedWhileItWasCopied() async throws {
    let folder = try TemporaryFolder("FileOperationQueueTests")
    let root = folder.url.path
    try makeFolder(root + "/src/album/disc 1")
    try makeFolder(root + "/dst")
    let file = root + "/src/album/disc 1/one.txt"
    try Data("one".utf8).write(to: URL(fileURLWithPath: file))
    let queue = crossVolumeQueue(to: root + "/dst") { _ in
        try Data("ONE".utf8).write(to: URL(fileURLWithPath: file))
        var times = [
            timespec(tv_sec: 1_000_000, tv_nsec: 0), timespec(tv_sec: 1_000_000, tv_nsec: 0),
        ]
        guard utimensat(AT_FDCWD, file, &times, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    let state = await queue.perform(.move([root + "/src/album"], into: root + "/dst"))

    #expect(
        state.errors == [
            FileOperationError(reason: .changedDuringMove, path: root + "/src/album", errno: nil)
        ])
    #expect(try contents(of: file) == "ONE")
    #expect(try contents(of: root + "/dst/album/disc 1/one.txt") == "one")
}

/// A destination reached through a symlink into the source is the source's own subfolder: the
/// copy is refused, as one spelled with the subfolder's own path is, and nothing is written.
@Test func aCopyIntoASymlinkedSubfolderOfTheSourceIsRefused() async throws {
    let folder = try TemporaryFolder("FileOperationQueueTests")
    let root = folder.url.path
    try makeFolder(root + "/A/sub")
    try FileManager.default.createSymbolicLink(
        atPath: root + "/L", withDestinationPath: root + "/A/sub")
    let queue = FileOperationQueue(prompts: .unexpected) { _ in }

    for operation in [
        FileOperation.copy([root + "/A"], into: root + "/L"),
        .move([root + "/A"], into: root + "/L"),
        .copy([root + "/A"], into: root + "/L/.."),
    ] {
        let state = await queue.perform(operation)
        #expect(state.phase == .refused(.intoItself(source: root + "/A")), "\(operation)")
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root + "/A/sub").isEmpty)
}

/// A symlink to a folder beside the source leads out of it, so the copy goes ahead.
@Test func aCopyIntoASiblingReachedThroughASymlinkRuns() async throws {
    let folder = try TemporaryFolder("FileOperationQueueTests")
    let root = folder.url.path
    try makeFolder(root + "/A/sub")
    try makeFolder(root + "/B")
    try FileManager.default.createSymbolicLink(
        atPath: root + "/M", withDestinationPath: root + "/B")
    let queue = FileOperationQueue(prompts: .unexpected) { _ in }

    let state = await queue.perform(.copy([root + "/A"], into: root + "/M"))

    #expect(state.phase == .done)
    var isFolder: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: root + "/B/A/sub", isDirectory: &isFolder))
    #expect(isFolder.boolValue)
}
