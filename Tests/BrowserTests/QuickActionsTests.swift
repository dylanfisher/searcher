import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing
import UniformTypeIdentifiers

@testable import Browser

// The Quick Actions in the Services folders: read from each workflow's Info.plist, matched to
// the selection's types, and run by Automator's `automator` tool as a command run
// (docs/decisions/0147-quick-actions.md).

/// What the reads of `QuickActions` logged.
private final class LogLines: @unchecked Sendable {
    // `lock` guards `lines`.
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }

    func add(_ line: String) {
        lock.withLock { lines.append(line) }
    }
}

/// Quick Actions found in `folders`, run by the real `automator`, logging into `log`.
private func quickActions(_ folders: [URL], log: LogLines = LogLines()) -> QuickActions {
    QuickActions(
        folders: folders.map(\.path), automator: QuickActions.automatorPath,
        log: { log.add($0) })
}

@Test func anAudioActionIsListedForAnMP3AndNotForAnMP3AndAText() async throws {
    let folder = try TemporaryFolder("QuickActionsTests")
    let workflow = try makeWorkflow(titled: "Convert", types: ["public.audio"], in: folder.url)
    let actions = quickActions([folder.url])

    #expect(
        await actions.actions(taking: [.mp3])
            == [QuickAction(title: "Convert", workflow: workflow.path, types: ["public.audio"])])
    #expect(await actions.actions(taking: [.mp3, .plainText]).isEmpty)
    #expect(await actions.actions(taking: []).isEmpty)
}

@Test func anActionForAnyItemTakesFoldersAndFiles() async throws {
    let folder = try TemporaryFolder("QuickActionsTests")
    try makeWorkflow(titled: "Any", types: ["public.item"], in: folder.url)

    #expect(
        await quickActions([folder.url]).actions(taking: [.folder, .plainText]).map(\.title)
            == ["Any"])
}

@Test func onlyServicesThatRunAWorkflowOnFilesAreActionsAndTheyAreSortedByTitle() async throws {
    let user = try TemporaryFolder("QuickActionsTests")
    let system = try TemporaryFolder("QuickActionsTests")
    try makeWorkflow(titled: "b second", types: ["public.item"], in: user.url)
    try makeWorkflow(titled: "A first", types: ["public.item"], in: system.url)
    // One workflow with a service that takes text, one that isn't a workflow's, and one that
    // takes files, as a workflow can hold several.
    let mixed = try makeWorkflow(titled: "C third", types: ["public.item"], in: system.url)
    try writePlist(
        [
            "NSServices": [
                [
                    "NSMenuItem": ["default": "Speak"], "NSMessage": "runWorkflowAsService",
                    "NSSendTypes": ["public.utf8-plain-text"],
                ],
                [
                    "NSMenuItem": ["default": "Other"], "NSMessage": "doSomething",
                    "NSSendFileTypes": ["public.item"],
                ],
                [
                    "NSMenuItem": ["default": "C third"], "NSMessage": "runWorkflowAsService",
                    "NSSendFileTypes": ["public.item"],
                ],
            ]
        ], to: mixed.appending(path: "Contents/Info.plist"))
    // A service bundle that isn't a workflow is left alone.
    try makeWorkflow(titled: "Not a workflow", types: ["public.item"], in: user.url)
    try FileManager.default.moveItem(
        at: user.url.appending(path: "Not a workflow.workflow"),
        to: user.url.appending(path: "Not a workflow.service"))
    let missing = user.url.appending(path: "missing")

    let actions = await quickActions([user.url, missing, system.url]).actions(taking: [.mp3])

    #expect(actions.map(\.title) == ["A first", "b second", "C third"])
}

/// Gives the one service of `workflow` the `NSRequiredContext` `context`, or none for nil.
private func setContext(_ context: Any?, of workflow: URL) throws {
    var service: [String: Any] = [
        "NSMenuItem": ["default": workflow.deletingPathExtension().lastPathComponent],
        "NSMessage": "runWorkflowAsService", "NSSendFileTypes": ["public.item"],
    ]
    service["NSRequiredContext"] = context
    try writePlist(["NSServices": [service]], to: workflow.appending(path: "Contents/Info.plist"))
}

/// Finder lists only the Quick Actions AppKit would offer it: a service with no required
/// context, an empty one, or one naming Finder's bundle ID, alone or as one of an array's
/// alternatives. A service limited to another app, or to text, isn't Finder's.
@Test func onlyServicesWhoseRequiredContextFinderMeetsAreActions() async throws {
    let folder = try TemporaryFolder("QuickActionsTests")
    let contexts: [(String, Any?)] = [
        ("Any App", nil),
        ("Empty", [String: Any]()),
        ("Finder", ["NSApplicationIdentifier": "com.apple.finder"]),
        ("Finder Cased", ["NSApplicationIdentifier": "com.apple.Finder"]),
        (
            "Finder Among Apps",
            ["NSApplicationIdentifier": ["com.apple.Preview", "com.apple.finder"]]
        ),
        (
            "Finder In Array",
            [["NSTextContent": "URL"], ["NSApplicationIdentifier": "com.apple.finder"]]
        ),
        ("Preview", ["NSApplicationIdentifier": "com.apple.Preview"]),
        ("Text", ["NSTextContent": "Address"]),
        (
            "Finder And Text",
            ["NSApplicationIdentifier": "com.apple.finder", "NSTextContent": "URL"]
        ),
        ("Text In Array", [["NSTextContent": "URL"]]),
        ("Not A Context", "com.apple.finder"),
        // A category says where the service is grouped, not where it is offered.
        ("Category", ["NSServiceCategory": "Pictures"]),
        (
            "Finder Category",
            ["NSApplicationIdentifier": "com.apple.finder", "NSServiceCategory": "Pictures"]
        ),
        ("File Path", ["NSTextContent": "FilePath"]),
    ]
    for (title, context) in contexts {
        try setContext(
            context, of: try makeWorkflow(titled: title, types: ["public.item"], in: folder.url))
    }

    #expect(
        await quickActions([folder.url]).actions(taking: [.mp3]).map(\.title)
            == [
                "Any App", "Category", "Empty", "Finder", "Finder Among Apps", "Finder Cased",
                "Finder Category", "Finder In Array",
            ])
}

/// A workflow of one name in two Services folders, in any case, is listed once, from the first
/// folder that has one that can be read: the user's over the Mac's over the system's.
@Test func aWorkflowInTwoFoldersIsListedFromTheFirst() async throws {
    let user = try TemporaryFolder("QuickActionsTests")
    let system = try TemporaryFolder("QuickActionsTests")
    let mine = try makeWorkflow(
        titled: "Encode", types: ["public.audio"], in: user.url, name: "encode")
    try makeWorkflow(titled: "Encode", types: ["public.audio"], in: system.url)
    try makeWorkflow(titled: "Encode Again", types: ["public.audio"], in: system.url, name: "Other")
    // The user's copy can't be read, so the system's is listed.
    let broken = try makeWorkflow(titled: "Fix", types: ["public.audio"], in: user.url)
    try Data("not a plist".utf8).write(to: broken.appending(path: "Contents/Info.plist"))
    let good = try makeWorkflow(titled: "Fix", types: ["public.audio"], in: system.url)
    let log = LogLines()

    let actions = await quickActions([user.url, system.url], log: log).actions(taking: [.mp3])

    #expect(
        actions.map(\.workflow) == [
            mine.path, system.url.appending(path: "Other.workflow").path, good.path,
        ])
    #expect(log.all.count == 1)
}

@Test func theTitleIsLocalizedFromTheWorkflowsServicesMenuStrings() async throws {
    let folder = try TemporaryFolder("QuickActionsTests")
    let workflow = try makeWorkflow(titled: "Encode", types: ["public.audio"], in: folder.url)
    let english = workflow.appending(path: "Contents/Resources/en.lproj")
    try FileManager.default.createDirectory(at: english, withIntermediateDirectories: true)
    try Data(#""Encode" = "Encode Selected Audio Files";"#.utf8)
        .write(to: english.appending(path: "ServicesMenu.strings"))

    #expect(
        await quickActions([folder.url]).actions(taking: [.mp3]).map(\.title)
            == ["Encode Selected Audio Files"])
}

@Test func aWorkflowWhoseInfoPlistCantBeReadIsLeftOutAndLogged() async throws {
    let folder = try TemporaryFolder("QuickActionsTests")
    try makeWorkflow(titled: "Good", types: ["public.item"], in: folder.url)
    let broken = try makeWorkflow(titled: "Broken", types: ["public.item"], in: folder.url)
    try Data("not a plist".utf8).write(to: broken.appending(path: "Contents/Info.plist"))
    let log = LogLines()

    let actions = await quickActions([folder.url], log: log).actions(taking: [.mp3])

    #expect(actions.map(\.title) == ["Good"])
    #expect(log.all.count == 1)
    #expect(log.all.first?.contains(broken.path) == true)
}

@Test func aWorkflowSavedSinceTheLastReadIsListed() async throws {
    let folder = try TemporaryFolder("QuickActionsTests")
    let actions = quickActions([folder.url])
    #expect(await actions.actions(taking: [.mp3]).isEmpty)

    try makeWorkflow(titled: "New", types: ["public.audio"], in: folder.url)

    #expect(await actions.actions(taking: [.mp3]).map(\.title) == ["New"])
}

@Test func theArgumentsPassTheFilesAsLinesOfOneInput() {
    let action = QuickAction(title: "T", workflow: "/w/T.workflow", types: ["public.item"])
    let actions = QuickActions(folders: [], automator: "/bin/automator", log: { _ in })

    #expect(
        actions.arguments(running: action, on: ["/a/x y.mp3", "/a/z.mp3"])
            == ["/bin/automator", "-i", "/a/x y.mp3\n/a/z.mp3", "/w/T.workflow"])
}

// MARK: - In a pane

/// A pane at `/sys` with files "a.mp3", "b.txt" and one with a line break in its name, loaded.
@MainActor
private func loadedPane() async -> PaneFixture {
    let fixture = PaneFixture(
        at: "/sys", folders: ["/sys": [file("a.mp3"), file("b.txt"), file("line\nbreak.mp3")]])
    await settle { fixture.pane.state.isLoaded }
    return fixture
}

@MainActor @Test func theFilesAreTheSelectionInDisplayOrder() async {
    let fixture = await loadedPane()
    fixture.select("b.txt", "a.mp3")

    #expect(
        QuickActions.files(in: CommandContext(pane: fixture.pane, commandRuns: CommandRuns()))
            == ["/sys/a.mp3", "/sys/b.txt"])
}

@MainActor @Test func aQuickActionIsOffWithNothingSelectedWithoutRunsAndForALineBreak() async {
    let fixture = await loadedPane()
    let context = CommandContext(pane: fixture.pane, commandRuns: CommandRuns())
    #expect(QuickActions.files(in: context) == nil)

    fixture.select("a.mp3")
    #expect(QuickActions.files(in: CommandContext(pane: fixture.pane)) == nil)
    #expect(QuickActions.files(in: context) == ["/sys/a.mp3"])

    // `automator` takes the files as lines of text.
    fixture.select("a.mp3", "line\nbreak.mp3")
    #expect(QuickActions.files(in: context) == nil)
}

@MainActor @Test func aQuickActionIsOffAtAServer() async {
    let server = await PaneFixture.atServer()
    server.select("main")

    #expect(
        QuickActions.files(in: CommandContext(pane: server.pane, commandRuns: CommandRuns()))
            == nil)
}

// MARK: - The real runner

/// A pane at `folder`, which holds the files `names`, loaded, with `names` selected.
@MainActor
private func pane(at folder: URL, selecting names: [String]) async throws -> PaneFixture {
    for name in names {
        try Data().write(to: folder.appending(path: name))
    }
    let fixture = PaneFixture(at: folder.path, folders: [folder.path: names.map { file($0) }])
    await settle { fixture.pane.state.isLoaded }
    fixture.pane.select(Selection(Set(names.map(ExactName.init)), cursor: nil))
    return fixture
}

/// Waits for every run in `runs` to end.
@MainActor
private func endOfRuns(_ runs: CommandRuns) async {
    for run in runs.runs {
        if let task = runs.task(of: run.id) { _ = await bounded(task) }
    }
}

@MainActor @Test func automatorRunsTheFixtureWorkflowOnTheSelectedFiles() async throws {
    let services = try TemporaryFolder("QuickActionsTests")
    let files = try TemporaryFolder("QuickActionsTests")
    try makeWorkflow(titled: "Mark", types: ["public.audio"], in: services.url)
    let fixture = try await pane(at: files.url, selecting: ["a song.mp3", "b.mp3"])
    let runs = CommandRuns(searchPath: .fixed("/usr/bin:/bin"))
    let actions = quickActions([services.url])
    let action = try #require(await actions.actions(taking: [.mp3]).first)

    actions.run(action, in: CommandContext(pane: fixture.pane, commandRuns: runs))
    #expect(runs.runs.map(\.title) == ["Mark"])
    // Automator's runner does the work, so a stop may not end it.
    #expect(runs.runs.map(\.outlivesStop) == [true])
    await endOfRuns(runs)

    #expect(runs.runs.isEmpty)
    for name in ["a song.mp3", "b.mp3"] {
        let path = files.url.appending(path: name).path
        #expect(try String(contentsOfFile: path + ".ran", encoding: .utf8) == path + "\n")
    }
}

@MainActor @Test func aWorkflowsErrorStaysInTheRunsWithAutomatorsMessage() async throws {
    let services = try TemporaryFolder("QuickActionsTests")
    let files = try TemporaryFolder("QuickActionsTests")
    try makeWorkflow(titled: "Mark", types: ["public.audio"], in: services.url)
    let fixture = try await pane(at: files.url, selecting: ["fail.mp3"])
    let runs = CommandRuns(searchPath: .fixed("/usr/bin:/bin"))
    let actions = quickActions([services.url])
    let action = try #require(await actions.actions(taking: [.mp3]).first)

    actions.run(action, in: CommandContext(pane: fixture.pane, commandRuns: runs))
    await endOfRuns(runs)

    let run = try #require(runs.runs.first)
    guard case .failed(let failure) = run.phase else {
        Issue.record("expected a failure, not \(run.phase)")
        return
    }
    #expect(failure.reason == "exited with status 255")
    #expect(failure.errors.contains("failed on \(files.url.appending(path: "fail.mp3").path)"))
}
