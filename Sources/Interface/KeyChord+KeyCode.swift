import Browser
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// A chord as a key event carries it: the virtual key code and the modifier flags. The dialog
/// hotkey matches key events against these and the dialog driver posts them
/// (docs/decisions/0142-dialog-palette.md).
struct KeyCodeChord: Equatable, Sendable {
    let keyCode: CGKeyCode
    /// Only Control, Option, Command and Shift: Caps Lock, Fn and the numeric pad flag aren't
    /// part of a chord.
    let modifiers: CGEventFlags

    /// The flags a chord is made of, in the order their keys go down when one is posted.
    static let chordFlags: [(flag: CGEventFlags, keyCode: CGKeyCode)] = [
        (.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59),
    ]

    init(keyCode: CGKeyCode, modifiers: CGEventFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.mask)
    }

    /// The chord a key event spells.
    init(event: CGEvent) {
        self.init(
            keyCode: CGKeyCode(
                truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
            modifiers: event.flags)
    }

    private static let mask = CGEventFlags(chordFlags.map(\.flag))

    /// One key going down or up, as `press` posts it.
    struct Stroke: Equatable, Sendable {
        let keyCode: CGKeyCode
        let isDown: Bool
        let flags: CGEventFlags
        /// The text the key types in place of its key code's, nil for the key's own.
        let text: String?

        init(keyCode: CGKeyCode, isDown: Bool, flags: CGEventFlags, text: String? = nil) {
            self.keyCode = keyCode
            self.isDown = isDown
            self.flags = flags
            self.text = text
        }

        /// The down and up of a key that types `character` on any layout: the event carries the
        /// character itself, so its key code, 0, picks nothing.
        static func typing(_ character: Character) -> [Stroke] {
            [true, false].map {
                Stroke(keyCode: 0, isDown: $0, flags: [], text: String(character))
            }
        }
    }

    /// The strokes that type the chord: each modifier key down, the key down and up, then the
    /// modifiers up in reverse. An Open panel answers ⌘⇧G only when ⌘ and ⇧ come as key events
    /// of their own; flags on the G alone do nothing.
    var press: [Stroke] {
        var flags: CGEventFlags = []
        var downs: [Stroke] = []
        for (flag, keyCode) in Self.chordFlags where modifiers.contains(flag) {
            flags.insert(flag)
            downs.append(Stroke(keyCode: keyCode, isDown: true, flags: flags))
        }
        var ups: [Stroke] = []
        for (flag, keyCode) in Self.chordFlags.reversed() where modifiers.contains(flag) {
            flags.remove(flag)
            ups.append(Stroke(keyCode: keyCode, isDown: false, flags: flags))
        }
        return downs + [
            Stroke(keyCode: keyCode, isDown: true, flags: modifiers),
            Stroke(keyCode: keyCode, isDown: false, flags: modifiers),
        ] + ups
    }
}

/// The key code that types a character on one keyboard layout, without Shift or with it; nil
/// when no key does.
typealias KeyLayout = (_ character: Character, _ shifted: Bool) -> CGKeyCode?

extension KeyChord {
    /// The chord as a key event carries it, or nil when no key types it. A named key has the same
    /// key code on every layout. A character takes the key that types it on `layout`, without
    /// Shift, or with Shift when the chord holds Shift; with no layout, no key types it.
    func keyCodeChord(layout: KeyLayout?) -> KeyCodeChord? {
        let code: CGKeyCode?
        switch key {
        case .character(let character):
            code =
                layout.flatMap { typing in
                    typing(character, false)
                        ?? (modifiers.contains(.shift) ? typing(character, true) : nil)
                }
        case .function(let number): code = Self.functionKeyCodes[number]
        default: code = Self.namedKeyCodes[key]
        }
        guard let code else { return nil }
        var flags: CGEventFlags = []
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        return KeyCodeChord(keyCode: code, modifiers: flags)
    }

    /// The chord on the layout macOS matches Command shortcuts on now (`commandLayout`), so a
    /// chord is the key the app's own menus match for it.
    @MainActor func keyCodeChordOnCurrentLayout() -> KeyCodeChord? {
        let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        let source = Self.commandLayout(
            current: current,
            currentIsASCIICapable: current.map(Self.isASCIICapable) ?? false,
            asciiCapable: {
                TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
            })
        return keyCodeChord(layout: source.flatMap(Self.keyLayout))
    }

    /// The layout macOS matches Command shortcuts on: the current one when it types ASCII, and
    /// otherwise, as under Russian or Greek, the current ASCII-capable one alone.
    static func commandLayout<Layout>(
        current: Layout?, currentIsASCIICapable: Bool, asciiCapable: () -> Layout?
    ) -> Layout? {
        currentIsASCIICapable ? current : asciiCapable()
    }

    @MainActor private static func isASCIICapable(_ source: TISInputSource) -> Bool {
        guard
            let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)
        else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(property).takeUnretainedValue())
    }

    /// The keys of `source`'s layout, read once into a table; nil for an input source with no
    /// key layout.
    @MainActor private static func keyLayout(_ source: TISInputSource) -> KeyLayout? {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        // UCKeyTranslate takes the modifiers shifted right by 8, as EventRecord's were.
        let shift = UInt32(shiftKey >> 8) & 0xFF
        var unshifted: [Character: CGKeyCode] = [:]
        var shifted: [Character: CGKeyCode] = [:]
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self)
            else { return }
            for code in CGKeyCode(0)..<128 {
                if let typed = character(layout, code, modifiers: 0, keyboardType: keyboardType) {
                    unshifted[typed] = unshifted[typed] ?? code
                }
                if let typed = character(layout, code, modifiers: shift, keyboardType: keyboardType)
                {
                    shifted[typed] = shifted[typed] ?? code
                }
            }
        }
        return { character, isShifted in (isShifted ? shifted : unshifted)[character] }
    }

    /// The one character key `code` types on `layout` with `modifiers` held, ignoring dead keys.
    private static func character(
        _ layout: UnsafePointer<UCKeyboardLayout>, _ code: CGKeyCode, modifiers: UInt32,
        keyboardType: UInt32
    ) -> Character? {
        var deadKeyState: UInt32 = 0
        var units = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = UCKeyTranslate(
            layout, code, UInt16(kUCKeyActionDown), modifiers, keyboardType,
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, units.count, &length, &units)
        guard status == noErr, length > 0 else { return nil }
        let typed = String(utf16CodeUnits: units, count: length)
        return typed.count == 1 ? typed.first : nil
    }

    /// The virtual key codes of the keys that aren't characters, the same on every layout.
    private static let namedKeyCodes: [Key: CGKeyCode] = [
        .return: 36, .tab: 48, .space: 49, .delete: 51, .escape: 53, .home: 115, .pageUp: 116,
        .end: 119, .pageDown: 121, .left: 123, .right: 124, .down: 125, .up: 126,
    ]

    /// The F-keys a Mac keyboard has codes for. F21 and up have none: no key types them.
    private static let functionKeyCodes: [Int: CGKeyCode] = [
        1: 122, 2: 120, 3: 99, 4: 118, 5: 96, 6: 97, 7: 98, 8: 100, 9: 101, 10: 109, 11: 103,
        12: 111, 13: 105, 14: 107, 15: 113, 16: 106, 17: 64, 18: 79, 19: 80, 20: 90,
    ]
}
