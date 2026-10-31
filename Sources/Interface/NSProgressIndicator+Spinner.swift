import AppKit

extension NSProgressIndicator {
    /// A small spinner at `frame`, hidden and gone while stopped, for its owner to show and
    /// start while something loads.
    static func smallSpinner(frame: NSRect = .zero) -> NSProgressIndicator {
        let spinner = NSProgressIndicator(frame: frame)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        return spinner
    }
}
