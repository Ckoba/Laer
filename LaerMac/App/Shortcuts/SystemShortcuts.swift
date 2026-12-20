import Foundation

/// A shortcut macOS, or the app menu every Mac app has, already uses. Laer never takes one over, so a person
/// cannot give it to a Laer command, and the pane says which action owns it.
struct SystemShortcut: Hashable, Sendable {
    let binding: ShortcutBinding
    let action: String

    static let all: [SystemShortcut] = {
        typealias B = ShortcutBinding
        func entry(_ binding: B, _ action: String) -> SystemShortcut { SystemShortcut(binding: binding, action: action) }
        return [
            // The app menu and the standard Window and Edit commands.
            entry(B("q", [.command]), String(localized: "Quit Laer")),
            entry(B("h", [.command]), String(localized: "Hide Laer")),
            entry(B("h", [.option, .command]), String(localized: "Hide Others")),
            entry(B("m", [.command]), String(localized: "Minimize")),
            entry(B(",", [.command]), String(localized: "Settings")),
            entry(B("w", [.command]), String(localized: "Close Window")),
            entry(B("w", [.command, .shift]), String(localized: "Close Window")),
            entry(B("c", [.command]), String(localized: "Copy")),
            entry(B("x", [.command]), String(localized: "Cut")),
            entry(B("v", [.command]), String(localized: "Paste")),
            entry(B("a", [.command]), String(localized: "Select All")),
            entry(B("z", [.command]), String(localized: "Undo")),
            entry(B("z", [.command, .shift]), String(localized: "Redo")),
            entry(B("f", [.control, .command]), String(localized: "Enter Full Screen")),
            entry(B("`", [.command]), String(localized: "Switch between windows")),
            entry(B("`", [.command, .shift]), String(localized: "Switch between windows")),
            // macOS itself, before any app sees the key.
            entry(B(.tab, [.command]), String(localized: "Switch apps")),
            entry(B(.tab, [.command, .shift]), String(localized: "Switch apps")),
            entry(B(.space, [.command]), String(localized: "Spotlight")),
            entry(B(.space, [.command, .option]), String(localized: "Spotlight in Finder")),
            entry(B(.space, [.control, .command]), String(localized: "Emoji and Symbols")),
            entry(B("q", [.control, .command]), String(localized: "Lock Screen")),
            entry(B("q", [.shift, .command]), String(localized: "Log Out")),
            entry(B("3", [.shift, .command]), String(localized: "Take a screenshot")),
            entry(B("4", [.shift, .command]), String(localized: "Take a screenshot")),
            entry(B("5", [.shift, .command]), String(localized: "Take a screenshot")),
            entry(B(.up, [.control]), String(localized: "Mission Control")),
            entry(B(.down, [.control]), String(localized: "Application windows")),
            entry(B(.left, [.control]), String(localized: "Move to the left Space")),
            entry(B(.right, [.control]), String(localized: "Move to the right Space")),
        ]
    }()

    static func owner(of binding: ShortcutBinding) -> SystemShortcut? {
        all.first { $0.binding == binding }
    }
}
