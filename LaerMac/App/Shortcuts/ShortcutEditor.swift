import AppKit
import Foundation
import Observation

/// What a key press means while a shortcut is being recorded.
enum ShortcutKeyOutcome: Equatable {
    /// Esc: stop recording and keep what the command had.
    case cancel
    /// Delete on its own: leave the command with no shortcut.
    case clear
    case record(ShortcutBinding)
    /// A key with no shortcut in it, such as a modifier alone.
    case ignore

    static func interpret(_ event: NSEvent) -> ShortcutKeyOutcome {
        guard event.type == .keyDown else { return .ignore }
        let modifiers = ShortcutBinding.Modifiers(event.modifierFlags)
        if event.keyCode == 53, modifiers.isEmpty { return .cancel }
        if modifiers.isEmpty, event.keyCode == 51 || event.keyCode == 117 { return .clear }
        if let binding = ShortcutBinding(event: event) { return .record(binding) }
        return .ignore
    }
}

/// The recording flow of Settings ▸ Keyboard, apart from the screen: which command is listening, what the last key
/// ran into, and what the person chose to do about a clash.
@MainActor @Observable
final class ShortcutEditor {
    /// What the listening row says about the key just pressed.
    enum Feedback: Equatable {
        /// The key cannot be used. The row keeps listening.
        case rejected(ShortcutBinding, ShortcutStore.Validation)
        /// The key is in use by other Laer commands, and the person decides.
        case choosing(ShortcutBinding, [ShortcutCommand])
    }

    let store: ShortcutStore
    private(set) var recording: ShortcutCommand?
    private(set) var feedback: Feedback?

    init(store: ShortcutStore) { self.store = store }

    /// The row is waiting for a key, as opposed to waiting for a choice about a clash.
    var isListening: Bool {
        guard recording != nil else { return false }
        if case .choosing = feedback { return false }
        return true
    }

    func begin(_ command: ShortcutCommand) {
        recording = command
        feedback = nil
    }

    func cancel() {
        recording = nil
        feedback = nil
    }

    func clear(_ command: ShortcutCommand) {
        store.clear(command)
        if recording == command { cancel() }
    }

    func reset(_ command: ShortcutCommand) {
        store.reset(command)
        if recording == command { cancel() }
    }

    func resetAll() {
        store.resetAll()
        cancel()
    }

    /// A key press while a row is recording.
    func receive(_ outcome: ShortcutKeyOutcome) {
        guard let command = recording else { return }
        switch outcome {
        case .cancel: cancel()
        case .clear: clear(command)
        case .ignore: break
        case .record(let binding): receive(binding, for: command)
        }
    }

    private func receive(_ binding: ShortcutBinding, for command: ShortcutCommand) {
        switch store.validate(binding, for: command) {
        case .ok:
            store.assign(binding, to: command)
            cancel()
        case .laer(let others):
            // Choosing happens with the key the person pressed, so the row stops listening.
            feedback = .choosing(binding, others)
        case let validation:
            feedback = .rejected(binding, validation)
        }
    }

    /// The person's answer to "already used by ...".
    func resolve(_ resolution: ShortcutStore.Resolution) {
        guard let command = recording, case .choosing(let binding, _) = feedback else { return }
        store.assign(binding, to: command, resolving: resolution)
        cancel()
    }

    /// Why Swap is not on offer for the key just pressed, or nil when it is.
    var swapObstacle: ShortcutStore.SwapObstacle? {
        guard let command = recording, case .choosing(let binding, _) = feedback else { return .noShortcut }
        return store.swapObstacle(for: command, taking: binding)
    }

    /// Swap hands the command's own shortcut to the other command, so it needs one to hand over and the other
    /// command must be allowed to hold it.
    var canSwap: Bool { swapObstacle == nil }
}
