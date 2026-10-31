import Base
import Browser
import Foundation

/// The Size and Date Modified text of a list row, in Finder's formats: "4.2 MB", "Zero bytes",
/// "--" for anything without a size, and "Today at 9:41 AM" or "Sep 13, 2020 at 12:26 PM". A
/// folder waiting for its walk shows `pendingSize` until the walk ends, then its size, after
/// `partialPrefix` when part of its tree couldn't be read. Column view's preview writes its dates
/// in the longest form that fits, as Finder's does: "Friday, October 16, 2026 at 12:50 PM", then
/// "October 16, 2026 at 12:50 PM".
@MainActor
public struct EntryCellFormatter {
    /// A folder whose walk hasn't ended.
    public static let pendingSize = "…"
    /// Anything without a size: a link, a folder whose sizes aren't shown, aren't walked or whose
    /// walk failed.
    public static let noSize = "--"
    /// Before a folder's size when the walk couldn't read all of it, so the size is a lower bound.
    public static let partialPrefix = "≥ "
    /// The Kind of a server's share row, which shows `noSize` for its Size and Date Modified:
    /// the share's entry carries no date of its own (docs/decisions/0114-server-location.md).
    public static let shareKind = "Volume"
    /// The forms of the preview's dates, longest first, as Finder's preview steps down from the
    /// full date to fit one on its line.
    public static let longDateStyles: [DateFormatter.Style] = [.full, .long, .medium, .short]

    private let sizes: ByteCountFormatter
    private let dates: DateFormatter
    /// The preview's formatters, by date style.
    private let longDates: [DateFormatter.Style: DateFormatter]
    private let memo: DateTextMemo

    /// Sizes always use the system locale, since `ByteCountFormatter` takes no other.
    public init(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) {
        sizes = ByteCountFormatter()
        sizes.countStyle = .file
        // Listing the units, bytes included, gives "Zero bytes" where the default gives "Zero KB".
        sizes.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB, .usePB, .useEB]
        dates = DateFormatter()
        dates.locale = locale
        dates.timeZone = timeZone
        dates.dateStyle = .medium
        dates.timeStyle = .short
        dates.doesRelativeDateFormatting = true
        var longDates: [DateFormatter.Style: DateFormatter] = [:]
        for style in Self.longDateStyles {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = style
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
            longDates[style] = formatter
        }
        self.longDates = longDates
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = timeZone
        memo = DateTextMemo(calendar: calendar)
    }

    /// The Size text of `entry`. `folderSize` is its walked size, for a folder,
    /// `showsFolderSizes` whether the pane shows its folders' sizes, without which a folder has
    /// no size, and `awaitsFolderSizes` whether a folder without one waits for a walk.
    public func size(
        _ entry: DirectoryEntry, folderSize: Listing.FolderSizeValue?, showsFolderSizes: Bool,
        awaitsFolderSizes: Bool
    ) -> String {
        if let size = entry.size { return sizes.string(fromByteCount: size) }
        guard showsFolderSizes, entry.type.isFolderOnDisk else { return Self.noSize }
        switch folderSize {
        case nil: return awaitsFolderSizes ? Self.pendingSize : Self.noSize
        case .failed: return Self.noSize
        case .size(let bytes, let isPartial):
            let text = sizes.string(fromByteCount: bytes)
            return isPartial ? Self.partialPrefix + text : text
        }
    }

    /// A byte count in the Size column's format, for text that isn't a row's, such as an
    /// operation's progress.
    public func bytes(_ count: Int64) -> String {
        sizes.string(fromByteCount: count)
    }

    public func date(_ date: Date) -> String {
        memo.text(for: date, style: nil) { dates.string(from: date) }
    }

    /// A date as Finder's preview writes it in `style`, with the time: in full, "Friday, October
    /// 16, 2026 at 12:50 PM"; `.long`, "October 16, 2026 at 12:50 PM"; and so on down to
    /// `.short`. A date today or yesterday is "Today at 9:41 AM" in every style.
    public func longDate(_ date: Date, style: DateFormatter.Style = .full) -> String {
        guard let formatter = longDates[style] else {
            preconditionFailure("no preview date formatter for style \(style.rawValue)")
        }
        return memo.text(for: date, style: style) { formatter.string(from: date) }
    }
}

/// The dates an `EntryCellFormatter` wrote today, by form, so a row refilled with the date it
/// showed isn't formatted again: a relative date takes about 2 µs to write, on every row on
/// screen at each refresh, and the preview writes each of its dates in four forms as its grip
/// drags. "Today" and "Yesterday" move at midnight, so the memo starts over when `now` leaves the
/// day it was filled in, and when the system's locale or time zone changes, which the formatters
/// follow.
@MainActor
final class DateTextMemo {
    /// The most texts kept. Past it the memo starts over, so scrolling a long folder doesn't grow
    /// it without end.
    static let limit = 4096

    private struct Key: Hashable {
        let date: Date
        /// The preview's form, or nil for the list's.
        let style: DateFormatter.Style?
    }

    private let calendar: Calendar
    private let now: @MainActor () -> Date
    private var texts: [Key: String] = [:]
    /// The day the texts were written in, or nil before the first.
    private var day: Range<Date>?
    private var observers: [any NSObjectProtocol] = []

    /// `calendar` says where a day starts and ends, in the formatters' time zone.
    init(calendar: Calendar, now: @escaping @MainActor () -> Date = Date.init) {
        self.calendar = calendar
        self.now = now
        // Posted on any thread; the block runs on the main queue.
        observers = [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.startOver() }
            }
        }
    }

    isolated deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// How many texts are kept.
    var count: Int { texts.count }

    /// The text of `date` in the preview's form `style`, or the list's for nil: the one kept
    /// for it today, else what `make` writes.
    func text(for date: Date, style: DateFormatter.Style?, make: () -> String) -> String {
        let now = now()
        if day?.contains(now) != true {
            startOver()
            guard let today = calendar.dateInterval(of: .day, for: now) else {
                preconditionFailure("\(calendar) has no day holding \(now)")
            }
            day = today.start..<today.end
        }
        let key = Key(date: date, style: style)
        if let text = texts[key] { return text }
        if texts.count >= Self.limit { texts.removeAll(keepingCapacity: true) }
        let text = make()
        texts[key] = text
        return text
    }

    private func startOver() {
        texts.removeAll(keepingCapacity: true)
        day = nil
    }
}
