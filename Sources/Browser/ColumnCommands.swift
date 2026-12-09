/// → and ←. In column view: → into the column of the selected folder, ← to the column on the
/// left, adding the parent folder's column past the first. In list view, as Finder's: → expands
/// the selected folders and ← collapses them, or on a row inside a folder selects the folder's
/// row (0148-list-tree.md).
public enum ColumnCommands: CommandSet {
    public static let intoFolder = Command(
        id: CommandID("column.intoFolder"), title: "Into Selected Folder",
        chords: [KeyChord(.right)])
    public static let toParent = Command(
        id: CommandID("column.toParent"), title: "To Parent Column", chords: [KeyChord(.left)])

    public static var bindings: [CommandBinding] {
        [
            CommandBinding(intoFolder) {
                if let trail = $0.pane.containingTrail {
                    trail.moveRight(isKeyRepeat: $0.isKeyRepeat)
                } else if $0.pane.listPane.viewMode == .list {
                    $0.pane.expandSelectedFolders()
                }
            },
            CommandBinding(toParent) {
                if let trail = $0.pane.containingTrail {
                    trail.moveLeft(isKeyRepeat: $0.isKeyRepeat)
                } else if $0.pane.listPane.viewMode == .list {
                    $0.pane.collapseSelectedFolders()
                }
            },
        ]
    }
}
