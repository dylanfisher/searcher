import Base
import Foundation
import TestSupport
import Testing
import os

/// Trashes only items these tests create, on disk images, so nothing reaches the user's Trash.
@Suite(.serialized) struct TrasherTests {
    @Test func trashOnADiskImageReturnsAnExistingURLInThatVolumesTrash() async throws {
        let image = try await DiskImage("TrasherTests")
        let file = image.mountPoint + "/report.txt"
        try Data("report".utf8).write(to: URL(fileURLWithPath: file))

        let trashed = try Trasher().trash(file)

        #expect(trashed.path.hasPrefix(image.mountPoint + "/.Trashes/\(getuid())/"))
        #expect(try String(contentsOf: trashed, encoding: .utf8) == "report")
        #expect(!FileManager.default.fileExists(atPath: file))
        try Trasher.deletePermanently(trashed.path)
        try await image.detach()
    }

    /// The error `FileManager.trashItem` gives where a volume has no trash. Whether a real share
    /// gives this one is checked on SMB at the milestone check.
    @Test func noTrashThrowsNoTrashAndKeepsTheItem() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let file = folder.url.appending(path: "report.txt").path
        try Data("report".utf8).write(to: URL(fileURLWithPath: file))
        let trasher = Trasher { _ in throw CocoaError(.featureUnsupported) }

        #expect(throws: FileOperationError(reason: .noTrash, path: file, errno: nil)) {
            try trasher.trash(file)
        }
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "report")
    }

    @Test func missingItemThrowsSourceGone() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let file = folder.url.appending(path: "gone.txt").path

        #expect(throws: FileOperationError(reason: .sourceGone, path: file, errno: nil)) {
            try Trasher().trash(file)
        }
    }

    /// A duplicate of ~/Downloads carries its `group:everyone deny delete`. Finder trashes it
    /// without asking and it keeps that entry in the Trash; Put Back brings it out the same way
    /// (docs/decisions/0105-trash-past-a-deny-delete-acl.md).
    @Test func anItemWhoseACLDeniesDeletingItIsTrashedAndPutBackKeepingIt() async throws {
        let image = try await DiskImage("TrasherTests")
        let folder = image.mountPoint + "/Downloads copy"
        try makeFolder(folder)
        try denyDelete(folder)
        let acl = try #require(aclText(folder))
        #expect(acl.contains("deny") && acl.contains("delete"))

        let trashed = try Trasher().trash(folder)

        #expect(trashed.path.hasPrefix(image.mountPoint + "/.Trashes/\(getuid())/"))
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(aclText(trashed.path) == acl)

        try Trasher.putBack(trashed, to: folder)

        #expect(!FileManager.default.fileExists(atPath: trashed.path))
        #expect(aclText(folder) == acl)
        try await image.detach()
    }

    /// The deny-delete entries are off for the second call only, and go back on the item where
    /// it is when that call fails too; the first refusal is the error.
    @Test func aSecondRefusalPutsTheACLBackAndThrowsTheFirst() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let item = folder.url.appending(path: "Downloads copy").path
        try makeFolder(item)
        try denyDelete(item)
        defer { #expect(throws: Never.self) { try removeACL(item) } }
        let acl = aclText(item)
        let seen = OSAllocatedUnfairLock<[String?]>(initialState: [])
        let trasher = Trasher { url in
            let count = seen.withLock {
                $0.append(aclText(url.path))
                return $0.count
            }
            throw count == 1
                ? CocoaError(.fileWriteNoPermission) : CocoaError(.fileWriteVolumeReadOnly)
        }

        #expect(throws: FileOperationError(reason: .permissionDenied, path: item, errno: nil)) {
            try trasher.trash(item)
        }
        #expect(seen.withLock { $0 } == [acl, nil])
        #expect(aclText(item) == acl)
    }

    /// Without a deny-delete entry, a refusal is thrown at once.
    @Test func aRefusalOfAnItemWithoutADenyDeleteEntryIsThrownAtOnce() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let item = folder.url.appending(path: "report.txt").path
        try Data("report".utf8).write(to: URL(fileURLWithPath: item))
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let trasher = Trasher { _ in
            calls.withLock { $0 += 1 }
            throw CocoaError(.fileWriteNoPermission)
        }

        #expect(throws: FileOperationError(reason: .permissionDenied, path: item, errno: nil)) {
            try trasher.trash(item)
        }
        #expect(calls.withLock { $0 } == 1)
    }

    /// A locked item's ACL can't be changed, so it stays where it is with its ACL and today's
    /// error.
    @Test func aLockedItemWithADenyDeleteEntryKeepsBoth() async throws {
        let image = try await DiskImage("TrasherTests")
        let file = image.mountPoint + "/locked.txt"
        try Data("locked".utf8).write(to: URL(fileURLWithPath: file))
        try denyDelete(file)
        let acl = aclText(file)
        #expect(chflags(file, UInt32(UF_IMMUTABLE)) == 0)

        #expect(throws: FileOperationError.self) { try Trasher().trash(file) }

        #expect(try String(contentsOfFile: file, encoding: .utf8) == "locked")
        #expect(aclText(file) == acl)
        #expect(chflags(file, 0) == 0)
        try await image.detach()
    }

    @Test func deletePermanentlyRemovesAFolderAndItsContents() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let tree = folder.url.appending(path: "tree")
        try makeFolder(tree.appending(path: "inner"))
        try Data().write(to: tree.appending(path: "inner/file"))

        try Trasher.deletePermanently(tree.path)

        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
        #expect(throws: FileOperationError(reason: .sourceGone, path: tree.path, errno: ENOENT)) {
            try Trasher.deletePermanently(tree.path)
        }
    }

    /// Copies keep their modes and lock flags, so a tree the app copied can hold a read-only
    /// folder and a locked file, which `deletePermanently` can't remove. A link in it isn't
    /// followed: the read-only folder it points to stays as it was.
    @Test func deleteMadeItemRemovesReadOnlyFoldersAndLockedFilesButNotWhatALinkPointsTo()
        throws
    {
        let folder = try TemporaryFolder("TrasherTests")
        let outside = folder.url.appending(path: "outside").path
        try makeFolder(outside)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: outside + "/kept"))
        let tree = folder.url.appending(path: "tree").path
        try makeFolder(tree + "/locked")
        try Data("in".utf8).write(to: URL(fileURLWithPath: tree + "/locked/file"))
        try Data("lock".utf8).write(to: URL(fileURLWithPath: tree + "/flagged"))
        try FileManager.default.createSymbolicLink(
            atPath: tree + "/link", withDestinationPath: outside)
        #expect(chflags(tree + "/flagged", UInt32(UF_IMMUTABLE)) == 0)
        for path in [tree + "/locked", outside] {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        }
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: outside)
        }
        #expect(throws: FileOperationError.self) { try Trasher.deletePermanently(tree) }

        try Trasher.deleteMadeItem(tree)

        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside) == ["kept"])
        let mode = try FileManager.default.attributesOfItem(atPath: outside)[.posixPermissions]
        #expect(mode as? Int == 0o555)
    }

    // `deleteWhole`'s refusal of a closed folder another user owns isn't tested: making one
    // needs a second user.

    /// A tree with read-only folders of the user's own, one inside another, each holding a file,
    /// goes whole once they are opened; while it also holds a locked file it stays whole, its
    /// folders' modes untouched, and the error names the file.
    @Test func deleteWholeDeletesEverythingOrNothing() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let tree = folder.url.appending(path: "tree").path
        try makeFolder(tree + "/read-only/inner")
        for name in ["a", "read-only/file", "read-only/inner/file", "z"] {
            try Data(name.utf8).write(to: URL(fileURLWithPath: tree + "/" + name))
        }
        #expect(chmod(tree + "/read-only/inner", 0o500) == 0)
        #expect(chmod(tree + "/read-only", 0o555) == 0)
        defer {
            _ = chflags(tree + "/z", 0)
            _ = chmod(tree + "/read-only", 0o755)
            _ = chmod(tree + "/read-only/inner", 0o755)
        }
        #expect(chflags(tree + "/z", UInt32(UF_IMMUTABLE)) == 0)
        let before = try TreeManifest(tree)

        #expect(throws: FileOperationError(errno: EPERM, path: tree + "/z")) {
            try Trasher.deleteWhole(tree)
        }

        #expect(try TreeManifest(tree) == before)
        #expect(chflags(tree + "/z", 0) == 0)

        try Trasher.deleteWhole(tree)

        #expect(!FileManager.default.fileExists(atPath: tree))
    }

    /// A folder holding the item that can't be written refuses the delete, naming that
    /// folder, before anything in the item changes.
    @Test func deleteWholeInAReadOnlyFolderChangesNothing() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let parent = folder.url.appending(path: "parent").path
        let tree = parent + "/tree"
        try makeFolder(tree)
        for name in ["a", "z"] {
            try Data(name.utf8).write(to: URL(fileURLWithPath: tree + "/" + name))
        }
        #expect(chmod(parent, 0o555) == 0)
        defer { _ = chmod(parent, 0o755) }
        let before = try TreeManifest(tree)

        #expect(throws: FileOperationError(errno: EACCES, path: parent)) {
            try Trasher.deleteWhole(tree)
        }

        #expect(try TreeManifest(tree) == before)
    }

    /// Links aren't followed: a link to a locked file and one to a read-only folder outside
    /// don't stop the delete, and what they point to stays as it was.
    @Test func deleteWholeDeletesLinksButNotWhatTheyPointTo() throws {
        let folder = try TemporaryFolder("TrasherTests")
        let outside = folder.url.appending(path: "outside").path
        try makeFolder(outside + "/read-only")
        try Data("in".utf8).write(to: URL(fileURLWithPath: outside + "/read-only/file"))
        try Data("lock".utf8).write(to: URL(fileURLWithPath: outside + "/locked"))
        #expect(chflags(outside + "/locked", UInt32(UF_IMMUTABLE)) == 0)
        #expect(chmod(outside + "/read-only", 0o555) == 0)
        defer {
            _ = chflags(outside + "/locked", 0)
            _ = chmod(outside + "/read-only", 0o755)
        }
        let tree = folder.url.appending(path: "tree").path
        try makeFolder(tree)
        for name in ["locked", "read-only"] {
            try FileManager.default.createSymbolicLink(
                atPath: tree + "/" + name, withDestinationPath: outside + "/" + name)
        }
        let before = try TreeManifest(outside)

        try Trasher.deleteWhole(tree)

        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(try TreeManifest(outside) == before)
        var info = stat()
        #expect(lstat(outside + "/locked", &info) == 0)
        #expect(info.st_flags & UInt32(UF_IMMUTABLE) != 0)
    }

    /// A volume mounted inside the item refuses the delete, naming the mount point, before
    /// anything changes on either volume: `FTS_XDEV` lists the mount point without entering it,
    /// and the delete would empty the rest and then fail there.
    @Test func deleteWholeOfAFolderHoldingAMountPointChangesNothing() async throws {
        let image = try await DiskImage("TrasherTests")
        try Data("on the image".utf8).write(
            to: URL(fileURLWithPath: image.mountPoint + "/kept"))
        // The image's own folder holds the image file and the folder it is mounted at.
        let tree = (image.mountPoint as NSString).deletingLastPathComponent
        let before = try TreeManifest(tree)

        let refusal = await BlockingCallThread.run { () -> FileOperationError? in
            do throws(FileOperationError) {
                try Trasher.deleteWhole(tree)
                return nil
            } catch {
                return error
            }
        }

        #expect(refusal == FileOperationError(errno: EXDEV, path: image.mountPoint))
        #expect(try TreeManifest(tree) == before)
        #expect(
            try String(contentsOfFile: image.mountPoint + "/kept", encoding: .utf8)
                == "on the image")
        try await image.detach()
    }
}
