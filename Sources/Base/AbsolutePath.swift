/// The absolute path whose components are `components`, as `pathComponents` splits it: `/` for
/// none.
public func absolutePath(from components: some Sequence<Substring>) -> String {
    "/" + components.joined(separator: "/")
}
