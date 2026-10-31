import Foundation

/// Whether `number` is a Boolean. JSON's `true` and a Boolean in `UserDefaults` read back as an
/// NSNumber, as numbers do; only CFBoolean is one.
func isBoolean(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
}
