import Base
import Testing

@Test func aPathFromTheRootIsAbsolute() {
    #expect(isAbsolutePath("/Users/me"))
    #expect(isAbsolutePath("/"))
    #expect(isAbsolutePath("//Users/me/"))
    #expect(isAbsolutePath("/Users/me/Ünïcødé 📁"))
}

@Test func aPathNotFromTheRootIsNotAbsolute() {
    #expect(!isAbsolutePath(""))
    #expect(!isAbsolutePath("Users/me"))
    #expect(!isAbsolutePath("~/Documents"))
    #expect(!isAbsolutePath(" /Users"))
}
