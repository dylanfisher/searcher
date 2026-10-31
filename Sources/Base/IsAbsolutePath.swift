/// Whether `path` starts at the root: it begins with `/`. A path that starts with `~` or a name
/// isn't absolute; nothing is expanded or read.
public func isAbsolutePath(_ path: String) -> Bool {
    path.hasPrefix("/")
}
