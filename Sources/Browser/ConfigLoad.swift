/// What one read of the config file found, for `Settings` to apply.
public struct ConfigLoad: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        /// There is no file.
        case missing
        /// The preferences, shortcuts and commands the file sets, every key of it good. A
        /// preference it leaves out reads as its default, and a command it leaves out has its
        /// default chords.
        case values(
            [Settings.Key: Settings.Value], shortcuts: [CommandID: ShortcutOverride],
            commands: [UserCommand])
        /// What is wrong with the file, which sets nothing.
        case failed([ConfigError])
    }

    let outcome: Outcome

    /// No file.
    public static let missing = ConfigLoad(outcome: .missing)

    /// A file with `errors`, which sets nothing.
    public static func failed(_ errors: [ConfigError]) -> ConfigLoad {
        precondition(!errors.isEmpty, "a failed config load with no errors")
        return ConfigLoad(outcome: .failed(errors))
    }

    /// What is wrong with the file; empty when it applies, or there is none.
    public var errors: [ConfigError] {
        guard case .failed(let errors) = outcome else { return [] }
        return errors
    }

    /// The values the file sets; empty when it has an error, or there is none.
    var values: [Settings.Key: Settings.Value] {
        guard case .values(let values, _, _) = outcome else { return [:] }
        return values
    }

    /// The shortcut slots the file sets, by command; empty when it has an error, or there is
    /// none.
    var shortcuts: [CommandID: ShortcutOverride] {
        guard case .values(_, let shortcuts, _) = outcome else { return [:] }
        return shortcuts
    }

    /// The user's commands the file defines, in its order; empty when it has an error, or
    /// there is none.
    var commands: [UserCommand] {
        guard case .values(_, _, let commands) = outcome else { return [] }
        return commands
    }

    /// The file's preferences, shortcuts and commands; none when it has an error, or there is
    /// none.
    var contents: ConfigFile.Contents {
        ConfigFile.Contents(values: values, shortcuts: shortcuts, commands: commands)
    }

    /// The load with an error for each shortcut that the menus' rules refuse
    /// (`KeyBindings.refusals(of:reserved:fixed:)`): a chord in `reserved`, a `fixed` chord on
    /// another command or slot, or a fixed primary changed or removed. Browser can't see the
    /// menus, so the parser can't check these; the store does, with the chords the app gives
    /// it, so the file is still refused whole and each error names its key. A load that failed
    /// already, or found no file, is returned as it is.
    func checked(reserved: Set<KeyChord>, fixed: [KeyChord: CommandID]) -> ConfigLoad {
        guard case .values(_, let shortcuts, let commands) = outcome else { return self }
        let refused = KeyBindings.refusals(of: shortcuts, reserved: reserved, fixed: fixed)
        guard !refused.isEmpty else { return self }
        let errors = refused.map { refusal in
            let key = ConfigFile.shortcutKey(refusal.command, refusal.position)
            return ConfigError(
                line: nil, key: key,
                reason: "\(key): \(Self.reason(refusal, fixed: fixed, commands: commands))")
        }
        return .failed(errors.sorted { ($0.key ?? "") < ($1.key ?? "") })
    }

    /// Why a menu rule refuses `refusal`, in the config file's words.
    private static func reason(
        _ refusal: KeyBindings.Dropped, fixed: [KeyChord: CommandID], commands: [UserCommand]
    ) -> String {
        func title(of id: CommandID) -> String { Self.title(of: id, commands: commands) }
        switch refusal.reason {
        case .reserved:
            return "\(refusal.chord.stored) belongs to a menu item that can't be changed, such as"
                + " Quit"
        case .fixedTo(let owner):
            return "\(refusal.chord.stored) stays with \(title(of: owner)) so text fields keep it"
        case .fixedPrimary, .fixedPrimaryKept:
            guard let kept = fixed.first(where: { $0.value == refusal.command })?.key else {
                preconditionFailure("\(refusal.command)'s primary is refused but isn't fixed")
            }
            return "the primary shortcut of \(title(of: refusal.command)) stays \(kept.stored) so"
                + " text fields keep it"
        case .takenBy:
            preconditionFailure("a refusal by the menus' rules is never a chord taken")
        }
    }

    private static func title(of id: CommandID, commands: [UserCommand]) -> String {
        guard
            let command = AppCommands.commands.first(where: { $0.id == id })
                ?? commands.first(where: { $0.id == id })?.command
        else {
            preconditionFailure("the config file named \(id), which no command has")
        }
        return command.title
    }
}
