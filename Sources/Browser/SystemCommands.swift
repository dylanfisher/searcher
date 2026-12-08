import Foundation
import UniformTypeIdentifiers

/// Handing the pane's entries to the rest of the system: Copy Path writes the selection's paths to
/// the pasteboard, one per line, Reveal in Finder shows the selection in Finder, Get Info opens
/// Finder's Info window for each selected entry, and Open Terminal Here opens the pane's folder in
/// the app `Settings.terminalBundleID` names. With nothing selected, Copy Path, Reveal in Finder
/// and Get Info act on the pane's folder. At a server, which has no folder, they act only on
/// the selected shares, and Open Terminal Here is off (docs/decisions/0114-server-location.md).
/// Open Config File opens the config file, writing it from the settings first when there is none
/// (docs/decisions/0123-config-is-the-settings.md), and Copy Default Config puts a new config
/// file's text, every setting at its default, on the pasteboard
/// (docs/decisions/0130-copy-default-config.md).
public enum SystemCommands: CommandSet {
    public static let copyPath = Command(
        id: CommandID("system.copyPath"), title: "Copy Path",
        chords: [KeyChord("c", modifiers: [.option, .command])])
    public static let revealInFinder = Command(
        id: CommandID("system.revealInFinder"), title: "Reveal in Finder",
        chords: [KeyChord("r", modifiers: [.option, .command])])
    public static let getInfo = Command(
        id: CommandID("system.getInfo"), title: "Get Info",
        chords: [KeyChord("i", modifiers: [.command])])
    public static let openTerminal = Command(
        id: CommandID("system.openTerminal"), title: "Open Terminal Here",
        chords: [KeyChord("t", modifiers: [.option, .command])])
    public static let openConfigFile = Command(
        id: CommandID("system.openConfigFile"), title: "Open Config File", chords: [])
    public static let copyDefaultConfig = Command(
        id: CommandID("system.copyDefaultConfig"), title: "Copy Default Config", chords: [])

    // A key runs its command whether or not it is enabled, so each one checks again and does
    // nothing when it is off.
    public static var bindings: [CommandBinding] {
        [
            CommandBinding(
                copyPath, isEnabled: { hasItems(in: $0.pane) },
                run: { context in
                    guard let urls = items(in: context.pane) else { return }
                    let paths = urls.map(\.path)
                    context.pane.systemActions.copyToPasteboard(paths.joined(separator: "\n"))
                }),
            CommandBinding(
                revealInFinder, isEnabled: { hasItems(in: $0.pane) },
                run: { context in
                    guard let urls = items(in: context.pane) else { return }
                    context.pane.systemActions.revealInFinder(urls)
                }),
            CommandBinding(
                getInfo, isEnabled: { hasItems(in: $0.pane) },
                run: { context in
                    guard let urls = items(in: context.pane) else { return }
                    context.pane.systemActions.showInfo(urls)
                }),
            CommandBinding(
                openTerminal, isEnabled: { $0.pane.location.isFolder },
                run: { context in
                    let pane = context.pane
                    guard pane.location.isFolder else { return }
                    pane.systemActions.open(
                        folderURL(of: pane), inAppWithBundleID: pane.settings.terminalBundleID)
                }),
            CommandBinding(
                openConfigFile, isEnabled: { $0.pane.settings.configFile != nil },
                run: { context in
                    let pane = context.pane
                    guard pane.settings.configFile != nil else { return }
                    openConfig(settings: pane.settings, systemActions: pane.systemActions)
                }),
            CommandBinding(
                copyDefaultConfig,
                run: { context in copyDefault(systemActions: context.pane.systemActions) }),
        ]
    }

    /// Opens `settings.configFile` in the default app for plain text, first writing it from the
    /// settings when there is none. The file is checked for and made off the main thread, and
    /// never written over. A file that can't be made shows as the config file's error in the
    /// windows' banners, and nothing opens. Returns the task that does it, which tests wait for.
    ///
    /// - Precondition: `settings` has a config file.
    @MainActor @discardableResult
    public static func openConfig(settings: Settings, systemActions: any SystemActions)
        -> Task<Void, Never>
    {
        guard let file = settings.configFile else {
            preconditionFailure("Open Config File ran for settings with no config file")
        }
        return Task {
            guard await settings.makeConfigFileIfMissing() else { return }
            // The plain-text editor rather than the app for JSON, which may be Xcode.
            let editor = await Task.detached(priority: .userInitiated) {
                systemActions.defaultApplicationURL(toOpen: .plainText)
            }.value
            if let editor {
                systemActions.open([file], withApplicationAt: editor)
            } else {
                // No app opens plain text by default, so the system picks one for the file.
                systemActions.openFiles([file])
            }
        }
    }

    /// Puts `ConfigFile.defaultText` on the pasteboard as plain text.
    @MainActor
    public static func copyDefault(systemActions: any SystemActions) {
        systemActions.copyToPasteboard(ConfigFile.defaultText)
    }

    /// Whether Copy Path, Reveal in Finder and Get Info have something to act on: the pane's
    /// folder, or at a server, which has no folder, selected shares each mounted where its row
    /// says (0114-server-location.md, 0115-server-shares.md). A folder's rows always have
    /// their URLs, so they aren't built to tell. Nothing while the selection spans folders of a
    /// list's tree (`Pane.selectsAcrossFolders`, 0148-list-tree.md).
    @MainActor
    private static func hasItems(in pane: Pane) -> Bool {
        !pane.selectsAcrossFolders && (pane.location.isFolder || items(in: pane) != nil)
    }

    /// The selected entries' URLs in display order, or the folder's when nothing is selected or
    /// the folder has no rows yet. Nil at a server with nothing selected, and when a selected
    /// row has no location (`ClipboardCommands.selectedURLs`), so the command acts on none of
    /// it. Built from the names, with no file-system call.
    @MainActor
    private static func items(in pane: Pane) -> [URL]? {
        guard let urls = ClipboardCommands.selectedURLs(in: pane) else { return nil }
        guard urls.isEmpty else { return urls }
        return pane.location.isFolder ? [folderURL(of: pane)] : nil
    }

    @MainActor
    private static func folderURL(of pane: Pane) -> URL {
        URL(fileURLWithPath: pane.location.folderPath, isDirectory: true)
    }
}
