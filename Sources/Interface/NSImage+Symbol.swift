import AppKit

extension NSImage {
    /// The right-pointing chevron: Forward's toolbar button, the path bar's separator and the mark
    /// at the right of a folder row in column view.
    static let chevronRightSymbol = "chevron.right"

    /// The window symbol a workspace shows in the sidebar and the palette.
    static let workspaceSymbol = "macwindow"

    /// The SF Symbol `name`, which VoiceOver reads as `description`, drawn at `configuration`
    /// when one is given. Every name is spelled in the code, so a missing symbol is a bug.
    static func symbol(
        _ name: String, description: String? = nil,
        configuration: NSImage.SymbolConfiguration? = nil
    ) -> NSImage {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: description)
        else { preconditionFailure("there is no system symbol \(name)") }
        guard let configuration else { return image }
        guard let configured = image.withSymbolConfiguration(configuration) else {
            preconditionFailure("system symbol \(name) doesn't take configuration \(configuration)")
        }
        return configured
    }
}
