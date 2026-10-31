import Foundation

/// Makes the folder at `path` and any folders above it that are missing.
public func makeFolder(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
}

/// Makes the folder at `url` and any folders above it that are missing.
public func makeFolder(_ url: URL) throws {
    try makeFolder(url.path)
}

/// Writes `size` zero bytes to a new file at `path`.
public func makeFile(_ path: String, size: Int) throws {
    try Data(count: size).write(to: URL(fileURLWithPath: path))
}
