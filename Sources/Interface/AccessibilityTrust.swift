import AppKit
import ApplicationServices

/// Whether macOS lets Searcher use Accessibility, which the dialog palette steers other apps'
/// dialogs and watches their keys with. macOS posts nothing when the grant changes, so it is
/// read again when the app becomes active and when Settings shows
/// (docs/decisions/0142-dialog-palette.md). Tests use a stub, so no test asks macOS or shows
/// its prompt.
@MainActor
protocol AccessibilityTrust: AnyObject {
    /// Whether the running app can be granted access at all: only from its app bundle, as
    /// `MainAppLoginItem.isAvailable` tests.
    var isAvailable: Bool { get }
    /// Whether the app has access now.
    var isTrusted: Bool { get }
    /// Has macOS ask the user to grant access, unless the app has it, and returns whether it
    /// has it.
    func requestTrust() -> Bool
    /// Opens System Settings at Privacy & Security ▸ Accessibility.
    func openPrivacySettings()
}

/// The running app's Accessibility grant, through `AXIsProcessTrustedWithOptions`.
@MainActor
final class SystemAccessibilityTrust: AccessibilityTrust {
    /// System Settings at Privacy & Security ▸ Accessibility.
    nonisolated static let privacySettings =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    var isAvailable: Bool { MainAppLoginItem.runsFromAppBundle }

    var isTrusted: Bool { AXIsProcessTrusted() }

    /// `kAXTrustedCheckOptionPrompt`'s value, spelled out: Swift 6 imports the C constant as a
    /// global var, which it refuses to read as not concurrency-safe.
    private nonisolated static let promptOption = "AXTrustedCheckOptionPrompt"

    func requestTrust() -> Bool {
        AXIsProcessTrustedWithOptions([Self.promptOption: true] as CFDictionary)
    }

    func openPrivacySettings() {
        guard let url = URL(string: Self.privacySettings) else {
            preconditionFailure("\(Self.privacySettings) isn't a URL")
        }
        NSWorkspace.shared.open(url)
    }
}
