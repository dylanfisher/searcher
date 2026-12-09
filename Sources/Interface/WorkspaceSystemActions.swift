import AppKit
import Base
import Browser
import QuickLookThumbnailing
import UniformTypeIdentifiers
import os

/// `SystemActions` through `NSWorkspace`, the general pasteboard and Apple Events to Finder.
/// Opening files reads their types and looks up their default apps, which blocks on a slow share,
/// so it runs on a `BlockingCallThread`, as listing the apps for a type runs off the main thread.
/// Get Info waits for Finder's reply, so it runs off the main thread too. Copying, revealing and
/// opening files in a given app read no file's type, and run on the main thread.
@MainActor
public final class WorkspaceSystemActions: SystemActions {
    /// No app on the Mac has the bundle ID a setting names.
    public struct AppNotFound: LocalizedError {
        public let bundleID: String

        public var errorDescription: String? {
            "There’s no app with the bundle ID “\(bundleID)”."
        }
    }

    /// macOS refused to let the app send Finder Apple Events: the user turned it down in the
    /// Automation prompt, or turned it off in System Settings since. The alert's first button
    /// opens the Automation list, as `AccessDeniedView` opens the Full Disk Access one.
    public struct AutomationDenied: LocalizedError, RecoverableError {
        /// The Automation pane of Privacy & Security.
        static let automationSettings = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
        static let buttonTitle = "Open Automation Settings"

        /// Opens a URL, for the Automation list.
        let openURL: @Sendable (URL) -> Void

        public var errorDescription: String? {
            "Searcher can’t show Finder’s Info window"
        }

        public var recoverySuggestion: String? {
            "macOS lets Searcher ask Finder for Info windows only with Automation permission. "
                + "Turn on Finder under Searcher in the Automation list."
        }

        public var recoveryOptions: [String] { [Self.buttonTitle, Dialog.ok] }

        public func attemptRecovery(optionIndex recoveryOptionIndex: Int) -> Bool {
            guard recoveryOptionIndex == 0 else { return false }
            openURL(Self.automationSettings)
            return true
        }
    }

    /// Finder didn't open the Info windows for another reason: it didn't answer in
    /// `finderTimeout`, or an item is gone.
    public struct InfoFailed: LocalizedError {
        public let reason: String

        public var errorDescription: String? {
            "Finder didn’t show the Info window"
        }

        public var recoverySuggestion: String? { reason }
    }

    /// How long Get Info waits for Finder's reply. The wait is off the main thread; a busy
    /// Finder that answers later still opens the windows.
    nonisolated static let finderTimeout: TimeInterval = 30
    /// The Apple Event errors that mean macOS refused the event: `errAEEventNotPermitted` and
    /// `errAEEventWouldRequireUserConsent`.
    nonisolated static let automationDeniedCodes: Set<Int> = [-1743, -1744]
    /// `errAETimeout`: Finder didn't reply within `finderTimeout`.
    nonisolated static let timeoutCode = -1712

    private let logger = Logger(category: .systemActions)
    /// The app with a bundle ID, or nil when there is none.
    private let applicationURL: @MainActor (String) -> URL?
    /// Shows the user an action that failed.
    private let presentError: @MainActor (any Error) -> Void

    /// Asks Finder to open the Info windows of some items, waiting for its reply. Called off the
    /// main thread.
    private let sendToFinder: @Sendable ([URL]) throws -> Void
    /// Opens a URL in its default app, showing the system's alert when none opens it: a file
    /// opened alone, a web link, the Automation list. It reads a file's type, so it is called off
    /// the main thread.
    private let openURL: @Sendable (URL) -> Void
    /// The app that opens the file at a URL by default, or nil when none does. It reads the
    /// file's type, so it is called off the main thread.
    private let defaultApplication: @Sendable (URL) -> URL?
    /// Opens files in the app at a URL, then calls back with the error the open met, if any.
    private let openInApplication:
        @MainActor ([URL], URL, @escaping @Sendable ((any Error)?) -> Void) -> Void
    /// What `copyToPasteboard` writes to: the general pasteboard, or in a test one of its own.
    private let pasteboard: NSPasteboard
    /// A Get Info request is waiting for Finder.
    private(set) var isShowingInfo = false

    public convenience init() {
        self.init(
            applicationURL: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
            presentError: { _ = NSApp.presentError($0) },
            sendToFinder: Self.openInfoWindows,
            openURL: { url in
                if !NSWorkspace.shared.open(url) {
                    Logger(category: .systemActions).error(
                        "NSWorkspace couldn't open \(url.absoluteString)")
                }
            },
            defaultApplication: { NSWorkspace.shared.urlForApplication(toOpen: $0) },
            openInApplication: { urls, application, done in
                NSWorkspace.shared.open(
                    urls, withApplicationAt: application,
                    configuration: NSWorkspace.OpenConfiguration()
                ) { _, error in done(error) }
            }, pasteboard: .general)
    }

    /// Tests pass a lookup that finds nothing and a `presentError` that records, so nothing opens
    /// and no alert shows, and a `sendToFinder` that records, since a test never sends Finder an
    /// Apple Event. A test that opens files passes a `defaultApplication` of its own and an
    /// `openURL` and `openInApplication` that record. A test's copies go to a pasteboard of its
    /// own, never the general one.
    init(
        applicationURL: @escaping @MainActor (String) -> URL?,
        presentError: @escaping @MainActor (any Error) -> Void,
        sendToFinder: @escaping @Sendable ([URL]) throws -> Void = { urls in
            preconditionFailure("a test asked Finder for the Info windows of \(urls)")
        },
        openURL: @escaping @Sendable (URL) -> Void = { url in
            preconditionFailure("a test asked to open \(url)")
        },
        defaultApplication: @escaping @Sendable (URL) -> URL? = { url in
            preconditionFailure("a test asked for the default app of \(url)")
        },
        openInApplication:
            @escaping @MainActor ([URL], URL, @escaping @Sendable ((any Error)?) -> Void) -> Void =
            {
                urls, application, _ in
                preconditionFailure("a test asked to open \(urls) with \(application)")
            },
        pasteboard: NSPasteboard = .withUniqueName()
    ) {
        self.applicationURL = applicationURL
        self.presentError = presentError
        self.sendToFinder = sendToFinder
        self.openURL = openURL
        self.defaultApplication = defaultApplication
        self.openInApplication = openInApplication
        self.pasteboard = pasteboard
    }

    /// One file opens alone, as `NSWorkspace.open(_:)` opens it. Several are looked up on one
    /// `BlockingCallThread`, since each lookup reads a file's type, and then opened from the main
    /// thread as `fileOpens` groups them (docs/decisions/0145-open-several-items.md).
    public func openFiles(_ urls: [URL]) {
        precondition(!urls.isEmpty, "openFiles ran with no files")
        guard urls.count > 1 else { return open(urls[0]) }
        let defaultApplication = defaultApplication
        BlockingCallThread.start {
            let opens = Self.fileOpens(urls, defaultApplication: defaultApplication)
            Task { @MainActor in
                for open in opens {
                    if let application = open.application {
                        self.open(open.urls, withApplicationAt: application)
                    } else {
                        self.open(open.urls[0])
                    }
                }
            }
        }
    }

    /// One open of some of the files `openFiles` was given: all of an app's files, or one file
    /// the system opens alone (`application` nil).
    struct FileOpen: Equatable, Sendable {
        var urls: [URL]
        let application: URL?
    }

    /// `urls` grouped into opens: one per default app, holding that app's files in the order
    /// given, in the order of each app's first file. A file with no default app, or that is an
    /// app, is an open of its own: Launch Services names an app as its own default app, and an
    /// app handed itself as a document isn't launched.
    nonisolated static func fileOpens(
        _ urls: [URL], defaultApplication: (URL) -> URL?
    ) -> [FileOpen] {
        var opens: [FileOpen] = []
        var openOfApplication: [String: Int] = [:]
        for url in urls {
            guard let application = defaultApplication(url), !isApplication(url, application)
            else {
                opens.append(FileOpen(urls: [url], application: nil))
                continue
            }
            if let index = openOfApplication[application.path] {
                opens[index].urls.append(url)
            } else {
                openOfApplication[application.path] = opens.count
                opens.append(FileOpen(urls: [url], application: application))
            }
        }
        return opens
    }

    /// Whether `url`, whose default app is `application`, is an app itself: the lookup named it,
    /// or its extension is an application type. The extension catches an app the lookup names
    /// at another path, as Safari's is in a cryptex. Neither reads the file system.
    private nonisolated static func isApplication(_ url: URL, _ application: URL) -> Bool {
        application.path == url.path
            || UTType(filenameExtension: url.pathExtension, conformingTo: .directory)?
                .conforms(to: .application) == true
    }

    public func openURL(_ url: URL) {
        open(url)
    }

    public func copyToPasteboard(_ text: String) {
        pasteboard.clearContents()
        if !pasteboard.setString(text, forType: .string) {
            logger.error("couldn't write \(text.count) characters to the pasteboard")
        }
    }

    public func revealInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Sends Finder one event for every item, on a thread of its own, since Finder can take its
    /// time to answer and macOS holds the first event while it asks the user for Automation
    /// permission. A refusal is presented as `AutomationDenied`, any other failure as
    /// `InfoFailed`.
    ///
    /// One request is in flight at a time: while Finder hasn't answered, another Get Info does
    /// nothing, so pressing ⌘I again at a hung Finder doesn't pile up windows for when it wakes.
    /// A timeout (`errAETimeout`) is logged and not presented: Finder keeps the event and opens
    /// the windows once it gets to it.
    public func showInfo(_ urls: [URL]) {
        guard !isShowingInfo else {
            logger.info("Get Info ignored: Finder hasn't answered the last one")
            return
        }
        isShowingInfo = true
        let send = sendToFinder
        let openURL = openURL
        BlockingCallThread.start {
            var failure: (any Error)?
            do {
                try send(urls)
            } catch {
                let code = (error as NSError).code
                if Self.automationDeniedCodes.contains(code) {
                    failure = AutomationDenied(openURL: openURL)
                } else if code != Self.timeoutCode {
                    failure = InfoFailed(reason: error.localizedDescription)
                } else {
                    Logger(category: .systemActions).error(
                        "Finder didn't answer Get Info in \(Self.finderTimeout) s")
                }
            }
            Task { @MainActor [failure] in
                self.isShowingInfo = false
                if let failure { self.fail(failure) }
            }
        }
    }

    /// Finder's Get Info for `url`: one `open` of the `information window` of the item, as
    /// AppleScript sends `open information window of item`. The specifier is the direct object
    /// itself, not in a list: Finder opens the items of a list, a folder as a Finder window, and
    /// answers without an error.
    nonisolated static func infoEvent(for url: URL) -> NSAppleEventDescriptor {
        // The `iwnd` property of the item, where the item is a `cobj` specifier of form
        // `indx` with the file URL as its data, as AppleScript sends it. A bare file URL as
        // the container gets OSStatus -1728 from Finder.
        let item = Self.objectSpecifier()
        item.setDescriptor(
            NSAppleEventDescriptor(typeCode: DescType(cObject)),
            forKeyword: AEKeyword(keyAEDesiredClass))
        item.setDescriptor(
            NSAppleEventDescriptor(enumCode: DescType(formAbsolutePosition)),
            forKeyword: AEKeyword(keyAEKeyForm))
        item.setDescriptor(
            NSAppleEventDescriptor(fileURL: url), forKeyword: AEKeyword(keyAEKeyData))
        item.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
        let window = Self.objectSpecifier()
        window.setDescriptor(
            NSAppleEventDescriptor(typeCode: DescType(cProperty)),
            forKeyword: AEKeyword(keyAEDesiredClass))
        window.setDescriptor(
            NSAppleEventDescriptor(enumCode: DescType(formPropertyID)),
            forKeyword: AEKeyword(keyAEKeyForm))
        window.setDescriptor(
            NSAppleEventDescriptor(typeCode: informationWindow),
            forKeyword: AEKeyword(keyAEKeyData))
        window.setDescriptor(item, forKeyword: AEKeyword(keyAEContainer))
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments),
            targetDescriptor: finder(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(window, forKeyword: AEKeyword(keyDirectObject))
        return event
    }

    /// The events that open the Info windows of `urls`: one `infoEvent` per item, in order.
    nonisolated static func infoEvents(for urls: [URL]) -> [NSAppleEventDescriptor] {
        urls.map { infoEvent(for: $0) }
    }

    private nonisolated static func objectSpecifier() -> NSAppleEventDescriptor {
        guard
            let specifier = NSAppleEventDescriptor.record().coerce(
                toDescriptorType: DescType(typeObjectSpecifier))
        else {
            preconditionFailure("an Apple Event record didn't coerce to an object specifier")
        }
        return specifier
    }

    /// Finder's `activate`, with no window named, which brings Finder to the front.
    nonisolated static func activateEvent() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kAEMiscStandards), eventID: AEEventID(kAEActivate),
            targetDescriptor: finder(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
    }

    private nonisolated static func finder() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(bundleIdentifier: GlobalFileViewerSetting.finder)
    }
    /// Finder's `information window` property of an item, from its scripting dictionary.
    nonisolated static let informationWindow: DescType = 0x6977_6E64  // 'iwnd'

    /// Sends `infoEvents` and then `activateEvent` and waits for each reply, throwing the first
    /// error Apple Events or Finder's reply gives, and sending nothing after it.
    /// Asks for Automation permission first, with no timeout, so a prompt the user takes a while
    /// to answer doesn't use up the event's `finderTimeout`.
    private nonisolated static func openInfoWindows(_ urls: [URL]) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard let target = finder().aeDesc else {
            preconditionFailure("Finder's bundle ID made no Apple Event address")
        }
        let permission = AEDeterminePermissionToAutomateTarget(
            target, AEEventClass(typeWildCard), AEEventID(typeWildCard), true)
        if permission != noErr {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(permission))
        }
        for event in infoEvents(for: urls) + [activateEvent()] {
            let reply = try event.sendEvent(
                options: [.waitForReply, .canInteract], timeout: finderTimeout)
            let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0
            if code != 0 {
                let message = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?
                    .stringValue
                throw NSError(
                    domain: NSOSStatusErrorDomain, code: Int(code),
                    userInfo: message.map { [NSLocalizedDescriptionKey: $0] } ?? [:])
            }
        }
    }

    public func open(_ folder: URL, inAppWithBundleID bundleID: String) {
        guard let app = applicationURL(bundleID) else {
            fail(AppNotFound(bundleID: bundleID))
            return
        }
        open([folder], withApplicationAt: app)
    }

    public func open(_ urls: [URL], withApplicationAt application: URL) {
        openInApplication(urls, application) { error in
            guard let error else { return }
            Task { @MainActor in self.fail(error) }
        }
    }

    public nonisolated func applicationURLs(toOpen type: UTType) -> [URL] {
        dispatchPrecondition(condition: .notOnQueue(.main))
        return NSWorkspace.shared.urlsForApplications(toOpen: type)
    }

    public nonisolated func defaultApplicationURL(toOpen type: UTType) -> URL? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        return NSWorkspace.shared.urlForApplication(toOpen: type)
    }

    /// Reads the app's bundle through Browser, logging an app with no readable bundle.
    public nonisolated func application(at url: URL) -> OpenWith.App {
        dispatchPrecondition(condition: .notOnQueue(.main))
        return OpenWith.App(readingBundleAt: url) { url in
            Logger(category: .openWith).error(
                "no readable bundle at \(url.path); listed by its path")
        }
    }

    /// Asks Quick Look, which draws in its own process, for the icon Finder shows. An icon Quick
    /// Look can't make is logged and left out.
    public nonisolated func applicationIcon(at url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 16, height: 16), scale: 2,
            representationTypes: .icon)
        var icon: CGImage?
        do {
            icon = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                .cgImage
        } catch {
            Logger(category: .openWith).error(
                "no icon for \(url.path): \(error.localizedDescription)"
            )
        }
        return icon
    }

    private func fail(_ error: any Error) {
        logger.error("\(error.localizedDescription)")
        presentError(error)
    }

    /// Opens `url` alone on a thread of its own, since reading a file's type can block on a share
    /// that stopped answering (docs/decisions/0038-slow-volumes.md).
    private func open(_ url: URL) {
        let openURL = openURL
        BlockingCallThread.start { openURL(url) }
    }
}
