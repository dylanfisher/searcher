/// What a command acts on: the focused pane, the window's workspace and the list of every
/// window's workspace when the view has them, and the views around them that Browser can't
/// reach.
@MainActor
public struct CommandContext {
    public let pane: Pane
    /// Gives the size the selected tab's panes fill, for the commands that split and resize. Only
    /// the window knows it; a context built without it traps when one of those runs.
    public let tabBounds: @MainActor () -> Rect
    /// Takes what Close Pane closed, so the window can drop the pane's view, the tab or itself.
    /// A context built without it traps when Close Pane runs.
    public let didClosePane: @MainActor (CloseResult) -> Void
    /// Opens the Quick Look panel on the pane's selection, or closes it. Interface supplies it,
    /// since the panel is AppKit's; a context made without one traps when the command runs.
    public let toggleQuickLook: @MainActor () -> Void
    /// Asks the user for a folder to show in `pane`, in the pane's window. Only the view that runs
    /// commands can show one; a context built without it traps when Go to folder runs.
    public let askForFolder: @MainActor () -> Void
    /// Shows the pane's filter field and puts the keyboard focus in it. Only the pane's view can;
    /// a context built without it traps when Filter runs.
    public let showFilter: @MainActor () -> Void
    /// Shows the window's operations panel, or hides it. Only the window can; a context built
    /// without it traps when the command runs.
    public let toggleOperations: @MainActor () -> Void
    /// Asks the user for a name for the window's workspace: for an unsaved one, the name to save
    /// it under; for a saved one, a new name. Only the window can ask; a context built without it
    /// traps when Save Workspace or Rename Workspace asks.
    public let askForWorkspaceName: @MainActor () -> Void
    /// Saves the window's saved workspace as the window has it now, without asking. Only the
    /// window knows its frame; a context built without it traps when Save Workspace saves.
    public let saveWorkspace: @MainActor () -> Void
    /// Asks the user whether to delete the window's workspace, and deletes it on yes. Only the
    /// window can ask; a context built without it traps when Delete Workspace runs.
    public let askToDeleteWorkspace: @MainActor () -> Void
    /// Moves the keys into the window's workspace sidebar, which shows, or back to the focused
    /// pane when the sidebar has them. Only the window can; a context built without it traps when
    /// Focus Sidebar runs.
    public let focusSidebar: @MainActor () -> Void
    /// Shows the command palette over the window. Only the window can; a context built without
    /// it traps when Show Palette runs.
    public let showPalette: @MainActor () -> Void
    /// Shows the palette over the window in Go to Item mode, over the rows of `pane`. Only the
    /// window can; a context built without it traps when Go to Item runs.
    public let showItemPalette: @MainActor () -> Void
    /// The folder a click named, for Open in New Tab: a Cmd-double-clicked folder row or a
    /// Cmd-clicked path bar segment. Nil when a key or menu item runs a command.
    public let folder: Location?
    /// Runs the file commands' operations and asks their questions. Nil where nothing answers
    /// the queue's questions, as in a window without its sheets; the file commands are off then.
    public let fileOperations: FileOperationQueue?
    /// Starts editing the name of the pane's one selected entry in place, for Rename. Only the
    /// pane's view can; nil where it can't, and Rename is off then.
    public let editName: (@MainActor () -> Void)?
    /// The app's file clipboard and its cut, for Cut, Copy and Paste. Nil where there is none,
    /// as in a window the UI bench opens; those commands are off then.
    public let clipboard: CutState?
    /// The app's undo history of file changes, for Undo and Redo. Nil where there is none; those
    /// commands are off then, and without `fileOperations`, which runs them.
    public let undoHistory: UndoHistory?
    /// Runs the user's commands from the config file, each listed in the window that started
    /// it. Nil where there is none, as in a window the UI bench opens; those commands are off
    /// then.
    public let commandRuns: CommandRuns?
    /// Plays the alert sound, as AppKit does for a key whose menu item is off: for Undo or Redo
    /// pressed with nothing it can do. Only the view can; a context built without it traps when
    /// a press finds nothing to do.
    public let beep: @MainActor () -> Void
    /// The command runs for a key held down, repeating, rather than pressed: a row key's
    /// repeats are one step of the selection history with its press.
    public let isKeyRepeat: Bool
    private let givenWorkspace: Workspace?
    private let givenWorkspaces: WorkspaceList?

    /// With a `workspace`, `pane` must be the command pane of its selected tab's focused pane.
    public init(
        pane: Pane,
        workspace: Workspace? = nil,
        workspaces: WorkspaceList? = nil,
        tabBounds: @escaping @MainActor () -> Rect = {
            preconditionFailure("this command context has no tab bounds")
        },
        didClosePane: @escaping @MainActor (CloseResult) -> Void = { _ in
            preconditionFailure("this command context can't drop a closed pane")
        },
        toggleQuickLook: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context has no Quick Look panel")
        },
        askForFolder: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context can't ask for a folder")
        },
        showFilter: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context has no filter field")
        },
        toggleOperations: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context has no operations panel")
        },
        askForWorkspaceName: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context can't ask for a workspace name")
        },
        saveWorkspace: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context can't save a workspace")
        },
        askToDeleteWorkspace: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context can't ask to delete a workspace")
        },
        focusSidebar: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context has no sidebar")
        },
        showPalette: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context has no palette")
        },
        showItemPalette: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context has no palette")
        },
        folder: Location? = nil,
        fileOperations: FileOperationQueue? = nil,
        editName: (@MainActor () -> Void)? = nil,
        clipboard: CutState? = nil,
        undoHistory: UndoHistory? = nil,
        commandRuns: CommandRuns? = nil,
        beep: @escaping @MainActor () -> Void = {
            preconditionFailure("this command context can't beep")
        },
        isKeyRepeat: Bool = false
    ) {
        if let workspace {
            precondition(
                workspace.selectedTab.focusedPane.commandPane === pane,
                "the context's pane isn't the selected tab's focused pane")
        }
        self.pane = pane
        givenWorkspace = workspace
        givenWorkspaces = workspaces
        self.tabBounds = tabBounds
        self.didClosePane = didClosePane
        self.toggleQuickLook = toggleQuickLook
        self.askForFolder = askForFolder
        self.showFilter = showFilter
        self.toggleOperations = toggleOperations
        self.askForWorkspaceName = askForWorkspaceName
        self.saveWorkspace = saveWorkspace
        self.askToDeleteWorkspace = askToDeleteWorkspace
        self.focusSidebar = focusSidebar
        self.showPalette = showPalette
        self.showItemPalette = showItemPalette
        self.folder = folder
        self.fileOperations = fileOperations
        self.editName = editName
        self.clipboard = clipboard
        self.undoHistory = undoHistory
        self.commandRuns = commandRuns
        self.beep = beep
        self.isKeyRepeat = isKeyRepeat
    }

    /// The window's tabs. A context built for one pane, as the benches and pane tests build it,
    /// traps when a tiling command asks for it.
    public var workspace: Workspace {
        guard let givenWorkspace else {
            preconditionFailure("this command context has no workspace")
        }
        return givenWorkspace
    }

    /// The window's tabs, or nil in a context built for one pane, for the commands that also
    /// work without a window, such as Back and Forward.
    public var windowWorkspace: Workspace? { givenWorkspace }

    /// Every open window's workspace, for the commands that open, move or merge windows. A
    /// context built without it traps when one of those asks.
    public var workspaces: WorkspaceList {
        guard let givenWorkspaces else {
            preconditionFailure("this command context has no workspace list")
        }
        return givenWorkspaces
    }

    /// The tab the tiling commands act on: the workspace's selected one.
    public var tab: Tab { workspace.selectedTab }
}
