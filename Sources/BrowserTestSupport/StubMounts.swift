import Base
import Browser
import Foundation

/// The volumes a test's `MountTable` reads, which the test changes between reads. Nothing real
/// is read. Records whether each read ran on a `BlockingCallThread`.
public final class StubMounts: @unchecked Sendable {
    // `lock` guards everything below it.
    private let lock = NSLock()
    private var volumes: [VolumeIdentity]
    private var reads: [Bool] = []

    public init(_ volumes: [VolumeIdentity]) {
        self.volumes = volumes
    }

    /// What the reads from now on list.
    public func set(_ volumes: [VolumeIdentity]) {
        lock.withLock { self.volumes = volumes }
    }

    /// A table that reads these volumes.
    @MainActor public func table() -> MountTable {
        MountTable(read: read)
    }

    /// For each read so far, whether it ran on a `BlockingCallThread`.
    public var readsOnBlockingCallThreads: [Bool] { lock.withLock { reads } }

    private func read() -> [VolumeIdentity] {
        lock.withLock {
            reads.append(BlockingCallThread.isCurrent)
            return volumes
        }
    }
}

/// A service's volume reads with one share mounted, which the test can unmount. Paths at or
/// under the share's mount point are on it while it is mounted; once it is unmounted, reading
/// them fails with ENOENT, as it does when the mount point's folder goes with the share. Every
/// other path is on `elsewhere`. Nothing is looked up on the file system.
public final class StubShareMount: @unchecked Sendable {
    private let share: VolumeIdentity
    private let elsewhere: VolumeIdentity
    // `lock` guards `mounted`.
    private let lock = NSLock()
    private var mounted = true

    public init(_ share: VolumeIdentity, elsewhere: VolumeIdentity) {
        self.share = share
        self.elsewhere = elsewhere
    }

    public func unmount() {
        lock.withLock { mounted = false }
    }

    public func volume(of path: String) throws(ListingError) -> VolumeIdentity {
        guard isPath(path, atOrUnder: share.mountPoint) else { return elsewhere }
        guard lock.withLock({ mounted }) else { throw ListingError(path: path, code: ENOENT) }
        return share
    }
}

/// The server tests list, HAL9000, over SMB.
public let testServer = Server(host: testServerHost)!

/// `testServer`'s host as its shares' sources write it.
public let testServerHost = "HAL9000._smb._tcp.local"

/// A share of the server at `host` mounted at `/Volumes/<name>` by `user`, or by no user, over
/// the file system `fsType`, as the system mounts one. `name` and `user` are as the share's source
/// writes them, percent-encoded.
public func mountedShare(
    _ name: String, of host: String = testServerHost, user: String? = "dylan",
    fsType: String = VolumeIdentity.smbFSType
) -> VolumeIdentity {
    VolumeIdentity(
        device: "//\(user.map { "\($0)@" } ?? "")\(host)/\(name)", mountPoint: "/Volumes/\(name)",
        kind: .network, fsType: fsType)
}
