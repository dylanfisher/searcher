import Base
import Foundation
import UniformTypeIdentifiers

/// The Automator Quick Actions a selection can run, as Finder's Quick Actions menu lists the
/// workflows among them: each `.workflow` in the Services folders, read again at each ask so a
/// workflow saved a moment ago is listed, off the main thread. A run is a command run of
/// `/usr/bin/automator` with the files, so the operations panel shows it and a workflow's
/// error stays there. `automator` hands the workflow to Automator's runner, a process launchd
/// owns, so Stop ends the wait for it and the run says the action may still finish. Nothing
/// is undone: a workflow is the user's program (docs/decisions/0147-quick-actions.md).
public struct QuickActions: Sendable {
    /// The title of the submenu that lists them, Finder's.
    public static let menuTitle = "Quick Actions"
    /// Automator's tool, which runs a workflow with input given as lines of text and coerces a
    /// line to a file for an action that takes files.
    public static let automatorPath = "/usr/bin/automator"

    /// The folders searched for `.workflow` bundles, in order.
    public let folders: [String]
    /// The program a run starts. Tests pass a script that stands in for it.
    public let automator: String
    /// Takes each workflow or folder that couldn't be read, which is left out.
    private let log: @Sendable (String) -> Void

    /// The Services folders Finder lists Quick Actions from: the user's, the Mac's and the
    /// system's.
    public init(home: String, log: @escaping @Sendable (String) -> Void) {
        self.init(
            folders: [
                URL(fileURLWithPath: home, isDirectory: true).appending(path: "Library/Services")
                    .path,
                "/Library/Services", "/System/Library/Services",
            ], automator: Self.automatorPath, log: log)
    }

    public init(folders: [String], automator: String, log: @escaping @Sendable (String) -> Void) {
        self.folders = folders
        self.automator = automator
        self.log = log
    }

    /// The actions that take every one of `types`, by title, read from the folders now on a
    /// `BlockingCallThread`, where the types are matched too.
    public func actions(taking types: Set<UTType>) async -> [QuickAction] {
        await BlockingCallThread.run { [self] in
            read().filter { $0.takes(types) }
        }
    }

    /// Every action in the folders, by title, then path, a workflow's name listed from the
    /// first folder where it can be read. A folder that isn't there has none.
    private func read() -> [QuickAction] {
        BlockingCallThread.requireCurrent()
        let files = FileManager.default
        var actions: [QuickAction] = []
        var listed: Set<String> = []
        for folder in folders {
            let names: [String]
            do {
                names = try files.contentsOfDirectory(atPath: folder)
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch {
                log("Quick Actions in \(folder) couldn't be listed: \(error.localizedDescription)")
                continue
            }
            // A name read in an earlier folder, in any case, hides it in the later ones: the
            // user's over the Mac's over the system's, the order every domain search goes in.
            // One that can't be read hides nothing.
            for name in names where name.hasSuffix(".workflow") {
                let key = name.lowercased()
                guard !listed.contains(key) else { continue }
                let path = URL(fileURLWithPath: folder, isDirectory: true).appending(path: name)
                    .path
                do {
                    actions += try QuickAction.actions(inWorkflowAt: path)
                    listed.insert(key)
                } catch {
                    log("the Quick Action \(path) couldn't be read: \(error)")
                }
            }
        }
        return actions.sorted { a, b in
            switch a.title.localizedStandardCompare(b.title) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.workflow < b.workflow
            }
        }
    }

    /// The files a Quick Action in `context` runs on: the selection in display order, read from
    /// the rows' names as Copy Path reads them. Nil when one can't run: with nothing selected,
    /// at a server, while a selected row has no location, without `commandRuns`, and for a name
    /// with a line break, since `automator` takes the files as lines.
    @MainActor
    public static func files(in context: CommandContext) -> [String]? {
        let pane = context.pane
        guard context.commandRuns != nil, pane.location.isFolder,
            let selected = ClipboardCommands.selectedURLs(in: pane, outermost: false),
            !selected.isEmpty
        else { return nil }
        let paths = selected.map(\.path)
        return paths.contains { $0.contains("\n") } ? nil : paths
    }

    /// The program and arguments that run `action` on `files`: the files are one input of a
    /// line each.
    func arguments(running action: QuickAction, on files: [String]) -> [String] {
        [automator, "-i", files.joined(separator: "\n"), action.workflow]
    }

    /// Runs `action` on the files of `context` (`files(in:)`) as a command run, in the pane's
    /// folder, listed by the context's window. Does nothing when it can't run.
    @MainActor
    public func run(_ action: QuickAction, in context: CommandContext) {
        guard let runs = context.commandRuns, let files = Self.files(in: context) else { return }
        runs.start(
            title: action.title, arguments: arguments(running: action, on: files),
            in: context.pane.location.folderPath, workspace: context.windowWorkspace?.id,
            // `automator` hands the workflow to Automator's runner, which a stop doesn't end.
            outlivesStop: true)
    }
}
