import Darwin
import Foundation

/// Every item at and under a folder, by its path relative to the folder: its kind and mode, its
/// bytes or link target, and its extended attributes. Two trees with equal manifests have the
/// same names, contents, links, modes and extended attributes; dates aren't compared. Symlinks
/// aren't followed.
public struct TreeManifest: Equatable, CustomStringConvertible {
    public struct Item: Equatable, CustomStringConvertible {
        /// `st_mode`: the kind and the permission bits.
        public let mode: UInt16
        /// A file's bytes; nil for anything else.
        public let bytes: Data?
        /// A symlink's target; nil for anything else.
        public let link: String?
        /// Each extended attribute's value, by name.
        public let attributes: [String: Data]

        public var description: String {
            let kind = link.map { "-> \($0)" } ?? bytes.map { "\($0.count) bytes" } ?? "folder"
            return "\(String(mode, radix: 8)) \(kind) \(attributes.keys.sorted())"
        }
    }

    public let items: [String: Item]

    /// Reads the tree at `folder`. Blocks while it reads; a test calls it off the main thread.
    public init(_ folder: String) throws {
        var items: [String: Item] = [:]
        let enumerator = FileManager.default.enumerator(atPath: folder)
        while let relative = enumerator?.nextObject() as? String {
            items[relative] = try Self.item(at: folder + "/" + relative)
        }
        self.items = items
    }

    public var description: String {
        items.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    private static func item(at path: String) throws -> Item {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let kind = info.st_mode & S_IFMT
        let link =
            kind == S_IFLNK
            ? try FileManager.default.destinationOfSymbolicLink(atPath: path) : nil
        let bytes =
            kind == S_IFREG ? try Data(contentsOf: URL(fileURLWithPath: path)) : nil
        return Item(
            mode: info.st_mode, bytes: bytes, link: link, attributes: try attributes(of: path))
    }

    private static func attributes(of path: String) throws -> [String: Data] {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard size > 0 else { return [:] }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(path, &names, size, XATTR_NOFOLLOW) == size else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        var attributes: [String: Data] = [:]
        let bytes = names.map { UInt8(bitPattern: $0) }
        for name in bytes.split(separator: 0).map({ String(decoding: $0, as: UTF8.self) }) {
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes {
                getxattr(path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
            }
            guard read == length else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            attributes[name] = value
        }
        return attributes
    }
}
