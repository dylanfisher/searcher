import Foundation

/// A command the user defines in the config file's `commands`: a title, and a program and its
/// arguments to run with no shell (docs/decisions/0141-config-commands.md). It is registered
/// as `user.` and its title's slug, so the palette, the menus and `shortcuts` name it as they
/// name any command, and no built-in command can have its ID.
///
/// An argument may hold `$folder`, the pane's folder; `$other`, the other pane's folder; and
/// `$$`, a `$`. `$selection`, an argument of its own, is one argument per selected item in
/// display order, or the pane's folder with nothing selected, as Copy Path takes them
/// (docs/decisions/0035-system-commands.md). A `~` or `~/` that starts an argument is the home
/// folder.
public struct UserCommand: Equatable, Sendable {
    /// What every user command's ID starts with.
    public static let idPrefix = "user."
    /// The title of the menus that list the user commands.
    public static let menuTitle = "Commands"

    /// One argument of `run`, its placeholders read.
    enum Argument: Equatable, Sendable {
        /// `$selection`.
        case selection
        /// Text and the placeholders in it, in order.
        case text([Part])
    }

    enum Part: Equatable, Sendable {
        case literal(String)
        case home
        case folder
        case other
    }

    public let id: CommandID
    /// Shown in the menus and the palette.
    public let title: String
    /// The program and its arguments, as the file has them.
    public let run: [String]
    let arguments: [Argument]

    /// The command `title` and `run` define, the entry at `key` in the file, such as
    /// `commands[2]`; throws the error that names the key when it has no ID, no program, or a
    /// placeholder that isn't one of the four.
    init(title: String, run: [String], key: String) throws(ConfigError) {
        let slug = Self.slug(of: title)
        guard !slug.isEmpty else {
            throw ConfigError(
                line: nil, key: "\(key).title",
                reason: "\(key).title must have a letter or a digit, for the command's ID")
        }
        guard !run.isEmpty else {
            throw ConfigError(
                line: nil, key: "\(key).run",
                reason: "\(key).run must be a non-empty list of strings")
        }
        var arguments: [Argument] = []
        for (index, text) in run.enumerated() {
            arguments.append(try Self.argument(text, key: "\(key).run[\(index)]"))
        }
        id = CommandID(Self.idPrefix + slug)
        self.title = title
        self.run = run
        self.arguments = arguments
    }

    /// The command as the registry has it, with no chord of its own: `shortcuts` gives it one.
    public var command: Command {
        Command(id: id, title: title, chords: [])
    }

    /// Whether `id` is a user command's.
    public static func isUser(_ id: CommandID) -> Bool {
        id.rawValue.hasPrefix(idPrefix)
    }

    /// `title` lowercased, each run of characters that aren't letters or digits one `-`, with
    /// none at either end: "Convert to ALAC" is `convert-to-alac`.
    static func slug(of title: String) -> String {
        var slug = ""
        var pendingDash = false
        for character in title.lowercased() {
            if character.isLetter || character.isNumber {
                if pendingDash, !slug.isEmpty { slug.append("-") }
                pendingDash = false
                slug.append(character)
            } else {
                pendingDash = true
            }
        }
        return slug
    }

    /// Whether an argument names `$other`, which needs a second pane.
    var usesOther: Bool {
        arguments.contains { argument in
            guard case .text(let parts) = argument else { return false }
            return parts.contains(.other)
        }
    }

    /// The arguments to run, the program first: `selection` for `$selection`, `folder` and
    /// `other` for theirs, and `home` for a leading `~`.
    ///
    /// - Precondition: `other` is given when `usesOther`.
    func expanded(selection: [String], folder: String, other: String?, home: String) -> [String] {
        arguments.flatMap { argument -> [String] in
            switch argument {
            case .selection:
                return selection
            case .text(let parts):
                let text = parts.map { part in
                    switch part {
                    case .literal(let text): return text
                    case .home: return home
                    case .folder: return folder
                    case .other:
                        guard let other else {
                            preconditionFailure("\(id) names $other and there is no other pane")
                        }
                        return other
                    }
                }
                return [text.joined()]
            }
        }
    }

    /// `text`, the argument at `key`, its placeholders read.
    private static func argument(_ text: String, key: String) throws(ConfigError) -> Argument {
        if text == "$selection" { return .selection }
        var parts: [Part] = []
        var literal = ""
        var rest = Substring(text)
        if rest == "~" || rest.hasPrefix("~/") {
            parts.append(.home)
            rest = rest.dropFirst()
        }
        while let character = rest.first {
            rest = rest.dropFirst()
            guard character == "$" else {
                literal.append(character)
                continue
            }
            if rest.first == "$" {
                literal.append("$")
                rest = rest.dropFirst()
                continue
            }
            let name = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            rest = rest.dropFirst(name.count)
            let part: Part
            switch name {
            case "folder": part = .folder
            case "other": part = .other
            case "selection":
                throw ConfigError(
                    line: nil, key: key,
                    reason: "\(key) has $selection in it: $selection must be an argument of its"
                        + " own")
            default:
                throw ConfigError(
                    line: nil, key: key,
                    reason: "\(key) has \"$\(name)\": the placeholders are $selection, $folder,"
                        + " $other, and $$ for a $")
            }
            if !literal.isEmpty { parts.append(.literal(literal)) }
            literal = ""
            parts.append(part)
        }
        if !literal.isEmpty || parts.isEmpty { parts.append(.literal(literal)) }
        return .text(parts)
    }
}

extension UserCommand {
    /// What the command does: starts a run in the context's `commandRuns`, in the pane's folder.
    /// Off at a server, which has no folder (docs/decisions/0114-server-location.md), with no
    /// other pane for a command that names `$other`, while a selected row has no location, and
    /// without `commandRuns`.
    public var binding: CommandBinding {
        CommandBinding(
            command, isEnabled: { arguments(in: $0) != nil },
            run: { context in
                // A key runs its command whether or not it is enabled.
                guard let runs = context.commandRuns, let arguments = arguments(in: context)
                else { return }
                runs.start(
                    title: title, arguments: arguments, in: context.pane.location.folderPath,
                    workspace: context.windowWorkspace?.id)
            })
    }

    /// The arguments a run in `context` gets, the program first; nil when the command is off
    /// there. The selection is read as Copy Path reads it, from the rows' names with no
    /// file-system call.
    @MainActor
    func arguments(in context: CommandContext) -> [String]? {
        let pane = context.pane
        guard context.commandRuns != nil, pane.location.isFolder,
            let selected = ClipboardCommands.selectedURLs(in: pane, outermost: false)
        else { return nil }
        var other: String?
        if usesOther {
            guard let tab = context.windowWorkspace?.selectedTab,
                let id = tab.layout.otherPane, let location = tab.panes[id]?.commandPane.location,
                location.isFolder
            else { return nil }
            other = location.folderPath
        }
        let folder = pane.location.folderPath
        return expanded(
            selection: selected.isEmpty ? [folder] : selected.map(\.path), folder: folder,
            other: other, home: pane.settings.home)
    }
}
