import AppKit
import Testing

@testable import Interface

@MainActor
@Test(arguments: [
    (NSAppearance.Name.aqua, false),
    (.darkAqua, true),
    (.vibrantLight, false),
    (.vibrantDark, true),
    (.accessibilityHighContrastAqua, false),
    (.accessibilityHighContrastDarkAqua, true),
])
func anAppearanceIsDarkWhenItsClosestMatchIsDarkAqua(name: NSAppearance.Name, isDark: Bool) throws {
    let appearance = try #require(NSAppearance(named: name))
    #expect(appearance.isDark == isDark)
}
