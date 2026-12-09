import Foundation
import UniformTypeIdentifiers

/// An Automator Quick Action that takes files: one entry of a workflow's `NSServices` whose
/// `NSMessage` is `runWorkflowAsService` and that has `NSSendFileTypes`. These are the
/// documented Services keys of the workflow's Info.plist; its `document.wflow` is Automator's
/// private format and isn't read (docs/decisions/0147-quick-actions.md).
public struct QuickAction: Hashable, Sendable {
    /// The title Finder's Quick Actions menu shows: `NSMenuItem`'s `default`, localized from
    /// the workflow's `ServicesMenu.strings` when it has one.
    public let title: String
    /// The path of the `.workflow` bundle.
    public let workflow: String
    /// The `NSSendFileTypes` UTIs: a file is taken when it conforms to one of them.
    public let types: [String]

    public init(title: String, workflow: String, types: [String]) {
        self.title = title
        self.workflow = workflow
        self.types = types
    }

    /// Whether it takes a selection of `types`: each conforms to one of its types. An empty
    /// selection is taken by none.
    public func takes(_ types: Set<UTType>) -> Bool {
        let taken = self.types.compactMap { UTType($0) }
        return !types.isEmpty && types.allSatisfy { type in taken.contains(where: type.conforms) }
    }

    /// Why a workflow's actions couldn't be read.
    struct ReadError: Error, CustomStringConvertible {
        let description: String
    }

    /// The actions in the Info.plist of the workflow at `path`, in its order. A service that
    /// takes text rather than files, that isn't a workflow's, or whose `NSRequiredContext`
    /// Finder doesn't meet, isn't an action. Reads the disk, so it runs on a
    /// `BlockingCallThread`.
    static func actions(inWorkflowAt path: String) throws(ReadError) -> [QuickAction] {
        let plist = URL(fileURLWithPath: path, isDirectory: true).appending(
            path: "Contents/Info.plist")
        let info: Any
        do {
            info = try PropertyListSerialization.propertyList(
                from: try Data(contentsOf: plist), format: nil)
        } catch {
            throw ReadError(description: "\(plist.path): \(error.localizedDescription)")
        }
        guard let info = info as? [String: Any] else {
            throw ReadError(description: "\(plist.path) isn't a dictionary")
        }
        guard let services = info["NSServices"] as? [[String: Any]] else { return [] }
        // Made only for a workflow with an action, since `Bundle` keeps every one it makes.
        var bundle: Bundle?
        return services.compactMap { service in
            guard service["NSMessage"] as? String == "runWorkflowAsService",
                let types = service["NSSendFileTypes"] as? [String], !types.isEmpty,
                let title = (service["NSMenuItem"] as? [String: Any])?["default"] as? String,
                takesFinder(service["NSRequiredContext"])
            else { return nil }
            bundle = bundle ?? Bundle(path: path)
            let localized =
                bundle?.localizedString(forKey: title, value: title, table: "ServicesMenu")
                ?? title
            return QuickAction(title: localized, workflow: path, types: types)
        }
    }

    /// Finder's bundle ID, which Automator writes as the required context of a Quick Action
    /// that receives files in Finder.
    static let finderID = "com.apple.finder"

    /// Whether AppKit would offer a service with the required context `context` to Finder's
    /// file selection, so Finder lists it: there is none, or it is an empty dictionary, or a
    /// dictionary whose only key, `NSApplicationIdentifier`, names Finder, alone or among other
    /// apps, or an array holding such a dictionary, since an array's dictionaries are
    /// alternatives. `NSServiceCategory` says where the service is grouped, not where it is
    /// offered, so it is left out of the check. Any other key, such as `NSTextContent`, is
    /// about text and isn't met by files.
    static func takesFinder(_ context: Any?) -> Bool {
        guard let context else { return true }
        if let alternatives = context as? [Any] {
            return alternatives.contains { $0 is [String: Any] && takesFinder($0) }
        }
        guard var context = context as? [String: Any] else { return false }
        context["NSServiceCategory"] = nil
        guard let apps = context["NSApplicationIdentifier"] else { return context.isEmpty }
        guard context.count == 1 else { return false }
        let ids = apps as? [String] ?? (apps as? String).map { [$0] } ?? []
        return ids.contains { $0.caseInsensitiveCompare(finderID) == .orderedSame }
    }
}
