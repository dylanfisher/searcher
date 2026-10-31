import Foundation
import Testing

@testable import Interface

/// A clock the test moves, and a memo on it in UTC, so its days end at midnight UTC.
@MainActor
private final class MemoFixture {
    var now = Date(timeIntervalSinceReferenceDate: 0)
    lazy var memo: DateTextMemo = {
        var calendar = Calendar(identifier: .gregorian)
        guard let utc = TimeZone(identifier: "UTC") else { preconditionFailure("no UTC") }
        calendar.timeZone = utc
        return DateTextMemo(calendar: calendar) { [unowned self] in self.now }
    }()
    /// How many texts were made, which is also the text made: "1", "2" and so on.
    var made = 0

    func text(_ date: Date, style: DateFormatter.Style? = nil) -> String {
        memo.text(for: date, style: style) {
            made += 1
            return "\(made)"
        }
    }
}

/// A date asked for again the same day comes from the memo, and one asked for in another form
/// is made for that form.
@MainActor @Test func aDateIsMadeOncePerFormEachDay() {
    let fixture = MemoFixture()
    let date = Date(timeIntervalSinceReferenceDate: -3_600)
    #expect(fixture.text(date) == "1")
    fixture.now += 3_600
    #expect(fixture.text(date) == "1")
    #expect(fixture.text(date, style: .full) == "2")
    #expect(fixture.text(date, style: .full) == "2")
    #expect(fixture.text(date + 60) == "3")
}

/// A relative date's text changes at midnight, "Today" becoming "Yesterday", so a date written
/// one day is written again the next, and again if the clock is set back.
@MainActor @Test func aDateIsMadeAgainOnceTheDayChanges() {
    let fixture = MemoFixture()
    let date = Date(timeIntervalSinceReferenceDate: 60)
    fixture.now = Date(timeIntervalSinceReferenceDate: 86_399)
    #expect(fixture.text(date) == "1")
    fixture.now = Date(timeIntervalSinceReferenceDate: 86_400)
    #expect(fixture.text(date) == "2")
    #expect(fixture.text(date) == "2")
    fixture.now = Date(timeIntervalSinceReferenceDate: 86_399)
    #expect(fixture.text(date) == "3")
}

/// The formatters follow the system's locale and time zone, so a change to either writes every
/// date again.
@MainActor
@Test(arguments: [
    NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange,
])
func aDateIsMadeAgainOnceTheLocaleOrTimeZoneChanges(_ name: Notification.Name) {
    let fixture = MemoFixture()
    let date = Date(timeIntervalSinceReferenceDate: 60)
    #expect(fixture.text(date) == "1")
    NotificationCenter.default.post(name: name, object: nil)
    #expect(fixture.text(date) == "2")
}

/// Scrolling a long folder doesn't grow the memo without end: past its limit it starts over.
@MainActor @Test func theMemoStartsOverPastItsLimit() {
    let fixture = MemoFixture()
    for second in 0..<DateTextMemo.limit {
        _ = fixture.text(Date(timeIntervalSinceReferenceDate: Double(second)))
    }
    #expect(fixture.memo.count == DateTextMemo.limit)
    _ = fixture.text(Date(timeIntervalSinceReferenceDate: -1))
    #expect(fixture.memo.count == 1)
}

/// The list's dates, and the preview's in each form, read as the formatters write them.
@MainActor @Test func theFormatterWritesTheSameTextThroughItsMemo() throws {
    let locale = Locale(identifier: "en_US")
    let utc = try #require(TimeZone(identifier: "UTC"))
    let formatter = EntryCellFormatter(locale: locale, timeZone: utc)
    for date in [
        Date(), Date(timeIntervalSinceNow: -86_400), Date(timeIntervalSinceReferenceDate: 0),
    ] {
        let plain = DateFormatter()
        plain.locale = locale
        plain.timeZone = utc
        plain.timeStyle = .short
        plain.doesRelativeDateFormatting = true
        plain.dateStyle = .medium
        #expect(formatter.date(date) == plain.string(from: date))
        #expect(formatter.date(date) == plain.string(from: date))
        for style in EntryCellFormatter.longDateStyles {
            plain.dateStyle = style
            #expect(formatter.longDate(date, style: style) == plain.string(from: date))
            #expect(formatter.longDate(date, style: style) == plain.string(from: date))
        }
    }
}
