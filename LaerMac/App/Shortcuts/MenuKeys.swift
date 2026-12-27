import AppKit
import ApplicationServices
import Observation

/// Which keys the menus show for a shortcut on the keyboard in use. macOS moves a shortcut whose key the keyboard does not
/// have to one it does (⌘[ is ⌘Æ on a Danish one), and Settings and the tooltips name the same key.
@MainActor @Observable
final class MenuKeys {
    static let shared = MenuKeys()

    /// Asks macOS. Specs put an answer of their own here.
    @ObservationIgnored var read: @MainActor (ShortcutBinding) -> ShortcutBinding? = MenuKeys.menuKey {
        didSet { keyboardChanged() }
    }
    @ObservationIgnored private var answers: [ShortcutBinding: ShortcutBinding] = [:]
    /// Read with every answer, so what shows one is drawn again for another keyboard.
    private var keyboard = 0
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
        ) { _ in
            // After AppKit has moved its own menus to the new keyboard.
            Task { @MainActor in MenuKeys.shared.keyboardChanged() }
        }
    }

    private func keyboardChanged() {
        answers = [:]
        keyboard += 1
    }

    func shown(_ binding: ShortcutBinding) -> ShortcutBinding {
        _ = keyboard
        // Arrows, Tab and the like are the same on every keyboard.
        guard binding.named == nil, binding.isValid else { return binding }
        if let answer = answers[binding] { return answer }
        let answer = read(binding) ?? binding
        answers[binding] = answer
        return answer
    }

    /// What a menu item with the shortcut tells VoiceOver it shows; nil when it does not say.
    static func menuKey(_ binding: ShortcutBinding) -> ShortcutBinding? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: binding.key)
        item.keyEquivalentModifierMask = binding.modifiers.menuFlags
        menu.addItem(item)
        let ask = NSSelectorFromString("accessibilityAttributeValue:")
        guard item.responds(to: ask) else { return nil }
        func value(_ name: String) -> Any? { item.perform(ask, with: name)?.takeUnretainedValue() }
        // A menu adapts its keys while it answers the first time, so only the second answer has them.
        _ = value(kAXMenuItemCmdCharAttribute)
        guard let key = value(kAXMenuItemCmdCharAttribute) as? String, key.count == 1,
              let held = value(kAXMenuItemCmdModifiersAttribute) as? Int else { return nil }
        var modifiers: ShortcutBinding.Modifiers = held & 8 == 0 ? .command : []
        if held & 1 != 0 { modifiers.insert(.shift) }
        if held & 2 != 0 { modifiers.insert(.option) }
        if held & 4 != 0 { modifiers.insert(.control) }
        let shown = ShortcutBinding(key, modifiers)
        return shown.isValid ? shown : nil
    }
}

private extension ShortcutBinding.Modifiers {
    var menuFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }
}
