import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser

/// The commands a config file of `commands`, the JSON of the list, defines; fails the test on
/// an error.
private func commands(_ commands: String) throws -> [UserCommand] {
    let load = configLoad(#"{"commands": \#(commands)}"#)
    try #require(load.errors.isEmpty, "\(load.errors)")
    return load.commands
}

/// What is wrong with a config file of `commands`, the JSON of the list.
private func errors(_ commands: String) -> [String] {
    configLoad(#"{"commands": \#(commands)}"#).errors.map(\.reason)
}

@Test func aCommandIsReadWithItsTitleArgumentsAndAnIDFromItsTitle() throws {
    let read = try commands(
        #"[{"title": "Convert to ALAC", "run": ["~/bin/to-alac", "$selection"]},"#
            + #" {"title": "Pull", "run": ["git", "-C", "$folder", "pull"]}]"#)

    #expect(read.map(\.id) == [CommandID("user.convert-to-alac"), CommandID("user.pull")])
    #expect(read.map(\.title) == ["Convert to ALAC", "Pull"])
    #expect(read[1].run == ["git", "-C", "$folder", "pull"])
    #expect(read[0].command == Command(id: read[0].id, title: "Convert to ALAC", chords: []))
}

@Test(arguments: [
    ("Convert to ALAC", "convert-to-alac"),
    ("  Git: Pull!! ", "git-pull"),
    ("rsync → NAS", "rsync-nas"),
    ("Café 2", "café-2"),
])
func theIDIsTheTitleLowercasedWithEachRunOfOtherCharactersOneDash(title: String, slug: String)
    throws
{
    let read = try commands(#"[{"title": "\#(title)", "run": ["true"]}]"#)
    #expect(read.map(\.id) == [CommandID("user." + slug)])
}

@Test func aFileWithNoCommandsHasNone() throws {
    #expect(configLoad("{}").commands.isEmpty)
    #expect(try commands("[]").isEmpty)
}

@Test(arguments: [
    (#""ls""#, #"commands must be a list of commands, each {"title": …, "run": […]}, not "ls""#),
    (#"["ls"]"#, #"commands[0] must be an object with "title" and "run", not "ls""#),
    (
        #"[{"run": ["ls"]}]"#,
        "commands[0].title must be a string that isn't empty, not missing"
    ),
    (
        #"[{"title": "", "run": ["ls"]}]"#,
        #"commands[0].title must be a string that isn't empty, not """#
    ),
    (#"[{"title": "List"}]"#, "commands[0].run must be a non-empty list of strings, not missing"),
    (
        #"[{"title": "List", "run": []}]"#,
        "commands[0].run must be a non-empty list of strings, not []"
    ),
    (
        #"[{"title": "List", "run": "ls -l"}]"#,
        #"commands[0].run must be a non-empty list of strings, not "ls -l""#
    ),
    (
        #"[{"title": "List", "run": ["ls", 5]}]"#,
        #"commands[0].run must be a non-empty list of strings, not ["ls",5]"#
    ),
    (
        #"[{"title": "List", "run": ["ls"], "key": "cmd+l"}]"#,
        #"commands[0] has no key "key": a command has "title" and "run""#
    ),
    (
        #"[{"title": "!!", "run": ["ls"]}]"#,
        "commands[0].title must have a letter or a digit, for the command's ID"
    ),
    (
        #"[{"title": "List", "run": ["ls", "$file"]}]"#,
        #"commands[0].run[1] has "$file": the placeholders are $selection, $folder, $other, and $$ for a $"#
    ),
    (
        #"[{"title": "List", "run": ["ls", "cost $5"]}]"#,
        #"commands[0].run[1] has "$5": the placeholders are $selection, $folder, $other, and $$ for a $"#
    ),
    (
        #"[{"title": "List", "run": ["ls", "--in=$selection"]}]"#,
        "commands[0].run[1] has $selection in it: $selection must be an argument of its own"
    ),
])
func eachMistakeInACommandIsAnErrorNamingItsPlace(json: String, reason: String) {
    #expect(errors(json) == [reason])
}

@Test func twoCommandsWithOneIDAreAnErrorNamingBoth() {
    let json =
        #"[{"title": "Pull", "run": ["git", "pull"]}, {"title": "ls", "run": ["ls"]},"#
        + #" {"title": "PULL!", "run": ["git", "pull", "-r"]}]"#
    #expect(
        errors(json) == [
            "commands[2] and commands[0] both have the ID user.pull: give one another title"
        ])
}

@Test func aFileWithABadCommandSetsNothing() {
    let load = configLoad(#"{"show-hidden": true, "commands": [{"title": "x", "run": []}]}"#)
    #expect(load.values.isEmpty)
    #expect(load.commands.isEmpty)
    #expect(load.errors.map(\.key) == ["commands[0].run"])
}

@Test func aShortcutForAUserCommandTheFileDefinesIsRead() throws {
    let load = configLoad(
        #"{"commands": [{"title": "Pull", "run": ["git", "pull"]}],"#
            + #" "shortcuts": {"user.pull": {"primary": "ctrl+cmd+p"}}}"#)
    try #require(load.errors.isEmpty, "\(load.errors)")
    #expect(
        load.shortcuts[CommandID("user.pull")]?.primary
            == .chord(KeyChord("p", modifiers: [.command, .control])))
}

@Test func aShortcutForAUserCommandTheFileDoesntDefineIsAnError() {
    let load = configLoad(#"{"shortcuts": {"user.pull": {"primary": "ctrl+cmd+p"}}}"#)
    #expect(load.errors.map(\.reason) == [#"shortcuts has no command "user.pull""#])
}

@Test func aNewFileHasAnEmptyCommandsListWithItsComment() throws {
    let text = ConfigFile.defaultText
    #expect(text.contains("  \"commands\": [],\n"))
    for line in ConfigFile.commandsComment {
        #expect(text.contains("  // \(line)\n"))
        #expect(line.count + 5 <= 100, "\(line)")
    }
    #expect(configLoad(text).errors.isEmpty)
}

@Test func aNewFileKeepsTheCommandsTheSettingsHave() throws {
    let read = try commands(#"[{"title": "Say \"hi\"", "run": ["echo", "$$HOME", "$selection"]}]"#)
    let data = ConfigFile.data(ConfigFile.Contents(values: [:], shortcuts: [:], commands: read))
    #expect(ConfigFile.parse(data).commands == read)
}

// MARK: - Placeholders

private let home = "/Users/me"

private func expanded(
    _ run: [String], selection: [String] = ["/f/a"], other: String? = "/other"
) throws -> [String] {
    let json = try JSONSerialization.data(withJSONObject: run)
    let command = try #require(
        try commands(#"[{"title": "T", "run": \#(String(decoding: json, as: UTF8.self))}]"#)
            .first)
    return command.expanded(selection: selection, folder: "/f", other: other, home: home)
}

@Test func selectionIsOneArgumentPerItem() throws {
    #expect(
        try expanded(["tool", "$selection", "end"], selection: ["/f/a", "/f/b c"])
            == ["tool", "/f/a", "/f/b c", "end"])
}

@Test func folderAndOtherGoInsideAnArgument() throws {
    #expect(
        try expanded(["rsync", "--dir=$folder/out", "$other/"])
            == ["rsync", "--dir=/f/out", "/other/"])
}

@Test func twoDollarsAreOne() throws {
    #expect(
        try expanded(["echo", "$$folder", "a$$b", "$$$folder"]) == [
            "echo", "$folder", "a$b", "$/f",
        ])
}

@Test func aLeadingTildeIsTheHomeFolder() throws {
    #expect(
        try expanded(["~/bin/tool", "~", "a~", "~other"])
            == ["/Users/me/bin/tool", "/Users/me", "a~", "~other"])
}

@Test func onlyACommandNamingOtherNeedsTheOtherPane() throws {
    let read = try commands(
        #"[{"title": "A", "run": ["cp", "$selection", "$other"]}, {"title": "B", "run": ["ls"]}]"#)
    #expect(read.map(\.usesOther) == [true, false])
}

// MARK: - In a pane

/// A pane at `/sys` with files "b", "a" and "c", sorted by name, loaded.
@MainActor
private func loadedPane() async -> PaneFixture {
    let fixture = PaneFixture(
        at: "/sys", folders: ["/sys": [file("b"), file("a"), file("c")]])
    await settle { fixture.pane.state.isLoaded }
    return fixture
}

@MainActor
private func command(_ run: String) throws -> UserCommand {
    try #require(try commands(#"[{"title": "T", "run": \#(run)}]"#).first)
}

@MainActor @Test func selectionIsTheSelectedRowsInDisplayOrder() async throws {
    let fixture = await loadedPane()
    fixture.select("c", "a")
    let context = CommandContext(pane: fixture.pane, commandRuns: CommandRuns())

    let arguments = try command(#"["tool", "$selection", "$folder"]"#).arguments(in: context)

    #expect(arguments == ["tool", "/sys/a", "/sys/c", "/sys"])
}

@MainActor @Test func selectionWithNothingSelectedIsTheFolder() async throws {
    let fixture = await loadedPane()
    let context = CommandContext(pane: fixture.pane, commandRuns: CommandRuns())

    #expect(try command(#"["tool", "$selection"]"#).arguments(in: context) == ["tool", "/sys"])
}

@MainActor @Test func aCommandIsOffWithoutRunsAndAtAServer() async throws {
    let fixture = await loadedPane()
    let binding = try command(#"["tool"]"#).binding
    #expect(binding.isEnabled?(CommandContext(pane: fixture.pane)) == false)
    #expect(
        binding.isEnabled?(CommandContext(pane: fixture.pane, commandRuns: CommandRuns())) == true)

    let server = await PaneFixture.atServer()
    #expect(
        binding.isEnabled?(CommandContext(pane: server.pane, commandRuns: CommandRuns())) == false)
}

@MainActor @Test func aCommandNamingOtherIsOffWithOnePane() async throws {
    let fixture = await loadedPane()
    let workspace = Workspace(tab: fixture.tab)
    let binding = try command(#"["cp", "$selection", "$other"]"#).binding

    #expect(
        binding.isEnabled?(
            CommandContext(pane: fixture.pane, workspace: workspace, commandRuns: CommandRuns()))
            == false)
}
