import AppKit
import Base
import Browser
import os

/// One pane: a row at its top with its title (`titleView`); its list, with an explanation over it
/// with a way to grant access when the system refused to list the folder, or a line saying why
/// another folder couldn't be listed; a badge in its bottom-right corner with the pane's spinner
/// and slow or offline note while it has one; and a filter field over it after Cmd-F. The
/// window's status bar shows the focused pane's path (`showPath(in:)`). Keys and double-clicks in
/// the list run the app's commands on this pane, and a folder monitor keeps the rows in step with
/// the folder. In column view the columns take the list's place, each column with its own
/// monitor, and keys run the commands on the focused column's pane (0041-column-model.md).
///
/// The list stays in place in every state, so the table keeps keyboard focus while a folder
/// loads: hiding a first responder would hand focus to the next key view.
@MainActor
public final class PaneViewController: NSViewController {
    public let pane: Pane
    let listingViewController: ListingViewController
    let columnViewController: ColumnViewController
    /// The row at the pane's top with its title location's icon and name, over the top of the
    /// list or the columns; the window emphasizes the focused pane's
    /// (docs/decisions/0149-pane-titles.md).
    let titleView = PaneTitleView()
    /// The type icons the title shows, the list's own cache.
    private let iconCache: TypeIconCache
    /// The spinner and note in the status badge. In column view they show the focused column's
    /// state, as the path shows its folder.
    let status: PaneStatusView
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let accessDeniedView: AccessDeniedView
    /// The translucent badge in the pane's bottom-right corner that holds the status, over the
    /// end of the list or the columns, shown only while the status shows something. One per
    /// pane, made once (docs/decisions/0144-path-in-the-status-bar.md).
    let statusBadge: NSVisualEffectView
    /// The view in `statusBadge` that holds the status and hands drags on to the list under it.
    let statusBadgeContent: StatusBadgeContent
    /// The badge's height, and how far it sits in from the pane's edges.
    static let statusBadgeHeight: CGFloat = 24
    static let statusBadgeInset: CGFloat = 6
    /// The pane's place and the root volume's name as the window's path bar shows them: moved
    /// on once the place has something on screen (`showPath`); nil until the first update lands.
    private(set) var path: (ancestors: [Location], rootVolumeName: String)?
    let filterBar = FilterBarView()
    /// The filter bar's height: `FilterBarView.height` while it shows, else 0.
    private var filterBarHeight: NSLayoutConstraint?
    /// Starts the list and the columns at the pane's top, under the window's toolbar and tab
    /// strip and the title row, while the filter bar is hidden, and under the filter bar while it
    /// shows.
    private var listToTop: NSLayoutConstraint?
    private var listUnderFilter: NSLayoutConstraint?
    /// Centers the access and error messages in the room below the bars over the list.
    private var messageCenters: [NSLayoutConstraint] = []
    /// How much of the list's top the window's bars and the title row cover, as last given to the
    /// list and the columns (docs/decisions/0133-flat-translucent-bars.md,
    /// docs/decisions/0149-pane-titles.md).
    private(set) var topCover: CGFloat = 0
    /// The filter whose result VoiceOver last heard, so a patch or reload under the same filter
    /// isn't announced again.
    private var announcedFilter = NameFilter()
    /// The view mode shown.
    private var shownViewMode: ViewMode?
    /// The pane keys acted on, and its folder, when the views last updated: a new one starts a
    /// new type-select query and shows its own filter. An expanded folder's pane counts as its
    /// list's, whose rows type-select walks and whose filter it has (0148-list-tree.md).
    private weak var shownCommandPane: Pane?
    private var shownCommandLocation: Location?

    /// What the pane's commands need from the window showing it, which sets it.
    struct WindowLink {
        /// The window's tabs; the pane is in one of them.
        let workspace: Workspace
        /// Every window's workspace, for the commands that open, move or merge windows.
        let workspaces: WorkspaceList
        /// The size the selected tab's panes fill.
        let tabBounds: @MainActor () -> Rect
        /// Takes what Close Pane or Close Tab closed.
        let didClosePane: @MainActor (CloseResult) -> Void
        /// Shows or hides the window's operations panel.
        let toggleOperations: @MainActor () -> Void
        /// Asks for a name for the window's workspace, to save or rename it under.
        let askForWorkspaceName: @MainActor () -> Void
        /// Saves the window's saved workspace as the window has it now.
        let saveWorkspace: @MainActor () -> Void
        /// Asks whether to delete the window's saved workspace.
        let askToDeleteWorkspace: @MainActor () -> Void
        /// Moves the keys into the window's workspace sidebar, or back out of it.
        let focusSidebar: @MainActor () -> Void
        /// Shows the command palette over the window.
        let showPalette: @MainActor () -> Void
        /// Shows the palette over the window in Go to Item mode.
        let showItemPalette: @MainActor () -> Void
        /// Runs the file commands; nil where nothing answers its questions.
        let fileOperations: FileOperationQueue?
        /// The app's clipboard, for Cut, Copy and Paste; nil where there is none.
        let clipboard: CutState?
        /// The app's mount table, for drops; nil where there is none, and the lists take no
        /// drop then.
        let mountTable: MountTable?
        /// The sidebar's volumes, which a volume's row ejects through from its eject button and
        /// its context menu.
        let volumes: SidebarVolumes
        /// The app's undo history, for Undo and Redo; nil where there is none.
        let undoHistory: UndoHistory?
        /// The app's Open With cache; nil where there is none, and Open With is off then.
        let openWith: OpenWith?
        /// The runs of the user's commands; nil where there are none, and those commands are
        /// off then.
        let commandRuns: CommandRuns?
        /// Where the Quick Actions are found and how they run; nil where there are none, and the
        /// row menu has no Quick Actions submenu then.
        let quickActions: QuickActions?
        /// Runs after each command, so the window shows what it changed.
        let didRunCommand: @MainActor () -> Void
    }

    /// Set by the window showing the pane, and again by the window it moves to. Without it, as
    /// tests show a pane on its own, commands get a context with no workspace, which traps on a
    /// tiling, other-pane, tab or window command.
    var windowLink: WindowLink? {
        didSet {
            listingViewController.clipboard = windowLink?.clipboard
            columnViewController.clipboard = windowLink?.clipboard
            listingViewController.fileOperations = windowLink?.fileOperations
            columnViewController.fileOperations = windowLink?.fileOperations
            listingViewController.workspaceID = windowLink?.workspace.id
            columnViewController.workspaceID = windowLink?.workspace.id
            listingViewController.mountTable = windowLink?.mountTable
            columnViewController.mountTable = windowLink?.mountTable
            listingViewController.volumes = windowLink?.volumes
            columnViewController.volumes = windowLink?.volumes
            pane.recordsCaughtUp =
                if let history = windowLink?.undoHistory, let queue = windowLink?.fileOperations {
                    { await history.catchUp(with: queue) }
                } else {
                    nil
                }
        }
    }

    /// Opens the folder rows a drag hovers over, in the list and in every column. Tests give it
    /// a clock of their own.
    var springLoader: SpringLoader {
        didSet {
            listingViewController.springLoader = springLoader
            columnViewController.springLoader = springLoader
        }
    }

    /// Draws a ring around the pane, for the pane with the keys while another pane shows.
    var showsFocus: Bool {
        get { container.showsFocusRing }
        set {
            loadViewIfNeeded()
            container.showsFocusRing = newValue
        }
    }
    /// The root view, which `loadView` fills.
    private let container = PaneContainerView()

    /// Shows the list scrolled as `other`'s is, for a pane a split or grid key copied from
    /// `other`'s. Column view keeps its own scrolling.
    func scroll(like other: PaneViewController) {
        guard pane.viewMode == .list, other.pane.viewMode == .list else { return }
        listingViewController.scroll(like: other.listingViewController)
    }

    /// Runs after the pane shows a new location or a new `Pane.titleLocation`, for the window's
    /// title and toolbar. In column view that is on the selection of a folder itself, before
    /// its column opens or lists (docs/decisions/0128-finder-window-chrome.md).
    public var onTitleChange: (@MainActor () -> Void)?
    /// Runs after every change of the pane or its columns, for the window's status bar, which
    /// counts the rows and the selection (docs/decisions/0131-status-bar.md).
    var onStatusChange: (@MainActor () -> Void)?
    /// Runs each time the views have been updated for a change of the pane, in the same run loop
    /// pass, so the UI bench can time the frame that shows it.
    public var onShow: (@MainActor () -> Void)?

    /// The table that takes the pane's keys, for the window's first responder: the list's, or the
    /// focused column's.
    public var keyView: NSView { keyListing.tableView }

    /// The list, or the focused column.
    private var keyListing: ListingViewController {
        columnViewController.focusedController ?? listingViewController
    }

    /// The settings the last bindings were made for, and those bindings.
    private static var madeBindings:
        (
            shortcuts: [CommandID: ShortcutOverride], commanderFKeys: Bool,
            commands: [UserCommand], bindings: KeyBindings
        )?

    /// The app's commands with the chords `settings` gives them: `keyBindings(for:)`'s registry.
    /// The menus use the same one.
    public static func registry(for settings: Settings) -> CommandRegistry {
        keyBindings(for: settings).registry
    }

    /// The bindings `settings` gives the app's commands, the user's own among them: the
    /// Commander F-key preset while it is on and the user's shortcuts (`AppCommands.keyBindings(settings:reserved:fixed:)`), with
    /// `MainMenuBuilder.reservedChords` kept for the menus and the Edit items' chords
    /// (`MainMenuBuilder.fixedChords`) kept for their commands. Made again only when those
    /// settings change, never per key; the Settings window records chords against the same ones.
    public static func keyBindings(for settings: Settings) -> KeyBindings {
        if let made = madeBindings, made.shortcuts == settings.shortcuts,
            made.commanderFKeys == settings.commanderFKeys, made.commands == settings.commands
        {
            return made.bindings
        }
        let bindings: KeyBindings
        do {
            bindings = try AppCommands.keyBindings(
                settings: settings, reserved: MainMenuBuilder.reservedChords,
                fixed: MainMenuBuilder.fixedChords)
        } catch {
            preconditionFailure("the app's commands clash: \(error)")
        }
        let logger = Logger(category: .keys)
        for dropped in bindings.dropped {
            logger.error("\(dropped.description, privacy: .public)")
        }
        madeBindings = (settings.shortcuts, settings.commanderFKeys, settings.commands, bindings)
        return bindings
    }

    /// The commands the keys run, with the chords the settings give them.
    private var registry: CommandRegistry { Self.registry(for: pane.settings) }
    private static let bindings = Dictionary(
        uniqueKeysWithValues: AppCommands.bindings.map { ($0.command.id, $0) })

    private let monitorsFolders: Bool
    /// The location the list's last monitor was started for; nil in column mode.
    private var monitoredLocation: Location?
    /// The pane's `monitorGeneration` when the list's last monitor was started.
    private var monitoredGeneration = 0
    /// The location and title location `onTitleChange` last reported.
    private var shownLocation: Location?
    private var shownTitleLocation: Location?
    /// Counts monitor starts, so a monitor that finishes starting after a newer one was asked for
    /// is stopped instead of kept.
    private var monitorRequest = 0
    /// The expanded folders' panes a monitor was started for, held weakly, each with the
    /// `monitorGeneration` it was started at.
    private let monitoredBranches = NSMapTable<Pane, NSNumber>.weakToStrongObjects()
    private let logger = Logger(category: .pane)
    /// The Go to folder sheet while it is up.
    private var goToFolderSheet: GoToFolderSheet?

    public convenience init(pane: Pane) {
        self.init(
            pane: pane, iconCache: .shared, formatter: .init(), tableView: ListingTableView(),
            monitorsFolders: true)
    }

    /// `monitorsFolders` is false for tests whose folders exist only in a stub lister. Tests pass
    /// a `status` view on their own clock.
    init(
        pane: Pane, iconCache: TypeIconCache, formatter: EntryCellFormatter,
        tableView: ListingTableView, monitorsFolders: Bool, status: PaneStatusView = .init()
    ) {
        self.pane = pane
        self.monitorsFolders = monitorsFolders
        self.status = status
        self.iconCache = iconCache
        (statusBadge, statusBadgeContent) = Self.makeStatusBadge()
        accessDeniedView = AccessDeniedView(systemActions: pane.systemActions)
        listingViewController = ListingViewController(
            pane: pane, iconCache: iconCache, formatter: formatter, tableView: tableView)
        columnViewController = ColumnViewController(
            pane: pane, iconCache: iconCache, formatter: formatter)
        springLoader = SpringLoader(delay: { [settings = pane.settings] in
            settings.springLoadingDelay
        })
        super.init(nibName: nil, bundle: nil)
        listingViewController.springLoader = springLoader
        columnViewController.springLoader = springLoader
        prepare(tableView)
        columnViewController.prepareTable = { [weak self] table in self?.prepare(table) }
        columnViewController.startMonitor = { [weak self] column in
            // A column's folder never changes, and a closed column stops a monitor handed to it.
            self?.startMonitor(for: column) { [weak self] in self != nil }
        }
        pane.onChange = { [weak self] in self?.paneDidChange() }
        status.onReportChange = { [weak self] in self?.showStatusBadge() }
        filterBar.isHidden = true
        filterBar.onChange = { [weak pane] text in pane?.commandPane.setFilter(text) }
        // ↑ and ↓ are the field's own keys, as Tab is: they move the row whatever chords the
        // user gave Select Next and Previous Row, or gave ↑ and ↓ to
        // (docs/decisions/0106-primary-and-alternate-shortcuts.md).
        filterBar.onArrow = { [weak self] chord in
            guard let table = self?.keyListing.tableView else { return }
            table.run(
                chord.key == .up
                    ? SelectionCommands.selectPrevious.id : SelectionCommands.selectNext.id)
        }
        // Tab in the field does what it does in the list: with two panes or more, the other
        // pane takes the keys.
        filterBar.onTab = { [weak self] in
            guard let self, let command = registry.command(for: KeyChord(.tab)),
                canRun(command.id)
            else { return false }
            keyListing.tableView.run(command.id)
            return true
        }
        filterBar.onCancel = { [weak self] in self?.closeFilter() }
        filterBar.isFilterChord = { [weak self] chord in
            self?.registry.command(for: chord)?.id == ViewCommands.filter.id
        }
        configureOverlays()
        paneDidChange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PaneViewController is built in code")
    }

    public override func loadView() {
        let list = listingViewController.view
        let columns = columnViewController.view
        // Constraints rather than autoresizing: the container starts at zero size, where a list
        // frame 24 points shorter than it can't be set, and autoresizing would keep the error.
        for view in [filterBar, list, columns, titleView, statusBadge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        status.translatesAutoresizingMaskIntoConstraints = false
        statusBadgeContent.addSubview(status)
        // A drag over the badge or the title row goes on to the list or the column under it.
        for content in [statusBadgeContent, titleView.content] {
            content.takeDrags(like: listingViewController.tableView)
            content.listClip = { [weak self] location in
                guard let self else { return nil }
                if pane.viewMode == .list {
                    return (listingViewController.view as? NSScrollView)?.contentView
                        as? ListingClipView
                }
                return columnViewController.listClip(under: location)
            }
        }
        addChild(listingViewController)
        addChild(columnViewController)
        for overlay in [messageLabel, accessDeniedView] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(overlay)
        }
        // As wide as this in a wide pane; the explanation wraps to fit a narrower one.
        let deniedWidth = accessDeniedView.widthAnchor.constraint(equalToConstant: 420)
        deniedWidth.priority = .defaultHigh
        let filterBarHeight = filterBar.heightAnchor.constraint(equalToConstant: 0)
        self.filterBarHeight = filterBarHeight
        let listToTop = list.topAnchor.constraint(equalTo: container.topAnchor)
        self.listToTop = listToTop
        listUnderFilter = list.topAnchor.constraint(equalTo: filterBar.bottomAnchor)
        messageCenters = [messageLabel, accessDeniedView].map {
            $0.centerYAnchor.constraint(equalTo: list.centerYAnchor)
        }
        NSLayoutConstraint.activate(
            [
                // Below the window's toolbar and tab strip, which the rows scroll under.
                titleView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
                titleView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                titleView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                titleView.heightAnchor.constraint(equalToConstant: PaneTitleView.height),
                filterBar.topAnchor.constraint(equalTo: titleView.bottomAnchor),
                filterBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                filterBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                filterBarHeight,
                listToTop,
                list.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                list.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                list.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                columns.topAnchor.constraint(equalTo: list.topAnchor),
                columns.leadingAnchor.constraint(equalTo: list.leadingAnchor),
                columns.trailingAnchor.constraint(equalTo: list.trailingAnchor),
                columns.bottomAnchor.constraint(equalTo: list.bottomAnchor),
                statusBadge.trailingAnchor.constraint(
                    equalTo: container.trailingAnchor, constant: -Self.statusBadgeInset),
                statusBadge.bottomAnchor.constraint(
                    equalTo: container.bottomAnchor, constant: -Self.statusBadgeInset),
                statusBadge.heightAnchor.constraint(equalToConstant: Self.statusBadgeHeight),
                // A long note truncates before the badge takes more than this of the pane.
                statusBadge.widthAnchor.constraint(
                    lessThanOrEqualTo: container.widthAnchor, multiplier: 0.6),
                // The note starts as far in from the badge's edge as the spinner ends.
                status.leadingAnchor.constraint(
                    equalTo: statusBadgeContent.leadingAnchor, constant: 8),
                status.trailingAnchor.constraint(equalTo: statusBadgeContent.trailingAnchor),
                status.topAnchor.constraint(equalTo: statusBadgeContent.topAnchor),
                status.bottomAnchor.constraint(equalTo: statusBadgeContent.bottomAnchor),
                // In the middle of the list below the bars over it.
                messageLabel.centerXAnchor.constraint(equalTo: list.centerXAnchor),
                messageLabel.widthAnchor.constraint(
                    lessThanOrEqualTo: container.widthAnchor, constant: -40),
                accessDeniedView.centerXAnchor.constraint(equalTo: list.centerXAnchor),
                accessDeniedView.widthAnchor.constraint(
                    lessThanOrEqualTo: container.widthAnchor, constant: -40),
                deniedWidth,
            ] + messageCenters)
        container.onPress = { [weak self] in
            guard let self else { return }
            view.window?.makeFirstResponder(keyView)
        }
        view = container
    }

    /// Gives the list and the columns the part of the pane's top that the window's toolbar and
    /// tab strip cover, read from the pane's safe area, which changes as the toolbar or the
    /// strip shows or hides, and the title row under them. A pane below another in a split
    /// starts below the bars and gets the title row's height; the list under the filter bar,
    /// which sits under the title row, gets 0.
    public override func viewDidLayout() {
        super.viewDidLayout()
        let cover = filterBar.isHidden ? container.safeAreaInsets.top + PaneTitleView.height : 0
        guard cover != topCover else { return }
        topCover = cover
        listingViewController.topCover = cover
        columnViewController.topCover = cover
        for center in messageCenters {
            center.constant = cover / 2
        }
    }

    /// The status badge and the content view filling it: the material of 0133's path bar row,
    /// which blurs the rows under it, with rounded corners. Hidden until the status shows
    /// something (docs/decisions/0144-path-in-the-status-bar.md).
    private static func makeStatusBadge() -> (
        badge: NSVisualEffectView, content: StatusBadgeContent
    ) {
        let content = StatusBadgeContent()
        let blur = NSVisualEffectView()
        blur.material = .headerView
        blur.blendingMode = .withinWindow
        blur.state = .followsWindowActiveState
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 6
        blur.layer?.masksToBounds = true
        blur.isHidden = true
        content.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            content.topAnchor.constraint(equalTo: blur.topAnchor),
            content.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        return (blur, content)
    }

    private func configureOverlays() {
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
    }

    /// Connects `table`, the list's or a column's, to the pane's commands.
    private func prepare(_ table: ListingTableView) {
        table.registry = registry
        // The F-key preset and the shortcuts can change while the table lives.
        pane.settings.observe(for: table) { [weak self, weak table] in
            guard let self, let table else { return }
            table.registry = registry
        }
        table.runCommand = { [weak self, weak table] id in
            self?.run(id, isKeyRepeat: table?.runsKeyRepeat ?? false)
        }
        table.openInNewTab = { [weak self] folder in self?.openInNewTab(folder) }
        table.canRunCommand = { [weak self] id in self?.canRun(id) ?? false }
        table.commandIsCurrent = { [weak self] id in self?.isCurrent(id) }
        table.commandTitle = { [weak self] id in self?.title(of: id) }
        table.selectTyped = { [weak self] query in self?.selectTyped(query) ?? false }
        table.openWith = { [weak self] in self?.openWithTarget() }
        table.quickActions = { [weak self] in self?.quickActionsTarget() }
    }

    /// Open With acts on the pane commands act on.
    private func openWithTarget() -> OpenWithMenu.Target? {
        windowLink?.openWith.map { OpenWithMenu.Target(openWith: $0, pane: pane.commandPane) }
    }

    /// Quick Actions run on the selection of the pane commands act on, in its context.
    private func quickActionsTarget() -> QuickActionsMenu.Target? {
        windowLink?.quickActions.map {
            QuickActionsMenu.Target(quickActions: $0, context: context())
        }
    }

    /// Runs command `id`, its file operations tagged with the window's workspace, so the
    /// window's operations panel lists them.
    private func run(_ id: CommandID, folder: Location? = nil, isKeyRepeat: Bool = false) {
        FileOperationQueue.$workspace.withValue(windowLink?.workspace.id) {
            binding(for: id).run(context(folder: folder, isKeyRepeat: isKeyRepeat))
        }
        windowLink?.didRunCommand()
    }

    /// Runs Open in New Tab on `folder`, the one route for both clicks that open a tab. A path bar
    /// button takes no keys, so its pane may not be the focused one; it takes the focus first, as
    /// the context needs, and the new tab is made from it.
    func openInNewTab(_ folder: Location) {
        if let tab = windowLink?.workspace.selectedTab,
            let id = tab.panes.first(where: { $0.value === pane })?.key, id != tab.layout.focused
        {
            tab.focus(id)
        }
        run(WindowCommands.openInNewTab.id, folder: folder)
    }

    private func canRun(_ id: CommandID) -> Bool {
        binding(for: id).isEnabled?(context()) ?? true
    }

    private func isCurrent(_ id: CommandID) -> Bool? {
        binding(for: id).isCurrent?(context())
    }

    private func title(of id: CommandID) -> String? {
        binding(for: id).title?(context())
    }

    /// A built-in command's binding, or a user command's from the settings as they are now.
    private func binding(for id: CommandID) -> CommandBinding {
        guard
            let binding = Self.bindings[id]
                ?? pane.settings.commands.first(where: { $0.id == id })?.binding
        else {
            preconditionFailure("no command is bound to \(id)")
        }
        return binding
    }

    /// Commands act on `commandPane`, the focused column's pane in column mode. In a window the
    /// pane is the selected tab's focused pane, since the window keeps the first responder in it.
    /// `folder` is the clicked folder for Open in New Tab; `isKeyRepeat` says the command's key is
    /// held down.
    private func context(folder: Location? = nil, isKeyRepeat: Bool = false) -> CommandContext {
        guard let link = windowLink else {
            return CommandContext(
                pane: pane.commandPane,
                toggleQuickLook: { [weak self] in self?.keyListing.quickLook.toggle() },
                askForFolder: { [weak self] in self?.askForFolder() },
                showFilter: { [weak self] in self?.showFilter() }, folder: folder,
                editName: { [weak self] in self?.editName() }, isKeyRepeat: isKeyRepeat)
        }
        return CommandContext(
            pane: pane.commandPane, workspace: link.workspace, workspaces: link.workspaces,
            tabBounds: link.tabBounds,
            didClosePane: link.didClosePane,
            toggleQuickLook: { [weak self] in self?.keyListing.quickLook.toggle() },
            askForFolder: { [weak self] in self?.askForFolder() },
            showFilter: { [weak self] in self?.showFilter() },
            toggleOperations: link.toggleOperations,
            askForWorkspaceName: link.askForWorkspaceName, saveWorkspace: link.saveWorkspace,
            askToDeleteWorkspace: link.askToDeleteWorkspace, focusSidebar: link.focusSidebar,
            showPalette: link.showPalette, showItemPalette: link.showItemPalette, folder: folder,
            fileOperations: link.fileOperations,
            editName: { [weak self] in self?.editName() }, clipboard: link.clipboard,
            undoHistory: link.undoHistory, commandRuns: link.commandRuns,
            beep: { [weak self] in self?.keyListing.tableView.beep() }, isKeyRepeat: isKeyRepeat)
    }

    /// Rename's hook. Rename is on only with a queue in the context, and the field renames
    /// through it.
    private func editName() {
        guard let queue = context().fileOperations else {
            preconditionFailure("Rename ran with no file operation queue")
        }
        editName(queue: queue)
    }

    /// Starts the name field on the one selected entry of the list or the focused column.
    func editName(queue: FileOperationQueue) {
        keyListing.renameField.begin(queue: queue)
    }

    /// Shows the filter field and focuses it, its text selected. Typing then narrows the rows.
    private func showFilter() {
        showFilterBar()
        // Taking focus selects the field's text, so Cmd-F again starts a new query.
        view.window?.makeFirstResponder(filterBar.field)
    }

    private func showFilterBar() {
        _ = view
        filterBar.isHidden = false
        filterBarHeight?.constant = FilterBarView.height
        listToTop?.isActive = false
        listUnderFilter?.isActive = true
    }

    /// Esc in the field: clears the filter and hands the focus back to the list.
    private func closeFilter() {
        hideFilter()
        pane.commandPane.setFilter("")
    }

    /// Hides the filter field, empty, moving the focus to the list first if the field has it:
    /// hiding a first responder would hand focus to the next key view. The field is emptied
    /// before it loses the focus, since ending its editing can send its text to the pane keys
    /// now act on, a new folder's or another column's.
    private func hideFilter() {
        filterBar.field.stringValue = ""
        if filterBar.field.currentEditor() != nil {
            view.window?.makeFirstResponder(keyView)
        }
        filterBar.isHidden = true
        filterBarHeight?.constant = 0
        listUnderFilter?.isActive = false
        listToTop?.isActive = true
    }

    /// Shows the Go to folder sheet over the pane's window, unless it is already up.
    private func askForFolder() {
        guard goToFolderSheet == nil else { return }
        guard let window = view.window else {
            preconditionFailure("Go to folder ran for a pane with no window")
        }
        let sheet = GoToFolderSheet(pane: pane, home: pane.settings.home)
        sheet.onClose = { [weak self] in self?.goToFolderSheet = nil }
        goToFolderSheet = sheet
        sheet.present(over: window)
    }

    private func selectTyped(_ query: String) -> Bool {
        SelectionCommands.selectFirstRow(startingWith: query, in: context())
    }

    private func paneDidChange() {
        let tableHadKeys = tableHasKeys
        listingViewController.paneDidChange()
        columnViewController.paneDidChange()
        showViewMode(movingKeys: tableHadKeys)
        showState()
        showPath()
        showStatus()
        let titleLocation = pane.titleLocation
        if pane.location != shownLocation || titleLocation != shownTitleLocation {
            if pane.location != shownLocation {
                shownLocation = pane.location
                listingViewController.tableView.setAccessibilityLabel(pane.location.name)
                accessDeniedView.folderName = pane.location.name
            }
            shownTitleLocation = titleLocation
            titleView.show(titleLocation, iconCache: iconCache)
            onTitleChange?()
        }
        startMonitorIfNeeded()
        startBranchMonitorsIfNeeded()
        let commandPane = pane.commandPane.listPane
        if shownCommandPane !== commandPane || shownCommandLocation != commandPane.location {
            shownCommandPane = commandPane
            shownCommandLocation = commandPane.location
            // A query typed in the folder or column left doesn't carry into this one.
            keyListing.tableView.typeSelect.reset()
            // The same query typed again before this folder's listing lands is its first result.
            // Set first: hiding the field can run a change of the filter.
            announcedFilter = commandPane.filter
            // A new folder's pane has cleared its filter; a column keeps the one typed in it.
            if commandPane.filter.isEmpty {
                hideFilter()
            } else {
                filterBar.field.stringValue = commandPane.filter.text
                showFilterBar()
            }
        }
        announceFilterResult()
        onStatusChange?()
        onShow?()
    }

    /// Whether one of this pane's tables, the list's or a column's, or text selected in the
    /// column preview, has the window's keys. The preview's text gives them back to a table
    /// (0090), so a switch of view mode moves them like a table's.
    private var tableHasKeys: Bool {
        guard let responder = viewIfLoaded?.window?.firstResponder as? NSView else { return false }
        if responder is ListingTableView { return responder.isDescendant(of: view) }
        return responder is NSTextView && responder.isDescendant(of: columnViewController.view)
    }

    /// Shows the list or the columns, as the pane's view mode says. If a table of this pane had
    /// the keys, `keyView` takes them, unless it is taking them already: a switch of view mode,
    /// → and ← move them to the focused column, and a column that a table had the keys in
    /// may have closed. The focused column's rename field keeps them: New Folder opens it in
    /// the middle of the change that lists the folder, which would otherwise close it.
    private func showViewMode(movingKeys tableHadKeys: Bool) {
        let list = listingViewController.view
        let columns = columnViewController.view
        let isList = pane.viewMode == .list
        // The new view shows before the keys move into it, and the old one hides after they
        // leave it: hiding a first responder hands the keys to the next key view.
        (isList ? list : columns).isHidden = false
        if tableHadKeys, !columnViewController.isFollowingFirstResponder,
            !keyListing.renameField.isEditing, let window = viewIfLoaded?.window,
            window.firstResponder !== keyView
        {
            window.makeFirstResponder(keyView)
        }
        (isList ? columns : list).isHidden = true
        if pane.viewMode != shownViewMode {
            shownViewMode = pane.viewMode
            // The owner has no folder of its own in column mode, so no monitor; the list
            // starts its own again when it comes back.
            monitoredLocation = nil
            monitorRequest += 1
        }
    }

    /// Tells VoiceOver how many rows the filter left once the folder is fully listed under the
    /// pane's latest filter. The pane drops an older query's rows that land after a newer query
    /// started, so keys typed faster than the rows land are announced once. In column mode, the
    /// focused column's rows and filter.
    private func announceFilterResult() {
        let pane = pane.commandPane.listPane
        guard case .loaded(let listing) = pane.state, listing.filter == pane.filter,
            listing.filter != announcedFilter
        else { return }
        announcedFilter = listing.filter
        guard !listing.filter.isEmpty else { return }
        filterBar.announceResult(count: listing.count, query: pane.filter.text)
    }

    /// The access explanation or the message over the list. In column mode each column shows its
    /// own (`ColumnViewController`): the pane's own state holds no rows there.
    private func showState() {
        accessDeniedView.isHidden = true
        messageLabel.isHidden = true
        guard pane.viewMode == .list else { return }
        if case .denied = pane.state { accessDeniedView.isHidden = false }
        if let message = Self.message(for: pane) {
            messageLabel.stringValue = message
            messageLabel.isHidden = false
        }
    }

    /// The line over `pane`'s rows: no rows match the filter, or why the folder couldn't be
    /// listed. Nil for a denied folder, which shows the access explanation, and for every state
    /// that shows its rows. Each column of column view shows its own.
    static func message(for pane: Pane) -> String? {
        switch pane.state {
        case .loaded(let listing) where listing.count == 0 && !listing.filter.isEmpty:
            // The pane's text as typed: "Port" after "port" folds the same and filters nothing
            // again, but the message follows the field.
            let query = listing.filter == pane.filter ? pane.filter.text : listing.filter.text
            return FilterBarView.noMatchMessage(query)
        // The cached, slow and offline states show their rows; their notes are the status
        // view's, and so is a server's notice.
        case .loading, .partial, .loaded, .cachedRefreshing, .slow, .offline, .denied,
            .serverListed:
            return nil
        case .failed(let error):
            return pane.state.missingFolder.map(missingMessage) ?? error.description
        case .notConnected:
            return notConnectedMessage(pane.location.name)
        }
    }

    /// The line over a pane whose folder isn't there, as a restored pane shows it after the
    /// folder was deleted or its disk ejected.
    static func missingMessage(_ path: String) -> String {
        "The folder \(path) isn't there."
    }

    /// The line over a pane at the server `name` with no share mounted
    /// (docs/decisions/0114-server-location.md).
    static func notConnectedMessage(_ name: String) -> String {
        "“\(name)” isn't connected."
    }

    /// The spinner and note for the pane's state, or in column mode the focused column's: the
    /// path names that column's folder. An expanded folder's loads show in its rows, not here.
    private func showStatus() {
        let shown = pane.commandPane.listPane
        status.show(
            shown.state, location: shown.location, volumeName: shown.volumeName,
            connecting: shown.connectingShare.flatMap { $0.isShown ? $0.name : nil })
    }

    /// Shows the status badge while the status has something to say.
    private func showStatusBadge() {
        let hides = !status.isReporting
        if statusBadge.isHidden != hides { statusBadge.isHidden = hides }
    }

    /// Moves `path` to the pane's location once something of it is on screen: its first rows,
    /// or why it couldn't be listed. While the folder loads the path stays at the folder the
    /// pane left, so it never names a folder whose rows haven't arrived. In column mode, the
    /// focused column's folder, once that column has something on screen. A pane whose volume
    /// unmounted before any listing update arrived has no root volume name to show, so the path
    /// waits for the next update that brings one. The window's bar shows it in the same pass,
    /// from `onStatusChange`.
    private func showPath() {
        let shown = pane.commandPane.listPane
        if case .loading = shown.state { return }
        guard let rootVolumeName = shown.rootVolumeName else { return }
        // The pane follows the focused column's folder, and its ancestors start at a share's
        // server.
        path = (pane.ancestors, rootVolumeName)
    }

    /// Shows the pane's path in `bar`, the window's, and has its clicks act on this pane. Until
    /// the pane's first update lands the bar keeps the path it showed and the clicks it had, as
    /// the status line keeps its line, so a click always acts on the pane whose path shows.
    func showPath(in bar: PathBarView) {
        guard let path else { return }
        // The pane, not a column's: it navigates, and in column mode it's in the focused
        // column's folder and makes a column the bar names the focused and last one. The click
        // takes the keys, as a click in the pane's rows does.
        bar.onSelect = { [weak self] location, child in
            guard let self else { return }
            pane.showFolderAbove(location, comingFrom: child)
            view.window?.makeFirstResponder(keyView)
        }
        bar.onOpenInNewTab = { [weak self] folder in self?.openInNewTab(folder) }
        bar.show(path.ancestors, rootVolumeName: path.rootVolumeName)
    }

    // MARK: Folder monitor

    /// Starts a monitor for the list's folder when it changes or its volume mounts again. Each
    /// column starts its own when it shows (`ColumnViewController.startMonitor`). A server has
    /// no folder to watch: its pane lists again on the mount table's changes
    /// (docs/decisions/0114-server-location.md).
    private func startMonitorIfNeeded() {
        guard pane.viewMode == .list,
            pane.location != monitoredLocation || pane.monitorGeneration != monitoredGeneration
        else { return }
        monitoredLocation = pane.location
        monitoredGeneration = pane.monitorGeneration
        guard pane.location.isFolder else { return }
        monitorRequest += 1
        let request = monitorRequest
        let location = pane.location
        startMonitor(for: pane) { [weak self, weak pane] in
            guard let self, let pane else { return false }
            return request == self.monitorRequest && pane.location == location
                && pane.viewMode == .list
        }
    }

    /// Starts a monitor for each expanded folder's pane when it opens and again when its volume
    /// mounts again, as the list's own, so a file made in an expanded folder shows in its rows.
    /// A branch's folder never changes, and a branch that closes stops the monitor handed to
    /// it, as a column does (0148-list-tree.md). It looks over each expanded folder at each
    /// change, a step per folder.
    private func startBranchMonitorsIfNeeded() {
        guard let tree = pane.listTree else { return }
        for branch in tree.branchPanes
        where monitoredBranches.object(forKey: branch)?.intValue != branch.monitorGeneration {
            monitoredBranches.setObject(NSNumber(value: branch.monitorGeneration), forKey: branch)
            let generation = branch.monitorGeneration
            startMonitor(for: branch) { [weak branch] in
                branch?.monitorGeneration == generation
            }
        }
    }

    /// Starts a monitor for `target`'s location on a `BlockingCallThread`, where `FolderMonitor`
    /// must start, and hands it to `target` if it's still there and `isWanted` when it's ready.
    /// Changes it reports go to `target` on the main actor. A server's column has no folder to
    /// watch: it lists again on the mount table's changes (docs/decisions/0114-server-location.md).
    private func startMonitor(for target: Pane, isWanted: @escaping @MainActor () -> Bool) {
        guard monitorsFolders, target.location.isFolder else { return }
        let location = target.location
        let logger = logger
        BlockingCallThread.start { [weak target] in
            let monitor: FolderMonitor
            do {
                monitor = try FolderMonitor(location: location) { [weak target] change in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { target?.apply(change, at: location) }
                    }
                }
            } catch {
                logger.error(
                    """
                    can't watch \(location.folderPath): \
                    \(String(describing: error))
                    """
                )
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let target, isWanted() else {
                        monitor.stop()
                        return
                    }
                    target.monitor = monitor
                }
            }
        }
    }
}
