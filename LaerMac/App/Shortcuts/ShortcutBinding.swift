import AppKit
import SwiftUI

/// One key with its modifiers, as a person records it and as a menu or button takes it.
///
/// `key` is a single lowercase character as the key produces it with no modifier held ("a", "1", "["), or the name
/// of a key that has no character (`Named`). Shift is a modifier like any other, so ⇧⌘[ is "[" with shift and
/// command.
struct ShortcutBinding: Hashable, Codable, Sendable {
    struct Modifiers: OptionSet, Hashable, Codable, Sendable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)

        init(rawValue: Int) { self.rawValue = rawValue & 0b1111 }

        init(_ flags: NSEvent.ModifierFlags) {
            var result: Modifiers = []
            if flags.contains(.control) { result.insert(.control) }
            if flags.contains(.option) { result.insert(.option) }
            if flags.contains(.shift) { result.insert(.shift) }
            if flags.contains(.command) { result.insert(.command) }
            self = result
        }

        var eventModifiers: EventModifiers {
            var result: EventModifiers = []
            if contains(.control) { result.insert(.control) }
            if contains(.option) { result.insert(.option) }
            if contains(.shift) { result.insert(.shift) }
            if contains(.command) { result.insert(.command) }
            return result
        }
    }

    /// Keys with no printable character, named for storage.
    enum Named: String, CaseIterable, Sendable {
        case up, down, left, right
        case `return`, tab, space, delete, forwardDelete
        case home, end, pageUp, pageDown
        case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

        var isFunctionKey: Bool { rawValue.hasPrefix("f") && rawValue.count > 1 && rawValue.dropFirst().allSatisfy(\.isNumber) }

        /// The glyph a menu shows for it.
        var glyph: String {
            switch self {
            case .up: "↑"
            case .down: "↓"
            case .left: "←"
            case .right: "→"
            case .return: "↩"
            case .tab: "⇥"
            case .space: "Space"
            case .delete: "⌫"
            case .forwardDelete: "⌦"
            case .home: "↖"
            case .end: "↘"
            case .pageUp: "⇞"
            case .pageDown: "⇟"
            default: rawValue.uppercased()
            }
        }

        var keyEquivalent: KeyEquivalent {
            switch self {
            case .up: return .upArrow
            case .down: return .downArrow
            case .left: return .leftArrow
            case .right: return .rightArrow
            case .return: return .return
            case .tab: return .tab
            case .space: return .space
            case .delete: return .delete
            case .forwardDelete: return .deleteForward
            case .home: return .home
            case .end: return .end
            case .pageUp: return .pageUp
            case .pageDown: return .pageDown
            default:
                // AppKit's private-use function key characters, F1 = U+F704.
                let number = Int(rawValue.dropFirst()) ?? 1
                return KeyEquivalent(Character(UnicodeScalar(0xF704 + number - 1) ?? "\u{F704}"))
            }
        }

        /// The named key a hardware key code is, or nil for one with a character.
        init?(keyCode: UInt16) {
            switch keyCode {
            case 126: self = .up
            case 125: self = .down
            case 123: self = .left
            case 124: self = .right
            case 36, 76: self = .return
            case 48: self = .tab
            case 49: self = .space
            case 51: self = .delete
            case 117: self = .forwardDelete
            case 115: self = .home
            case 119: self = .end
            case 116: self = .pageUp
            case 121: self = .pageDown
            case 122: self = .f1
            case 120: self = .f2
            case 99: self = .f3
            case 118: self = .f4
            case 96: self = .f5
            case 97: self = .f6
            case 98: self = .f7
            case 100: self = .f8
            case 101: self = .f9
            case 109: self = .f10
            case 103: self = .f11
            case 111: self = .f12
            default: return nil
            }
        }
    }

    var key: String
    var modifiers: Modifiers

    init(_ key: String, _ modifiers: Modifiers = []) {
        self.key = key.count == 1 ? key.lowercased() : key
        self.modifiers = modifiers
    }

    /// Whether the key is one a menu or button can take: a named key, or a single printable character. Anything else
    /// (an empty or unknown name from a damaged preference) is not a shortcut.
    var isValid: Bool {
        if named != nil { return true }
        guard key.count == 1, let scalar = key.unicodeScalars.first else { return false }
        return !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
    }

    init(_ named: Named, _ modifiers: Modifiers = []) {
        self.init(named.rawValue, modifiers)
    }

    /// The binding an `NSEvent` key press stands for, or nil for a modifier on its own or Escape.
    init?(event: NSEvent) {
        guard event.type == .keyDown, event.keyCode != 53 else { return nil }
        let modifiers = Modifiers(event.modifierFlags)
        if let named = Named(keyCode: event.keyCode) {
            self.init(named, modifiers)
            return
        }
        // The character with no modifier applied, so ⇧⌘[ records "[" and not "{", and ⌥ keeps its letter.
        guard let base = event.characters(byApplyingModifiers: [])?.lowercased(),
              base.count == 1 else { return nil }
        self.init(base, modifiers)
        guard isValid else { return nil }
    }

    var named: Named? { key.count > 1 ? Named(rawValue: key) : nil }

    /// The key a menu or button takes, or nil when the key is not one it can take.
    var keyEquivalent: KeyEquivalent? {
        if let named { return named.keyEquivalent }
        guard isValid, let character = key.first else { return nil }
        return KeyEquivalent(character)
    }

    /// What `.keyboardShortcut(_:)` takes, or nil when the key is not one it can take. A symbol key held with ⇧ is
    /// the key with ⇧ among the modifiers ("]" with ⇧⌘): checked live, AppKit matches a real ⇧⌘, press that way and
    /// does not match the shifted symbol (";") with ⌘ alone.
    var keyboardShortcut: KeyboardShortcut? {
        keyEquivalent.map { KeyboardShortcut($0, modifiers: modifiers.eventModifiers) }
    }

    /// The glyph for the key itself, "K", "[", "↑", "F5".
    var keyGlyph: String {
        if let named { return named.glyph }
        return key.uppercased()
    }

    /// The modifier glyphs in the order macOS shows them: ⌃⌥⇧⌘.
    var modifierGlyphs: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text
    }

    /// "⇧⌘[" as a menu shows it on the keyboard in use: "⇧⌘Æ" on a Danish one.
    @MainActor var glyphs: String {
        let shown = MenuKeys.shared.shown(self)
        return shown.modifierGlyphs + shown.keyGlyph
    }

    /// Spoken by VoiceOver: "Control Command 1", with the key the menu shows.
    @MainActor var spokenName: String { MenuKeys.shared.shown(self).ownSpokenName }

    private var ownSpokenName: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append(String(localized: "Control")) }
        if modifiers.contains(.option) { parts.append(String(localized: "Option")) }
        if modifiers.contains(.shift) { parts.append(String(localized: "Shift")) }
        if modifiers.contains(.command) { parts.append(String(localized: "Command")) }
        parts.append(spokenKey)
        return parts.joined(separator: " ")
    }

    private var spokenKey: String {
        guard let named else { return key.uppercased() }
        switch named {
        case .up: return String(localized: "Up Arrow")
        case .down: return String(localized: "Down Arrow")
        case .left: return String(localized: "Left Arrow")
        case .right: return String(localized: "Right Arrow")
        case .return: return String(localized: "Return")
        case .tab: return String(localized: "Tab")
        case .space: return String(localized: "Space")
        case .delete: return String(localized: "Delete")
        case .forwardDelete: return String(localized: "Forward Delete")
        case .home: return String(localized: "Home")
        case .end: return String(localized: "End")
        case .pageUp: return String(localized: "Page Up")
        case .pageDown: return String(localized: "Page Down")
        default: return named.rawValue.uppercased()
        }
    }
}
