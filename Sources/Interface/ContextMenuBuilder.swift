import AppKit
import Browser

/// Builds the context menus of the list and of each column, the only place context menus are
/// built. Each item runs a registered command on the table that was clicked, with the command's
/// title and first chord from the registry, and the symbol Finder shows on its item of the same
/// name, except Open With, whose apps `OpenWithMenu` lists, Quick Actions, which
/// `QuickActionsMenu` lists, and Share…, which AppKit's sharing picker fills. As in the main
/// menu, a chord without Command, Control or Option shows no key equivalent. AppKit adds the services that take the selection when it shows the menu, through
/// `ListingViewController`'s `NSServicesMenuRequestor`
/// (docs/decisions/0070-context-menus-and-services.md).
@MainActor
enum ContextMenuBuilder {
    enum Item {
        case command(CommandID)
        /// The Open With submenu for the clicked table's selection.
        case openWith
        /// AppKit's Share… submenu for the selection.
        case share
        /// Finder's tag dots for the selection (`TagDotsView`).
        case tags
        /// The Quick Actions submenu for the selection, left out in a window without Quick
        /// Actions (docs/decisions/0147-quick-actions.md).
        case quickActions
        /// A Commands submenu of the user's commands in the registry, left out when there are
        /// none (docs/decisions/0141-config-commands.md).
        case userCommands
        case separator
    }

    /// Why a context menu couldn't be built from the registry.
    enum BuildError: Error, CustomStringConvertible {
        case unregistered(CommandID)

        var description: String {
            switch self {
            case .unregistered(let id): "a context menu lists \(id), which isn't registered"
            }
        }
    }

    /// For a right-click on a row, which is selected first if it wasn't: what acts on the
    /// selection.
    static let rowItems: [Item] = [
        .command(NavigationCommands.open.id), .openWith,
        .command(NavigationCommands.showPackageContents.id),
        .command(WindowCommands.openInNewTab.id), .command(DualPaneCommands.openInOtherPane.id),
        .separator,
        .command(ViewCommands.toggleQuickLook.id),
        .separator,
        .command(SystemCommands.getInfo.id),
        .command(FileCommands.rename.id), .command(FileCommands.duplicate.id),
        .command(FileCommands.compress.id),
        .command(FileCommands.copyToOtherPane.id), .command(FileCommands.moveToOtherPane.id),
        .separator,
        .command(ClipboardCommands.cut.id), .command(ClipboardCommands.copy.id),
        .command(SystemCommands.copyPath.id), .share,
        .separator,
        // Where Finder puts its tag dots: after Share….
        .tags,
        .separator,
        // Where Finder puts its Quick Actions: after the tags.
        .quickActions,
        .command(SystemCommands.revealInFinder.id),
        .userCommands,
        .separator,
        .command(FileCommands.moveToTrash.id),
    ]

    /// For a right-click on a row when the selection holds a server's share that isn't mounted:
    /// Open, which is off until the share can be mounted, and nothing else, since nothing acts
    /// on such a share (docs/decisions/0115-server-shares.md).
    static let unmountedShareItems: [Item] = [.command(NavigationCommands.open.id)]

    /// For a right-click below the rows: what acts on the folder shown.
    static let folderItems: [Item] = [
        .command(FileCommands.newFolder.id),
        .separator,
        .command(ClipboardCommands.paste.id), .command(ClipboardCommands.moveHere.id),
        .separator,
        .command(SystemCommands.openTerminal.id),
    ]

    /// The SF Symbol on each command's item, for the commands whose Finder item of the same name
    /// shows one on macOS 26. Names that also exist on macOS 14, the oldest the app runs on:
    /// "doc.on.doc" is Finder's "document.on.document" under its older name.
    static let symbols: [CommandID: String] = [
        NavigationCommands.open.id: "arrow.up.forward.app",
        ViewCommands.toggleQuickLook.id: "eye",
        FileCommands.rename.id: "pencil",
        FileCommands.duplicate.id: "plus.square.on.square",
        // Finder's binary names "zipper.page", this symbol's name since macOS 15.
        FileCommands.compress.id: "doc.zipper",
        ClipboardCommands.cut.id: "scissors",
        ClipboardCommands.copy.id: "doc.on.doc",
        ClipboardCommands.paste.id: "doc.on.clipboard",
        FileCommands.moveToTrash.id: "trash",
        FileCommands.newFolder.id: "folder.badge.plus",
        SystemCommands.openTerminal.id: "apple.terminal",
        SystemCommands.getInfo.id: "info.circle",
    ]

    /// The item a server's share row adds below `rowItems`: `Eject “music”`, titled as the
    /// sidebar's, which sends `action` to `target` with the share's mount point as its
    /// represented object (docs/decisions/0114-server-location.md).
    static func ejectItem(
        named name: String, mountPoint: String, target: AnyObject, action: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: WorkspaceSidebarViewController.ejectTitle(name), action: action,
            keyEquivalent: "")
        item.target = target
        item.representedObject = mountPoint
        return item
    }

    /// A menu of `items` whose commands run on `target`, which also turns each item off while its
    /// command would do nothing. Share… shares `selection`, and the tag dots show its tags once
    /// they are read.
    static func build(
        _ items: [Item], registry: CommandRegistry, target: ListingTableView, selection: [URL]
    ) throws(BuildError) -> NSMenu {
        let menu = NSMenu()
        for item in items {
            switch item {
            case .separator:
                menu.addItem(.separator())
            case .openWith:
                menu.addItem(OpenWithMenu(target: { [weak target] in target?.openWith() }).item)
            case .share:
                menu.addItem(NSSharingServicePicker(items: selection).standardShareMenuItem)
            case .quickActions:
                guard target.quickActions() != nil else { continue }
                menu.addItem(
                    QuickActionsMenu(target: { [weak target] in target?.quickActions() }).item)
            case .tags:
                let dots = TagDotsView(
                    isEnabled: { [weak target] id in target?.canRunCommand(id) == true },
                    toggle: { [weak target] tag in target?.run(TagCommands.command(for: tag).id) })
                if !selection.isEmpty { dots.readTags(of: selection.map(\.path)) }
                let item = NSMenuItem()
                item.view = dots
                menu.addItem(item)
            case .userCommands:
                let commands = registry.commands.filter { UserCommand.isUser($0.id) }
                guard !commands.isEmpty else { continue }
                let submenu = NSMenu(title: UserCommand.menuTitle)
                for command in commands {
                    submenu.addItem(commandItem(command, target: target))
                }
                let item = NSMenuItem(title: UserCommand.menuTitle, action: nil, keyEquivalent: "")
                item.submenu = submenu
                menu.addItem(item)
            case .command(let id):
                guard let command = registry.command(for: id) else { throw .unregistered(id) }
                let menuItem = commandItem(command, target: target)
                if let symbol = symbols[id] { menuItem.image = .symbol(symbol) }
                menu.addItem(menuItem)
            }
        }
        return menu
    }

    /// An item that runs `command` on `target`, with its first chord.
    private static func commandItem(_ command: Command, target: ListingTableView) -> NSMenuItem {
        let item = NSMenuItem(
            title: command.title, action: #selector(ListingTableView.runMenuCommand(_:)),
            keyEquivalent: "")
        item.representedObject = command.id
        item.target = target
        if let chord = MainMenuBuilder.menuChords(of: command).first {
            MainMenuBuilder.set(chord, on: item)
        }
        return item
    }
}
