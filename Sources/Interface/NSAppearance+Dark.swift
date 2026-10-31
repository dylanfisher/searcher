import AppKit

extension NSAppearance {
    /// Whether the appearance is a dark one: its closest match of light and dark Aqua is dark,
    /// which holds for the vibrant and high-contrast dark appearances too.
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
