import AppKit
import Browser

/// The Quick Actions submenu of a row's context menu: the Automator Quick Actions that take
/// every selected item, by title, each running on the selection as a command run. The
/// workflows are read again each time the row menu is built, off the main thread, and the
/// submenu shows Loading… until they land, then the actions, or No Quick Actions Apply, the
/// menu still open. It is off while the selection can't run one (`QuickActions.files(in:)`)
/// (docs/decisions/0147-quick-actions.md).
@MainActor
final class QuickActionsMenu: NSObject, NSMenuItemValidation {
    /// What the menu acts on: where the actions are found and how they run, and the context of
    /// the pane whose selection they run on.
    struct Target {
        let quickActions: QuickActions
        let context: CommandContext
    }

    static let loadingTitle = OpenWithMenu.loadingTitle
    /// What the submenu shows when no action takes the selection, as AppKit's Services menu
    /// shows "No Services Apply".
    static let noneTitle = "No Quick Actions Apply"

    /// The item that shows the submenu. It holds this object; the items only point back at it
    /// weakly.
    let item: NSMenuItem
    private let target: @MainActor () -> Target?
    /// The actions listed, once read.
    private var actions: [QuickAction]?

    /// `target` is read now, to read the actions for the selection, and again when an item is
    /// validated or chosen.
    init(target: @escaping @MainActor () -> Target?) {
        self.target = target
        item = NSMenuItem(title: QuickActions.menuTitle, action: nil, keyEquivalent: "")
        super.init()
        item.submenu = NSMenu(title: QuickActions.menuTitle)
        // An action of our own, which AppKit never sends, so `validateMenuItem` turns the item
        // off while the selection can't run an action.
        item.target = self
        item.action = #selector(showSubmenu(_:))
        item.representedObject = self
        fill()
        guard let first = target() else { return }
        let types = OpenWith.types(in: first.context.pane)
        // The main queue runs during menu tracking, so the actions land in the open menu.
        Task { [weak self] in
            let actions = await first.quickActions.actions(taking: types)
            guard let self else { return }
            self.actions = actions
            fill()
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let target = target() else { return false }
        return QuickActions.files(in: target.context) != nil
    }

    /// Fills the submenu with the actions, or Loading… while they are read.
    private func fill() {
        guard let menu = item.submenu else { return }
        menu.removeAllItems()
        guard let actions else {
            menu.addItem(NSMenuItem(title: Self.loadingTitle, action: nil, keyEquivalent: ""))
            return
        }
        guard !actions.isEmpty else {
            menu.addItem(NSMenuItem(title: Self.noneTitle, action: nil, keyEquivalent: ""))
            return
        }
        for (index, action) in actions.enumerated() {
            let item = NSMenuItem(
                title: action.title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
    }

    /// Never sent: AppKit shows the submenu instead.
    @objc private func showSubmenu(_ sender: NSMenuItem) {}

    @objc private func choose(_ sender: NSMenuItem) {
        guard let actions, actions.indices.contains(sender.tag) else {
            preconditionFailure("Quick Actions item \"\(sender.title)\" lists no action")
        }
        // The window closed while the menu was open.
        guard let target = target() else { return }
        target.quickActions.run(actions[sender.tag], in: target.context)
    }
}
