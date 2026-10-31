/// The registry's commands as palette items, in the order registered, each with its first
/// chord, but for `unlisted`. A sync source: it reads the registry on every key, and makes items
/// again only when its commands, their titles or their chords changed.
@MainActor
public final class CommandSource: PaletteSource {
    private let registry: @MainActor () -> CommandRegistry
    private let run: @MainActor @Sendable (CommandID) -> Void
    /// The items last made, and the commands they were made from.
    private var made: (commands: [Command], items: [PaletteItem])?

    /// `registry` gives the commands as they are now; `run` runs one by its ID, as its key would.
    /// The commands that can't run from the palette, which it leaves out: Open in New Tab, which
    /// needs a clicked folder; Open Quickly, which shows the palette itself; and the row keys,
    /// which move a selection the palette covers while it shows.
    public static let unlisted: Set<CommandID> = Set(
        [
            WindowCommands.openInNewTab, WindowCommands.showPalette,
            SelectionCommands.selectNext, SelectionCommands.selectPrevious,
            SelectionCommands.selectFirst, SelectionCommands.selectLast,
            SelectionCommands.extendDown, SelectionCommands.extendUp,
            SelectionCommands.tenRowsDown, SelectionCommands.tenRowsUp,
            SelectionCommands.pageDown, SelectionCommands.pageUp,
        ].map(\.id))

    public init(
        registry: @escaping @MainActor () -> CommandRegistry,
        run: @escaping @MainActor @Sendable (CommandID) -> Void
    ) {
        self.registry = registry
        self.run = run
    }

    public func gather(_ query: String, deliver: @escaping @MainActor ([PaletteItem]) -> Void) {
        let commands = registry().commands
        if let made, made.commands == commands {
            return deliver(made.items)
        }
        let run = run
        let items = commands.filter { !Self.unlisted.contains($0.id) }.map { command in
            PaletteItem(
                id: .command(command.id), title: command.title, chord: command.chords.first
            ) { run(command.id) }
        }
        made = (commands, items)
        deliver(items)
    }

    public func cancel() {}
}
