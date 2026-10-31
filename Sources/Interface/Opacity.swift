import CoreGraphics

/// The opacities the app draws a view or color at to say it isn't active.
enum Opacity {
    /// A control that can't be clicked now: a disabled tag dot, and a disabled glyph button on
    /// an emphasized selection.
    static let disabled: CGFloat = 0.35
    /// Something shown but not acting now, at half: a cut entry's cells, a waiting operation's
    /// bar, and a palette item that can't run.
    static let dimmed: CGFloat = 0.5
}
