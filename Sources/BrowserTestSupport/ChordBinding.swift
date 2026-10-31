import Browser

/// A chord that runs no command by default.
public struct UnboundChord: Error, CustomStringConvertible {
    public let chord: KeyChord

    public var description: String { "nothing is bound to \(chord)" }
}

/// What the command `chord` runs by default does: among every command in `AppCommands`, or only
/// among `set`'s. Throws `UnboundChord` when no command has it, or the registry's conflict when
/// two do.
public func chordBinding(
    for chord: KeyChord, in set: (any CommandSet.Type)? = nil
) throws -> CommandBinding {
    let bindings = set?.bindings ?? AppCommands.bindings
    let registry: CommandRegistry
    if set == nil {
        registry = try AppCommands.registry()
    } else {
        var own = CommandRegistry()
        for binding in bindings {
            try own.register(binding.command)
        }
        registry = own
    }
    guard let command = registry.command(for: chord),
        let binding = bindings.first(where: { $0.command == command })
    else { throw UnboundChord(chord: chord) }
    return binding
}

/// Runs the command bound to `chord` with `pane` the one keys act on.
@MainActor
public func runChord(_ chord: KeyChord, on pane: Pane) throws {
    try chordBinding(for: chord).run(CommandContext(pane: pane))
}

/// Whether the command bound to `chord` can run with `pane` the one keys act on, as its menu
/// item shows it.
@MainActor
public func isChordEnabled(_ chord: KeyChord, on pane: Pane) throws -> Bool {
    try chordBinding(for: chord).isEnabled?(CommandContext(pane: pane)) ?? true
}
