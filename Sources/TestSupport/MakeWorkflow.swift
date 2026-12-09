import Foundation

/// Writes an Automator Quick Action `<title>.workflow` into `folder`, as Automator saves one
/// that receives files in Finder: `Contents/Info.plist` with one `NSServices` entry for
/// `types`, limited to Finder by `NSRequiredContext`, and `Contents/document.wflow` with one Run
/// Shell Script action. The script takes the files as arguments and appends each file's path
/// to `<file>.ran` beside it; given a file whose name holds "fail", it writes "failed on
/// <path>" to stderr and exits 3, which Automator reports as the action's error.
///
/// The document is written by hand, not saved by Automator: the fewest keys Automator's runner
/// needs to run it (docs/decisions/0147-quick-actions.md).
@discardableResult
public func makeWorkflow(
    titled title: String, types: [String], in folder: URL, name: String? = nil
) throws -> URL {
    let workflow = folder.appending(path: "\(name ?? title).workflow")
    let contents = workflow.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let service: [String: Any] = [
        "NSMenuItem": ["default": title],
        "NSMessage": "runWorkflowAsService",
        "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"],
        "NSSendFileTypes": types,
    ]
    try writePlist(["NSServices": [service]], to: contents.appending(path: "Info.plist"))
    try writePlist(workflowDocument(), to: contents.appending(path: "document.wflow"))
    return workflow
}

/// Writes `plist` to `url` as an XML property list.
public func writePlist(_ plist: Any, to url: URL) throws {
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: url)
}

private let workflowScript = """
    for f in "$@"; do
      case "$(basename "$f")" in *fail*) echo "failed on $f" >&2; exit 3;; esac
      printf '%s\\n' "$f" >> "$f.ran"
    done
    """

/// A function, since a dictionary of `Any` isn't `Sendable` and can't be a global.
private func workflowDocument() -> [String: Any] {
    [
        "AMApplicationBuild": "528",
        "AMApplicationVersion": "2.10",
        "AMDocumentVersion": "2",
        "actions": [
            [
                "action": [
                    "AMAccepts": [
                        "Container": "List", "Optional": true, "Types": ["com.apple.cocoa.string"],
                    ],
                    "AMActionVersion": "2.0.3",
                    "AMApplication": ["Automator"],
                    "AMParameterProperties": [
                        "COMMAND_STRING": [String: Any](),
                        "CheckedForUserDefaultShell": [String: Any](),
                        "inputMethod": [String: Any](), "shell": [String: Any](),
                        "source": [String: Any](),
                    ],
                    "AMProvides": ["Container": "List", "Types": ["com.apple.cocoa.string"]],
                    "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
                    "ActionName": "Run Shell Script",
                    "ActionParameters": [
                        "COMMAND_STRING": workflowScript, "CheckedForUserDefaultShell": true,
                        // 1 passes the input as arguments, not on stdin.
                        "inputMethod": 1, "shell": "/bin/sh", "source": "",
                    ],
                    "BundleIdentifier": "com.apple.RunShellScript",
                    "CFBundleVersion": "2.0.3",
                    "CanShowSelectedItemsWhenRun": false,
                    "CanShowWhenRun": true,
                    "Category": ["AMCategoryUtilities"],
                    "Class Name": "RunShellScriptAction",
                    "InputUUID": "6F2A4C2E-1B3D-4E5F-8A9B-0C1D2E3F4A5B",
                    "Keywords": [String](),
                    "OutputUUID": "7A3B5D3F-2C4E-4F60-9BAC-1D2E3F4A5B6C",
                    "UUID": "8B4C6E40-3D5F-4071-ACBD-2E3F4A5B6C7D",
                    "UnlocalizedApplications": ["Automator"],
                    "arguments": [String: Any](),
                    "isViewVisible": 1,
                ] as [String: Any],
                "isViewVisible": 1,
            ] as [String: Any]
        ],
        "connectors": [String: Any](),
        "workflowMetaData": [
            "serviceApplicationBundleID": "com.apple.finder",
            "serviceApplicationPath": "/System/Library/CoreServices/Finder.app",
            "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
            "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
            "serviceProcessesInput": 0,
            "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
        ] as [String: Any],
    ]
}
