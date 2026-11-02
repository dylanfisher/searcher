import AppKit
import Browser
import CoreGraphics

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

extension KeyChord {
    /// The chord as a key event carries it, or nil when no key types it. A named key has the same
    /// key code on every layout; a character is looked up with `keyCode(typing:shifted:)`, which
    /// gives the key that types it without Shift, or with Shift when the chord holds Shift.
    func keyCodeChord(keyCode typing: (Character, _ shifted: Bool) -> CGKeyCode?) -> KeyCodeChord? {
        let code: CGKeyCode?
        switch key {
        case .character(let character):
            code =
                typing(character, false)
                ?? (modifiers.contains(.shift) ? typing(character, true) : nil)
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

    /// The chord on the keyboard layout in use now, so a chord matches the key the app's own
    /// menus match for it (`candidates(for:)` reads characters from the layout too).
    @MainActor func keyCodeChordOnCurrentLayout() -> KeyCodeChord? {
        keyCodeChord { character, shifted in
            (0..<128).lazy.map(CGKeyCode.init).first { code in
                Self.character(typedBy: code, shifted: shifted) == character
            }
        }
    }

    /// The character key `code` types on the current layout.
    @MainActor private static func character(typedBy code: CGKeyCode, shifted: Bool) -> Character? {
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: code),
            let typed = event.characters(byApplyingModifiers: shifted ? .shift : []),
            typed.count == 1
        else { return nil }
        return typed.first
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
