import Foundation

extension Date {
    /// The date `time` is, built the way Foundation builds it from a `timespec`, so it compares
    /// equal to `FileManager`'s modification date rather than differing in the last bit.
    public init(_ time: timespec) {
        self.init(
            timeIntervalSinceReferenceDate: Double(time.tv_sec)
                - Date.timeIntervalBetween1970AndReferenceDate + 1e-9 * Double(time.tv_nsec))
    }
}
