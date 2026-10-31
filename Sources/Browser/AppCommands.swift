/// The one list of command sets the app registers. The user's own commands from the config file
/// (`Settings.commands`) are registered after them, and change as the file does
/// (docs/decisions/0141-config-commands.md).
public enum AppCommands {
    public static let sets: [any CommandSet.Type] = [
        NavigationCommands.self,
        SelectionCommands.self,
        ViewCommands.self,
        ColumnCommands.self,
        SystemCommands.self,
        SizeCommands.self,
        TilingCommands.self,
        DualPaneCommands.self,
        WindowCommands.self,
        WorkspaceCommands.self,
        FileCommands.self,
        ClipboardCommands.self,
        UndoCommands.self,
        TagCommands.self,
    ]

    /// Every command in every set, with what it does.
    public static var bindings: [CommandBinding] {
        sets.flatMap { $0.bindings }
    }

    /// What `command` does, or nil when no set has it.
    public static func binding(for command: Command) -> CommandBinding? {
        bindings.first { $0.command == command }
    }

    /// Every command in every set, with its default chords.
    public static var commands: [Command] {
        bindings.map(\.command)
    }

    /// A registry holding every command in `sets` with its default chords, then `userCommands`;
    /// throws if two share an ID or a chord.
    public static func registry(userCommands: [UserCommand] = [])
        throws(CommandRegistry.Conflict) -> CommandRegistry
    {
        try KeyBindings(commands: commands + userCommands.map(\.command)).registry
    }

    /// The bindings `settings` asks for: every command in `sets`, then the user's commands
    /// (`Settings.commands`), with the Commander F-keys
    /// (`FileCommands.commanderFKeys`) as default alternates while `Settings.commanderFKeys` is
    /// on, and `Settings.shortcuts` over both. No command takes a chord in `reserved`, and each
    /// `fixed` chord stays its command's primary. Throws only for a clash between defaults, as
    /// `registry()` does.
    @MainActor
    public static func keyBindings(
        settings: Settings, reserved: Set<KeyChord>, fixed: [KeyChord: CommandID]
    ) throws(CommandRegistry.Conflict) -> KeyBindings {
        try KeyBindings(
            commands: commands + settings.commands.map(\.command),
            preset: settings.commanderFKeys ? FileCommands.commanderFKeys : [:],
            overrides: settings.shortcuts, reserved: reserved, fixed: fixed)
    }
}
