import Base
import Testing

@Test func componentsJoinIntoAPathFromTheRoot() {
    #expect(absolutePath(from: ["Users", "me", "Ünïcødé 📁"]) == "/Users/me/Ünïcødé 📁")
}

@Test func noComponentsAreTheRoot() {
    #expect(absolutePath(from: []) == "/")
}

@Test func aPathsComponentsJoinBackIntoIt() {
    #expect(absolutePath(from: pathComponents("/Users//me/")) == "/Users/me")
    #expect(absolutePath(from: pathComponents("/Users/me").prefix(1)) == "/Users")
}
