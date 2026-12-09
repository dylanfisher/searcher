/// The tab keys: open a tab, close one, and show the next or previous one, on the context's
/// workspace, and Open in New Tab for a clicked folder; and the window commands: open a window,
/// move a pane to a new one, and merge one into another. They change the model only; the windows
/// show the result (docs/decisions/0054-tabs-in-window.md,
/// docs/decisions/0057-windows-and-tear-out.md). Operations shows or hides the window's
/// operations panel through the context, Open Quickly shows the command palette
/// (docs/decisions/0087-palette-window.md), and Go to Item shows it over the focused pane's rows
/// (docs/decisions/0101-go-to-item.md).
public enum WindowCommands: CommandSet {
    /// Adds a tab after the selected one at the focused pane's folder, in its view mode and sort,
    /// and selects it.
    public static let newTab = Command(
        id: CommandID("window.newTab"), title: "New Tab",
        chords: [KeyChord("t", modifiers: .command)])
    /// Adds a tab after the selected one at the context's `folder`, in the focused pane's view
    /// mode and sort, and selects it. Cmd-double-click on a folder row and Cmd-click on a path bar
    /// segment run it; it has no chord, and is off without a folder.
    public static let openInNewTab = Command(
        id: CommandID("window.openInNewTab"), title: "Open in New Tab", chords: [])
    /// Closes the selected tab, and the window with its last tab. The context's `didClosePane`
    /// gets what closed, as it does for Close Pane.
    public static let closeTab = Command(
        id: CommandID("window.closeTab"), title: "Close Tab",
        chords: [KeyChord("w", modifiers: [.command, .shift])])
    /// The tab right of the selected one, or the first after the last. The menu shows the first
    /// chord.
    public static let nextTab = Command(
        id: CommandID("window.nextTab"), title: "Show Next Tab",
        chords: [
            KeyChord("]", modifiers: [.command, .shift]), KeyChord(.tab, modifiers: .control),
        ])
    public static let previousTab = Command(
        id: CommandID("window.previousTab"), title: "Show Previous Tab",
        chords: [
            KeyChord("[", modifiers: [.command, .shift]),
            KeyChord(.tab, modifiers: [.control, .shift]),
        ])

    /// Opens a window with one tab at the focused pane's folder, in its view mode and sort.
    public static let newWindow = Command(
        id: CommandID("window.newWindow"), title: "New Window",
        chords: [KeyChord("n", modifiers: .command)])
    /// Moves the focused pane, with its rows, selection and watch, to a new window of one tab.
    /// Its tab closes with its last pane. Off with one pane in the window.
    public static let movePaneToNewWindow = Command(
        id: CommandID("window.movePaneToNewWindow"), title: "Move Pane to New Window", chords: [])
    /// Moves every tab of the window, in order, to the end of the most recently active other
    /// window's strip and closes this one. Off with one window.
    public static let mergeWindowIntoTab = Command(
        id: CommandID("window.mergeWindowIntoTab"), title: "Merge Window into Tab", chords: [])
    /// Shows the window's operations panel, which lists the running and queued file operations,
    /// or hides it.
    public static let toggleOperations = Command(
        id: CommandID("window.toggleOperations"), title: "Operations",
        chords: [KeyChord("l", modifiers: [.command, .option])])

    /// Shows the command palette over the window: commands, saved workspaces, visited folders,
    /// the folders open panes show and a typed path, to jump to or run. Cmd-K, and Cmd-Shift-P,
    /// the key VS Code and Sublime Text open their command palette with.
    public static let showPalette = Command(
        id: CommandID("window.showPalette"), title: "Open Quickly…",
        chords: [
            KeyChord("k", modifiers: .command), KeyChord("p", modifiers: [.command, .shift]),
        ])
    /// Shows the palette over the window in Go to Item mode: the rows the focused pane shows,
    /// nothing nested, to select one with its row in the middle of the view
    /// (docs/decisions/0101-go-to-item.md). Cmd-P, the key Sublime Text and VS Code go to a file
    /// with, and Cmd-Shift-K beside Open Quickly's Cmd-K.
    public static let goToItem = Command(
        id: CommandID("window.goToItem"), title: "Go to Item…",
        chords: [
            KeyChord("p", modifiers: .command), KeyChord("k", modifiers: [.command, .shift]),
        ])

    public static var bindings: [CommandBinding] {
        [
            CommandBinding(showPalette) { $0.showPalette() },
            CommandBinding(goToItem) { $0.showItemPalette() },
            CommandBinding(toggleOperations) { $0.toggleOperations() },
            CommandBinding(newWindow) { context in
                let focused = context.tab.focusedPane
                context.workspaces.add(
                    Workspace(
                        tab: Tab(pane: focused.newPane(at: focused.location)),
                        showsSidebar: context.workspace.showsSidebar))
            },
            CommandBinding(
                movePaneToNewWindow, isEnabled: { $0.workspace.paneCount > 1 },
                run: { context in
                    let showsSidebar = context.workspace.showsSidebar
                    context.workspaces.add(
                        Workspace(
                            tab: context.workspace.removeFocusedPane(),
                            showsSidebar: showsSidebar))
                }),
            CommandBinding(
                mergeWindowIntoTab, isEnabled: { $0.workspaces.workspaces.count > 1 },
                run: { context in context.workspaces.merge(context.workspace) }),
            CommandBinding(newTab) { context in
                let focused = context.tab.focusedPane
                context.workspace.add(Tab(pane: focused.newPane(at: focused.location)))
            },
            CommandBinding(
                openInNewTab, isEnabled: { $0.folder != nil },
                run: { context in
                    guard let folder = context.folder else {
                        preconditionFailure("Open in New Tab ran with no folder")
                    }
                    openInNewTabs([folder], in: context)
                }),
            CommandBinding(closeTab) { context in
                context.didClosePane(context.workspace.close(context.tab.id))
            },
            CommandBinding(nextTab, isEnabled: hasOtherTabs) { select(1, in: $0) },
            CommandBinding(previousTab, isEnabled: hasOtherTabs) { select(-1, in: $0) },
        ]
    }

    /// Adds a tab at each of `folders`, in order, each right after the one before, all made from
    /// the pane focused in the selected tab before the first is added. The last one added ends up
    /// selected. Open in New Tab adds one; Open on several items adds one per selected folder.
    @MainActor
    static func openInNewTabs(_ folders: [Location], in context: CommandContext) {
        let source = context.tab.focusedPane
        for folder in folders {
            context.workspace.add(Tab(pane: source.newPane(at: folder)))
        }
    }

    @MainActor
    private static func hasOtherTabs(_ context: CommandContext) -> Bool {
        context.workspace.tabs.count > 1
    }

    /// Selects the tab `offset` places from the selected one, wrapping at either end.
    @MainActor
    private static func select(_ offset: Int, in context: CommandContext) {
        let tabs = context.workspace.tabs
        guard let index = tabs.firstIndex(where: { $0 === context.tab }) else {
            preconditionFailure("the selected tab is not in the workspace")
        }
        let count = tabs.count
        context.workspace.select(tabs[((index + offset) % count + count) % count].id)
    }
}
