import Foundation

/// The config file's format: one JSON object that holds every preference in
/// `Settings.preferences` under its name, the user's own commands under `commands`
/// (docs/decisions/0141-config-commands.md), and the shortcuts the user changed under
/// `shortcuts`, each command's in the shape `Settings` keeps them:
/// `{"primary": "cmd+k", "alternate": ""}`, where "" takes the slot's chord away
/// (docs/decisions/0123-config-is-the-settings.md). It may
/// have `//` and `/* */` comments and a comma after an object's last key, and a file the app
/// writes has a comment above each key (docs/decisions/0126-config-comments.md).
///
/// A file with any error sets nothing. Text that isn't JSON is one error, on its line; a key
/// with a value it can't take is an error that names the key, and so is a key the file can't
/// have, and a key an object has twice, on the line of the second.
public enum ConfigFile {
    /// The file's name in a folder chosen to keep it in, and at the default location.
    public static let name = "config.json"
    /// The key that holds the shortcuts.
    public static let shortcutsKey = "shortcuts"
    /// The key that holds the user's commands, a list of `{"title": …, "run": […]}`; the app
    /// never changes it, and a new file has it empty.
    public static let commandsKey = "commands"
    /// The keys a command in `commands` has.
    static let commandTitleKey = "title"
    static let commandRunKey = "run"

    /// What the app writes: the preferences' values, a preference missing from it at its
    /// default, the shortcuts the user changed, and the user's commands as the file had them.
    public struct Contents: Equatable, Sendable {
        let values: [Settings.Key: Settings.Value]
        let shortcuts: [CommandID: ShortcutOverride]
        var commands: [UserCommand] = []
    }

    /// How an error names `id`'s slot at `position`: `shortcuts.window.showPalette.primary`.
    static func shortcutKey(_ id: CommandID, _ position: ShortcutOverride.Position) -> String {
        "\(shortcutsKey).\(id.rawValue).\(position.rawValue)"
    }

    /// What `data` sets, or every error in it.
    public static func parse(_ data: Data) -> ConfigLoad {
        func failed(_ reason: String, line: Int? = nil) -> ConfigLoad {
            .failed([ConfigError(line: line, key: nil, reason: reason)])
        }
        guard String(data: data, encoding: .utf8) != nil else {
            return failed("isn't UTF-8 text")
        }
        let uncommented: [UInt8]
        switch ConfigText.blankingComments(Array(data)) {
        case .success(let blanked): uncommented = blanked.bytes
        case .failure(let unclosed):
            return failed("has a /* comment that isn't closed with */", line: unclosed.line)
        }
        if uncommented.allSatisfy(ConfigText.isWhitespace) {
            return failed("is empty: it needs a JSON object, such as {}")
        }
        // Each comment and trailing comma is blanked byte for byte, so an offset in `json` is
        // the same in `data`, and so is its line.
        let json = Data(ConfigText.blankingTrailingCommas(uncommented))
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: json)
        } catch let error as NSError {
            return .failed([syntaxError(error, in: data)])
        }
        guard let dictionary = object as? [String: Any] else {
            return failed("must be a JSON object, its keys and values in braces")
        }
        // A patch edits the text through the same scan, so text it can't read is refused here
        // rather than reaching the patch.
        do {
            _ = try ConfigText.scan(Array(data))
        } catch {
            let line = data.prefix(error.offset).count(where: { $0 == 0x0A }) + 1
            return failed("isn't valid JSON: \(error.reason)", line: line)
        }
        // Foundation keeps the last of a key given twice and says nothing.
        let duplicates = duplicateKeys(in: json)
        if !duplicates.isEmpty { return .failed(duplicates) }
        var values: [Settings.Key: Settings.Value] = [:]
        var shortcuts: [CommandID: ShortcutOverride] = [:]
        var commands: [UserCommand] = []
        var errors: [ConfigError] = []
        // First, since `shortcuts` may name them.
        if let json = dictionary[commandsKey] {
            switch self.commands(json) {
            case .success(let read): commands = read
            case .failure(let failure): errors += failure.errors
            }
        }
        for (name, json) in dictionary.sorted(by: { $0.key < $1.key }) {
            if name == commandsKey { continue }
            if name == shortcutsKey {
                switch self.shortcuts(json, userCommands: Set(commands.map(\.id))) {
                case .success(let read): shortcuts = read
                case .failure(let failure): errors += failure.errors
                }
                continue
            }
            guard let preference = preferencesByName[name] else {
                errors.append(ConfigError(line: nil, key: name, reason: "unknown key \"\(name)\""))
                continue
            }
            switch value(json, for: preference) {
            case .success(let value): values[preference.key] = value
            case .failure(let failure): errors += failure.errors
            }
        }
        return errors.isEmpty
            ? ConfigLoad(outcome: .values(values, shortcuts: shortcuts, commands: commands))
            : .failed(errors)
    }

    /// What the comment above `shortcuts` says, a line to each item.
    static let shortcutsComment = [
        "The shortcuts you changed, by command ID. \"primary\" and \"alternate\" each take a",
        "shortcut such as \"cmd+shift+k\", or \"\" for none. A slot left out keeps its default.",
    ]

    /// What the comment above `commands` says, a line to each item.
    static let commandsComment = [
        "Your own commands, for the palette, File > Commands and the menu of a row. Each runs a",
        "program with no shell, as {\"title\": \"Pull\", \"run\": [\"git\", \"-C\", \"$folder\", \"pull\"]}.",
        "In \"run\", $selection is the selected items, or the folder with none; $folder is the",
        "pane's folder, $other the other pane's, and $$ a $. A shortcut for one goes under",
        "\"shortcuts\" by its ID: \"user.\" and its title in lowercase with dashes, as user.pull.",
    ]

    /// What the comment above `preference`'s key says, a line to each item: what it does, and
    /// what it takes.
    static func comment(_ preference: Settings.Preference) -> [String] {
        [preference.summary, "Takes \(preference.takes)."]
    }

    /// The text of a new file for `contents`: every preference, in the order
    /// `Settings.preferences` gives them, so the file shows each one, then the shortcuts the
    /// user changed, a command to a line; each key with its comment above it, as in Sublime
    /// Text's settings, and a newline at the end.
    static func data(_ contents: Contents) -> Data {
        var entries = Settings.preferences.map { preference in
            (
                comment(preference),
                "\"\(preference.name)\": "
                    + text(contents.values[preference.key] ?? preference.defaultValue)
            )
        }
        let userCommands = contents.commands.map { command in
            let run = command.run.map(text).joined(separator: ", ")
            return "    {\(text(commandTitleKey)): \(text(command.title)),"
                + " \(text(commandRunKey)): [\(run)]}"
        }
        entries.append(
            (
                commandsComment,
                "\"\(commandsKey)\": "
                    + (userCommands.isEmpty
                        ? "[]" : "[\n\(userCommands.joined(separator: ",\n"))\n  ]")
            ))
        let commands = contents.shortcuts.sorted { $0.key.rawValue < $1.key.rawValue }.map {
            id, override in
            let slots = ShortcutOverride.Position.allCases.compactMap { position in
                override.stored[position.rawValue].map { "\"\(position.rawValue)\": \(text($0))" }
            }
            return "    \(text(id.rawValue)): {\(slots.joined(separator: ", "))}"
        }
        entries.append(
            (
                shortcutsComment,
                "\"\(shortcutsKey)\": "
                    + (commands.isEmpty ? "{}" : "{\n\(commands.joined(separator: ",\n"))\n  }")
            ))
        let body = entries.map { comment, member in
            comment.map { "  // \($0)\n" }.joined() + "  \(member)"
        }
        return Data(("{\n" + body.joined(separator: ",\n\n") + "\n}\n").utf8)
    }

    /// A new file's text with every preference at its default and no shortcut changed: what
    /// Copy Default Config puts on the pasteboard.
    public static var defaultText: String {
        String(decoding: data(Contents(values: [:], shortcuts: [:])), as: UTF8.self)
    }

    /// `value` as JSON text.
    static func text(_ value: Settings.Value) -> String {
        switch value {
        case .bool, .number: value.description
        case .string(let string): text(string)
        }
    }

    /// `string` as a JSON string, its quotes, backslashes and control characters escaped.
    static func text(_ string: String) -> String {
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { preconditionFailure("a string didn't encode as JSON") }
        return String(decoding: data, as: UTF8.self)
    }

    /// `data`, a config file's text, as plain JSON, its comments and trailing commas made
    /// spaces; nil when a block comment isn't closed.
    static func plainJSON(_ data: Data) -> Data? {
        guard case .success(let blanked) = ConfigText.blankingComments(Array(data)) else {
            return nil
        }
        return Data(ConfigText.blankingTrailingCommas(blanked.bytes))
    }

    /// Errors found in one part of the file.
    private struct Failure: Error {
        let errors: [ConfigError]

        init(key: String, _ reason: String) {
            errors = [ConfigError(line: nil, key: key, reason: reason)]
        }

        init(_ errors: [ConfigError]) {
            self.errors = errors
        }
    }

    /// An error for each key an object in `data`, valid JSON, has a second time, on that line,
    /// named by its path: `shortcuts.window.showPalette.primary`. A key is compared as written,
    /// escapes and all.
    private static func duplicateKeys(in data: Data) -> [ConfigError] {
        struct Object {
            let path: String?
            var lines: [String: Int] = [:]
        }
        // nil for an array, whose items have no keys.
        var open: [Object?] = []
        var errors: [ConfigError] = []
        var line = 1
        var lastKey: String?
        let quote = UInt8(ascii: "\"")
        let backslash = UInt8(ascii: "\\")
        var index = data.startIndex
        while index < data.endIndex {
            let byte = data[index]
            switch byte {
            case 0x0A:
                line += 1
            case quote:
                // JSON escapes a line break in a string, so the string ends on this line.
                var end = data.index(after: index)
                while end < data.endIndex, data[end] != quote {
                    if data[end] == backslash { end = data.index(after: end) }
                    end = data.index(after: end)
                }
                let text = String(decoding: data[data.index(after: index)..<end], as: UTF8.self)
                index = end
                var next = data.index(after: end)
                while next < data.endIndex, [0x20, 0x09, 0x0D, 0x0A].contains(data[next]) {
                    next = data.index(after: next)
                }
                guard next < data.endIndex, data[next] == UInt8(ascii: ":"),
                    let object = open.last ?? nil
                else { break }
                let path = object.path.map { "\($0).\(text)" } ?? text
                if let first = object.lines[text] {
                    errors.append(
                        ConfigError(
                            line: line, key: path,
                            reason: "\(path) is set twice, first on line \(first)"))
                } else {
                    open[open.count - 1]?.lines[text] = line
                }
                lastKey = path
            case UInt8(ascii: "{"):
                open.append(Object(path: open.isEmpty ? nil : lastKey))
                lastKey = nil
            case UInt8(ascii: "["):
                open.append(nil)
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                open.removeLast()
            default:
                break
            }
            index = data.index(after: index)
        }
        return errors
    }

    /// The error for text that isn't JSON, on the line Foundation's error points into.
    /// Foundation gives the offset of the byte it stopped at, and a description that ends with
    /// where that is; the line comes from the offset, and the description's tail is dropped.
    private static func syntaxError(_ error: NSError, in data: Data) -> ConfigError {
        let line = (error.userInfo["NSJSONSerializationErrorIndex"] as? Int).map { index in
            data.prefix(index).count(where: { $0 == 0x0A }) + 1
        }
        let description = (error.userInfo[NSDebugDescriptionErrorKey] as? String)?
            .replacingOccurrences(
                of: #"\s*around line \d+, column \d+\.?$"#, with: "",
                options: .regularExpression)
        let reason = description.map { "isn't valid JSON: \($0)" } ?? "isn't valid JSON"
        return ConfigError(line: line, key: nil, reason: reason)
    }

    /// `json` as a value of `preference`, or why it isn't one.
    private static func value(_ json: Any, for preference: Settings.Preference)
        -> Result<Settings.Value, Failure>
    {
        let number = json as? NSNumber
        switch preference.kind {
        case .bool:
            if let number, isBoolean(number) { return .success(.bool(number.boolValue)) }
        case .number:
            if let number, !isBoolean(number), preference.accepts(.number(number.doubleValue)) {
                return .success(.number(number.doubleValue))
            }
        case .choice, .string:
            if let string = json as? String, preference.accepts(.string(string)) {
                return .success(.string(string))
            }
        }
        let name = preference.name
        return .failure(
            Failure(key: name, "\(name) must be \(preference.takes), not \(spelled(json))"))
    }

    /// The commands `json` defines, in its order, or every error in them.
    private static func commands(_ json: Any) -> Result<[UserCommand], Failure> {
        guard let list = json as? [Any] else {
            return .failure(
                Failure(
                    key: commandsKey,
                    "\(commandsKey) must be a list of commands, each {\"\(commandTitleKey)\": …,"
                        + " \"\(commandRunKey)\": […]}, not \(spelled(json))"))
        }
        var commands: [UserCommand] = []
        var keys: [CommandID: String] = [:]
        var errors: [ConfigError] = []
        for (index, item) in list.enumerated() {
            let key = "\(commandsKey)[\(index)]"
            func fail(_ key: String, _ reason: String) {
                errors.append(ConfigError(line: nil, key: key, reason: reason))
            }
            guard let entry = item as? [String: Any] else {
                fail(
                    key,
                    "\(key) must be an object with \"\(commandTitleKey)\" and"
                        + " \"\(commandRunKey)\", not \(spelled(item))")
                continue
            }
            var isGood = true
            for name in entry.keys.sorted() where name != commandTitleKey && name != commandRunKey {
                fail(
                    "\(key).\(name)",
                    "\(key) has no key \"\(name)\": a command has \"\(commandTitleKey)\" and"
                        + " \"\(commandRunKey)\"")
                isGood = false
            }
            let titleKey = "\(key).\(commandTitleKey)"
            let title = entry[commandTitleKey] as? String
            if title?.isEmpty ?? true {
                fail(
                    titleKey,
                    "\(titleKey) must be a string that isn't empty, not"
                        + " \(entry[commandTitleKey].map(spelled) ?? "missing")")
                isGood = false
            }
            let runKey = "\(key).\(commandRunKey)"
            let run = entry[commandRunKey] as? [Any]
            let arguments = run?.compactMap { $0 as? String }
            if run == nil || arguments?.count != run?.count || arguments?.isEmpty == true {
                fail(
                    runKey,
                    "\(runKey) must be a non-empty list of strings, not"
                        + " \(entry[commandRunKey].map(spelled) ?? "missing")")
                isGood = false
            }
            guard isGood, let title, let arguments else { continue }
            let command: UserCommand
            do {
                command = try UserCommand(title: title, run: arguments, key: key)
            } catch {
                errors.append(error)
                continue
            }
            if let first = keys[command.id] {
                fail(
                    key,
                    "\(key) and \(first) both have the ID \(command.id): give one another title")
                continue
            }
            keys[command.id] = key
            commands.append(command)
        }
        return errors.isEmpty ? .success(commands) : .failure(Failure(errors))
    }

    /// The shortcuts `json` sets, by command, or every error in them. A key names a built-in
    /// command or one of `userCommands`.
    private static func shortcuts(_ json: Any, userCommands: Set<CommandID>)
        -> Result<[CommandID: ShortcutOverride], Failure>
    {
        guard let commands = json as? [String: Any] else {
            return .failure(
                Failure(
                    key: shortcutsKey,
                    "\(shortcutsKey) must be an object of command IDs, not \(spelled(json))"))
        }
        var shortcuts: [CommandID: ShortcutOverride] = [:]
        var errors: [ConfigError] = []
        for (name, slots) in commands.sorted(by: { $0.key < $1.key }) {
            let id = CommandID(name)
            let key = "\(shortcutsKey).\(name)"
            func fail(_ key: String, _ reason: String) {
                errors.append(ConfigError(line: nil, key: key, reason: reason))
            }
            guard commandIDs.contains(id) || userCommands.contains(id) else {
                fail(key, "\(shortcutsKey) has no command \"\(name)\"")
                continue
            }
            guard let slots = slots as? [String: Any] else {
                fail(
                    key,
                    "\(key) must be an object with \"primary\", \"alternate\" or both, not"
                        + " \(spelled(slots))")
                continue
            }
            var override = ShortcutOverride()
            for (slotName, chord) in slots.sorted(by: { $0.key < $1.key }) {
                guard let position = ShortcutOverride.Position(rawValue: slotName) else {
                    fail(
                        "\(key).\(slotName)",
                        "\(key) has no slot \"\(slotName)\": its slots are primary and alternate")
                    continue
                }
                let slotKey = shortcutKey(id, position)
                if let text = chord as? String, text.isEmpty {
                    override[position] = .removed
                } else if let text = chord as? String, let parsed = KeyChord(stored: text) {
                    override[position] = .chord(parsed)
                } else {
                    fail(
                        slotKey,
                        "\(slotKey) must be a shortcut such as \"cmd+shift+k\", or \"\" for none,"
                            + " not \(spelled(chord))")
                }
            }
            if !override.isStandard { shortcuts[id] = override }
        }
        return errors.isEmpty ? .success(shortcuts) : .failure(Failure(errors))
    }

    /// `json` as the file would spell it, for an error that quotes it.
    private static func spelled(_ json: Any) -> String {
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: json, options: [.fragmentsAllowed, .sortedKeys])
        else { return "\(json)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether `number` is a Boolean. JSON's `true` reads as an NSNumber, as numbers do; only
    /// CFBoolean is one.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// `Settings.preferences` by their names in the file.
    private static let preferencesByName = Dictionary(
        uniqueKeysWithValues: Settings.preferences.map { ($0.name, $0) })

    /// The ID of every command, which a key under `shortcuts` must be.
    private static let commandIDs = Set(AppCommands.commands.map(\.id))
}
