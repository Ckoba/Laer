import Foundation
import Observation
import SwiftUI

/// The one place a command's shortcut is decided: its default, or what the person set in Settings ▸ Keyboard.
/// Menus and in-app shortcuts ask it, so a change applies at once, and it keeps the changes in `UserDefaults`.
@MainActor @Observable
final class ShortcutStore {
    static let defaultsKey = "LaerKeyboardShortcuts"
    static let yieldedKey = "keyboardShortcutsYieldedReaderKeys"

    /// What is wrong with a shortcut a person is trying, or `ok`.
    enum Validation: Equatable {
        case ok
        /// A letter, number or symbol alone, or with only ⇧ or ⌥, would type instead of act.
        case needsModifier
        /// macOS or the app menu uses it. Laer never takes it.
        case system(SystemShortcut)
        /// A fixed Laer key uses it.
        case fixed(FixedShortcut)
        /// Other Laer commands use it, where both can run.
        case laer([ShortcutCommand])
    }

    /// What to do with the other command when the shortcut is already in use.
    enum Resolution {
        /// The other command loses the shortcut.
        case replace
        /// The other command takes the shortcut this one had.
        case swap
        /// Both keep it, and both rows say so.
        case keepBoth
    }

    /// Why a swap cannot be offered: the other command could not hold the shortcut it would be handed.
    enum SwapObstacle: Equatable {
        /// The command has no shortcut to hand over.
        case noShortcut
        /// More than one command has the key, and they cannot all take the one shortcut.
        case several([ShortcutCommand])
        /// `command` could not hold `binding`, for the reason `validation` gives.
        case blocked(command: ShortcutCommand, binding: ShortcutBinding, validation: Validation)
    }

    /// A change from the default: another shortcut, or none.
    enum Override: Equatable {
        case binding(ShortcutBinding)
        case cleared

        var binding: ShortcutBinding? {
            if case .binding(let binding) = self { binding } else { nil }
        }
    }

    private(set) var overrides: [ShortcutCommand: Override] = [:]
    @ObservationIgnored private let defaults: UserDefaults?

    /// `nil` keeps the changes in memory only, for tests and previews.
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        overrides = Self.load(from: defaults)
        yieldNewDefaults()
    }

    /// Commands added after the pane shipped: a shortcut the person had already given to something else stays theirs.
    /// Once only, so a clash chosen later with Keep Both is left alone.
    private func yieldNewDefaults() {
        guard let defaults, !defaults.bool(forKey: Self.yieldedKey) else { return }
        defaults.set(true, forKey: Self.yieldedKey)
        for command in [ShortcutCommand.reopenClosedTab, .zoomIn, .zoomOut, .goToPage] where overrides[command] == nil {
            guard let binding = command.defaultBinding, overrides.values.contains(.binding(binding)) else { continue }
            overrides[command] = .cleared
            save()
        }
    }

    // MARK: Reading

    func binding(for command: ShortcutCommand) -> ShortcutBinding? {
        if let override = overrides[command] { return override.binding }
        return command.defaultBinding
    }

    /// What `.keyboardShortcut(_:)` takes: the shortcut, or none.
    func keyboardShortcut(for command: ShortcutCommand) -> KeyboardShortcut? {
        binding(for: command)?.keyboardShortcut
    }

    /// A tooltip: the title, and the shortcut in brackets when the command has one, "Search (⌘K)".
    func hint(_ title: String, _ command: ShortcutCommand, also extra: String? = nil) -> String {
        let keys = [extra, binding(for: command)?.glyphs].compactMap { $0 }.joined(separator: " or ")
        return keys.isEmpty ? title : "\(title) (\(keys))"
    }

    func isCustomised(_ command: ShortcutCommand) -> Bool { overrides[command] != nil }

    var hasCustomisations: Bool { !overrides.isEmpty }

    // MARK: Changing

    func set(_ binding: ShortcutBinding, for command: ShortcutCommand) {
        store(binding, for: command)
        save()
    }

    /// Leaves the command with no shortcut.
    func clear(_ command: ShortcutCommand) {
        store(nil, for: command)
        save()
    }

    func reset(_ command: ShortcutCommand) {
        overrides[command] = nil
        save()
    }

    func resetAll() {
        overrides = [:]
        save()
    }

    /// Gives `command` the shortcut, settling any command that already has it as asked.
    func assign(_ binding: ShortcutBinding, to command: ShortcutCommand, resolving resolution: Resolution = .keepBoth) {
        let others = commands(using: binding, besides: command)
        let previous = self.binding(for: command)
        switch resolution {
        case .keepBoth: break
        case .swap where swapObstacle(for: command, taking: binding) == nil:
            for other in others { store(previous, for: other) }
        case .replace, .swap:
            // In a refused swap the other command may not hold what it would be handed, so it only loses the key.
            for other in others { store(nil, for: other) }
        }
        store(binding, for: command)
        save()
    }

    // MARK: Checking

    func validate(_ binding: ShortcutBinding, for command: ShortcutCommand) -> Validation {
        // A command may always have its own default back, even where it is a system key (Close Tab on ⌘W).
        let isOwnDefault = binding == command.defaultBinding
        if !isOwnDefault {
            let named = binding.named
            let hasModifier = !binding.modifiers.isDisjoint(with: [.command, .control])
            if !hasModifier, named?.isFunctionKey != true { return .needsModifier }
            if let system = SystemShortcut.owner(of: binding) { return .system(system) }
            if let fixed = FixedShortcut.all.first(where: { $0.reserved == binding }) { return .fixed(fixed) }
        }
        let others = commands(using: binding, besides: command)
        return others.isEmpty ? .ok : .laer(others)
    }

    /// What stops `command` from handing its shortcut to the command that has `binding`, or nil when a swap is fine.
    /// The other command must be allowed the shortcut it would get, as if it had recorded it itself.
    func swapObstacle(for command: ShortcutCommand, taking binding: ShortcutBinding) -> SwapObstacle? {
        guard let previous = self.binding(for: command) else { return .noShortcut }
        let others = commands(using: binding, besides: command)
        guard others.count <= 1 else { return .several(others) }
        guard let other = others.first else { return nil }
        switch validate(previous, for: other) {
        case .ok:
            return nil
        case .laer(let clashing):
            // `command` gives the shortcut up in the swap, so it is not a clash.
            let remaining = clashing.filter { $0 != command }
            return remaining.isEmpty ? nil : .blocked(command: other, binding: previous, validation: .laer(remaining))
        case let validation:
            return .blocked(command: other, binding: previous, validation: validation)
        }
    }

    /// The other commands that have `binding` now and can run where `command` can. On the keyboard in use two that are
    /// stored apart may be one key: Back's ⌘[ is ⌘Æ on a Danish one.
    func commands(using binding: ShortcutBinding, besides command: ShortcutCommand) -> [ShortcutCommand] {
        let pressed = MenuKeys.shared.shown(binding)
        return ShortcutCommand.allCases.filter { other in
            guard other != command, let taken = self.binding(for: other), Self.overlap(command, other) else { return false }
            return taken == binding || MenuKeys.shared.shown(taken) == pressed
        }
    }

    /// The commands that share `command`'s shortcut now, which only happens after "Keep Both".
    func clashes(of command: ShortcutCommand) -> [ShortcutCommand] {
        guard let binding = binding(for: command) else { return [] }
        return commands(using: binding, besides: command)
    }

    static func overlap(_ first: ShortcutCommand, _ second: ShortcutCommand) -> Bool {
        let a = first.contexts, b = second.contexts
        return a.contains(.anywhere) || b.contains(.anywhere) || !a.isDisjoint(with: b)
    }

    // MARK: Saving

    private func store(_ binding: ShortcutBinding?, for command: ShortcutCommand) {
        // A choice that equals the default is no choice, so Reset has nothing to show for it.
        if binding == command.defaultBinding {
            overrides[command] = nil
        } else {
            overrides[command] = binding.map(Override.binding) ?? .cleared
        }
    }

    private struct Stored: Codable {
        var key: String?
        var modifiers: Int?
    }

    private func save() {
        guard let defaults else { return }
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        let stored = overrides.reduce(into: [String: Stored]()) { result, entry in
            let binding = entry.value.binding
            result[entry.key.rawValue] = Stored(key: binding?.key, modifiers: binding?.modifiers.rawValue)
        }
        defaults.set(try? JSONEncoder().encode(stored), forKey: Self.defaultsKey)
    }

    private static func load(from defaults: UserDefaults?) -> [ShortcutCommand: Override] {
        guard let data = defaults?.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode([String: Stored].self, from: data) else { return [:] }
        var result: [ShortcutCommand: Override] = [:]
        for (id, entry) in stored {
            // A command a later version dropped, or one an earlier version never had, is skipped.
            guard let command = ShortcutCommand(rawValue: id) else { continue }
            switch (entry.key, entry.modifiers) {
            case (nil, nil):
                result[command] = .cleared
            case (let key?, let modifiers?):
                // A damaged key (empty, or a name no key has) is skipped, and the command keeps its default.
                let binding = ShortcutBinding(key, .init(rawValue: modifiers))
                if binding.isValid { result[command] = .binding(binding) }
            default:
                break
            }
        }
        return result
    }
}

extension View {
    /// The shortcut `command` has now, from `store`, or none.
    func shortcut(_ command: ShortcutCommand, in store: ShortcutStore) -> some View {
        keyboardShortcut(store.keyboardShortcut(for: command))
    }

    /// The shortcut `command` has now, for a control inside the window.
    func shortcut(_ command: ShortcutCommand) -> some View { modifier(CommandShortcut(command: command)) }
}

private struct CommandShortcut: ViewModifier {
    @Environment(AppModel.self) private var model
    let command: ShortcutCommand

    func body(content: Content) -> some View {
        content.shortcut(command, in: model.shortcuts)
    }
}
