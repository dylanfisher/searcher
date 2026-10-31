import Base
import Darwin
import Foundation
import TestSupport
import Testing

@Test func aTimespecsDateIsTheOneFileManagerReads() throws {
    let folder = try TemporaryFolder("DateTimespecTests")
    let file = folder.url.appending(path: "file")
    try Data().write(to: file)
    let time = timespec(tv_sec: 1_600_000_000, tv_nsec: 123_456_789)
    var times = [time, time]
    #expect(utimensat(AT_FDCWD, file.path, &times, 0) == 0)

    let read = try file.resourceValues(forKeys: [.contentModificationDateKey])
    #expect(Date(time) == read.contentModificationDate)
}

@Test func aTimespecsDateKeepsItsNanoseconds() {
    let date = Date(timespec(tv_sec: 1_600_000_000, tv_nsec: 500_000_000))
    #expect(date.timeIntervalSince1970 == 1_600_000_000.5)
}
