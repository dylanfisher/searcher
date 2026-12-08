import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// What the app asks the system to do outside its own windows. Interface supplies the real one;
/// the pane never touches the workspace itself.
@MainActor
public protocol SystemActions: AnyObject, Sendable {
    /// Opens files in their default apps, as Finder's Open does: one open per app, carrying all
    /// of that app's files in the order given, the apps in the order of their first files. A file
    /// no app opens gets the system's own alert, once per file. `urls` isn't empty.
    func openFiles(_ urls: [URL])
    func openURL(_ url: URL)
    /// Replaces what the general pasteboard holds with `text`.
    func copyToPasteboard(_ text: String)
    /// Shows `urls` selected in Finder.
    func revealInFinder(_ urls: [URL])
    /// Opens Finder's Info window for each of `urls` and brings Finder to the front. Asking
    /// Finder can wait on it, so the request runs off the main thread.
    func showInfo(_ urls: [URL])
    /// Opens `folder` in the app with `bundleID`, or shows an error naming the bundle ID when no
    /// app on the Mac has it.
    func open(_ folder: URL, inAppWithBundleID bundleID: String)
    /// Opens `urls` in the app at `application`.
    func open(_ urls: [URL], withApplicationAt application: URL)
    /// The apps that can open a file of `type`, as Launch Services lists them. Asking Launch
    /// Services can block, so it is called off the main thread.
    nonisolated func applicationURLs(toOpen type: UTType) -> [URL]
    /// The app that opens a file of `type` by default, or nil when none does. Called off the main
    /// thread, as `applicationURLs(toOpen:)` is.
    nonisolated func defaultApplicationURL(toOpen type: UTType) -> URL?
    /// The app at `url` as Open With lists it, without its icon: its name, bundle ID and
    /// version. Reading them reads the app's bundle, so it is called off the main thread.
    nonisolated func application(at url: URL) -> OpenWith.App
    /// The icon of the app at `url` as Finder shows it, at 16 points, 2x, or nil when it can't be
    /// made. Called off the main thread.
    nonisolated func applicationIcon(at url: URL) async -> CGImage?
}
