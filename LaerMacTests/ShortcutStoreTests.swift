import AppKit
import Carbon
import Foundation
import SwiftUI
import Testing
@testable import Laer

/// The registry behind Settings ▸ Keyboard: defaults, what a person changed, what is kept across launches, and what
/// a key they try runs into (owner, 10 Dec 2026).
@MainActor
struct ShortcutStoreTests {
    init() { MenuKeys.shared.read = { $0 } }

    private func store() -> ShortcutStore { ShortcutStore(defaults: nil) }

    @Test func everyCommandStartsOnItsDefaultAndNoTwoDefaultsClash() {
        let store = store()
        for command in ShortcutCommand.allCases {
            #expect(store.clashes(of: command).isEmpty, "\(command) clashes with \(store.clashes(of: command)) by default")
        }
        #expect(!store.hasCustomisations)
    }

    /// Owner, 10 Dec 2026: "⌘1–9 always switch file tabs; course tabs move to ⌃⌘1–4."
    @Test func numbersPickFileTabsAndTheCourseTabsMoveToControlCommand() throws {
        let store = store()
        for position in 1...8 {
            let command = try #require(ShortcutCommand.fileTab(position: position))
            #expect(store.binding(for: command) == ShortcutBinding(String(position), [.command]))
        }
        #expect(store.binding(for: .lastFileTab) == ShortcutBinding("9", [.command]))
        for position in 1...4 {
            let command = try #require(ShortcutCommand.courseTab(position: position))
            #expect(store.binding(for: command) == ShortcutBinding(String(position), [.control, .command]))
        }
        #expect(ShortcutCommand.fileTab(position: 9) == nil)
        #expect(ShortcutCommand.courseTab(position: 5) == nil)
    }

    @Test func browserStyleTabKeysAreSeparateEntries() {
        let store = store()
        #expect(store.binding(for: .previousTab) == ShortcutBinding("[", [.shift, .command]))
        #expect(store.binding(for: .nextTab) == ShortcutBinding("]", [.shift, .command]))
        #expect(store.binding(for: .previousTabAlternate) == ShortcutBinding(.tab, [.control, .shift]))
        #expect(store.binding(for: .nextTabAlternate) == ShortcutBinding(.tab, [.control]))
    }

    @Test func glyphsFollowTheOrderMacOSShows() {
        #expect(ShortcutBinding("[", [.command, .shift]).glyphs == "⇧⌘[")
        #expect(ShortcutBinding("0", [.command, .option, .control, .shift]).glyphs == "⌃⌥⇧⌘0")
        #expect(ShortcutBinding(.tab, [.control, .shift]).glyphs == "⌃⇧⇥")
        #expect(ShortcutBinding(.down, [.option, .command]).glyphs == "⌥⌘↓")
    }

    /// Back's ⌘[ is a key no Danish keyboard has on its own, and Settings and the tooltips named it while the menu said ⌘Æ.
    @Test func keysAreShownAsTheKeyboardInUseHasThem() {
        let previous = MenuKeys.shared.read
        defer { MenuKeys.shared.read = previous }
        MenuKeys.shared.read = { asked in
            switch asked.key {
            case "[": ShortcutBinding("æ", asked.modifiers)
            // A menu may need other modifiers for the same character.
            case "=": ShortcutBinding("0", asked.modifiers.union(.shift))
            default: asked
            }
        }
        #expect(store().hint("Back", .back) == "Back (⌘Æ)")
        #expect(ShortcutBinding("[", [.shift, .command]).glyphs == "⇧⌘Æ")
        #expect(ShortcutBinding("[", [.command]).spokenName == "Command Æ")
        #expect(ShortcutBinding("=", [.command]).glyphs == "⇧⌘0")
        #expect(ShortcutBinding("k", [.command]).glyphs == "⌘K")
        MenuKeys.shared.read = { $0 }
        #expect(store().hint("Back", .back) == "Back (⌘[)", "another keyboard was chosen")
    }

    /// Whatever keyboard this Mac has: pressing the key Settings names runs the menu item that has the shortcut.
    @Test func theKeyShownIsTheOneAMenuTakes() async throws {
        let previous = (read: MenuKeys.shared.read, menu: NSApp.mainMenu)
        defer {
            MenuKeys.shared.read = previous.read
            NSApp.mainMenu = previous.menu
        }
        MenuKeys.shared.read = MenuKeys.menuKey
        final class Target: NSObject {
            var ran: String?
            @objc func run(_ item: NSMenuItem) { ran = item.title }
        }
        let target = Target()
        let bar = NSMenu(), menu = NSMenu(title: "Keys")
        menu.autoenablesItems = false
        bar.addItem(NSMenuItem(title: "Keys", action: nil, keyEquivalent: ""))
        bar.items[0].submenu = menu
        for key in ["[", "]", "k"] {
            let item = NSMenuItem(title: key, action: #selector(Target.run), keyEquivalent: key)
            item.target = target
            menu.addItem(item)
        }
        NSApp.mainMenu = bar
        let codes = try keyCodes()
        for key in ["[", "]", "k"] {
            let shown = String(ShortcutBinding(key, [.command]).glyphs.dropFirst()).lowercased()
            let code = try #require(codes[shown], "no key types \(shown)")
            let press = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0, context: nil, characters: shown, charactersIgnoringModifiers: shown, isARepeat: false, keyCode: code))
            // AppKit moves a new menu bar's keys to the keyboard once its events have been handled.
            await waitUntil(timeout: .seconds(2)) {
                target.ran = nil
                _ = bar.performKeyEquivalent(with: press)
                return target.ran != nil
            }
            #expect(target.ran == key, "⌘\(shown) is shown for ⌘\(key)")
        }
    }

    /// What each key types on its own on this Mac's keyboard.
    private func keyCodes() throws -> [String: UInt16] {
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        let property = try #require(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw in
            let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            return (UInt16(0)..<51).reduce(into: [:]) { codes, code in
                var dead: UInt32 = 0, length = 0
                var typed = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &typed)
                codes[String(utf16CodeUnits: typed, count: length)] = code
            }
        }
    }

    @Test func aChoiceOverridesTheDefaultAndResetBringsItBack() {
        let store = store()
        let chosen = ShortcutBinding("j", [.command, .shift])
        store.set(chosen, for: .assignments)
        #expect(store.binding(for: .assignments) == chosen)
        #expect(store.isCustomised(.assignments))
        store.reset(.assignments)
        #expect(store.binding(for: .assignments) == ShortcutCommand.assignments.defaultBinding)
        #expect(!store.isCustomised(.assignments))
    }

    @Test func choosingTheDefaultIsNoCustomisation() {
        let store = store()
        store.set(ShortcutBinding("j", [.command]), for: .assignments)
        store.set(ShortcutCommand.assignments.defaultBinding!, for: .assignments)
        #expect(!store.isCustomised(.assignments))
        #expect(!store.hasCustomisations)
    }

    @Test func clearingLeavesNoShortcutAndResetRestoresIt() {
        let store = store()
        store.clear(.refresh)
        #expect(store.binding(for: .refresh) == nil)
        #expect(store.keyboardShortcut(for: .refresh) == nil)
        #expect(store.isCustomised(.refresh))
        store.reset(.refresh)
        #expect(store.binding(for: .refresh) == ShortcutBinding("r", [.command]))
    }

    @Test func resetAllRestoresEveryDefault() {
        let store = store()
        store.set(ShortcutBinding("j", [.command, .shift]), for: .assignments)
        store.clear(.refresh)
        store.resetAll()
        #expect(!store.hasCustomisations)
        for command in ShortcutCommand.allCases { #expect(store.binding(for: command) == command.defaultBinding) }
    }

    @Test func changesSurviveARelaunchAndResetIsRememberedToo() throws {
        let (defaults, suite) = try makeTestDefaults("LaerShortcutStore")
        defer { discardTestDefaults(defaults, suite: suite) }
        let first = ShortcutStore(defaults: defaults)
        first.set(ShortcutBinding("j", [.command, .shift]), for: .assignments)
        first.clear(.refresh)
        first.set(ShortcutBinding(.f5, []), for: .back)

        let second = ShortcutStore(defaults: defaults)
        #expect(second.binding(for: .assignments) == ShortcutBinding("j", [.command, .shift]))
        #expect(second.binding(for: .refresh) == nil)
        #expect(second.binding(for: .back) == ShortcutBinding(.f5))
        #expect(second.binding(for: .home) == ShortcutCommand.home.defaultBinding)

        second.resetAll()
        #expect(ShortcutStore(defaults: defaults).hasCustomisations == false)
        #expect(defaults.object(forKey: ShortcutStore.defaultsKey) == nil)
    }

    @Test func aSavedCommandFromAnotherVersionIsSkipped() throws {
        let (defaults, suite) = try makeTestDefaults("LaerShortcutStoreUnknown")
        defer { discardTestDefaults(defaults, suite: suite) }
        let saved = #"{"gone.command":{"key":"x","modifiers":8},"refresh":{"key":"j","modifiers":8}}"#
        defaults.set(Data(saved.utf8), forKey: ShortcutStore.defaultsKey)
        let store = ShortcutStore(defaults: defaults)
        #expect(store.binding(for: .refresh) == ShortcutBinding("j", [.command]))
        #expect(store.overrides.count == 1)
    }

    @Test(arguments: [
        #"{"refresh":{"key":"","modifiers":8}}"#,
        #"{"refresh":{"key":"nonsense","modifiers":8}}"#,
        #"{"refresh":{"key":"ab","modifiers":8}}"#,
        #"{"refresh":{"key":"\u0007","modifiers":8}}"#,
        #"{"refresh":{"key":"r"}}"#,
        #"{"refresh":{"modifiers":8}}"#,
        #"not json"#,
    ])
    func aCorruptSavedShortcutFallsBackToTheDefaultAndNeverTraps(saved: String) throws {
        let (defaults, suite) = try makeTestDefaults("LaerShortcutStoreCorrupt")
        defer { discardTestDefaults(defaults, suite: suite) }
        defaults.set(Data(saved.utf8), forKey: ShortcutStore.defaultsKey)
        let store = ShortcutStore(defaults: defaults)
        #expect(store.binding(for: .refresh) == ShortcutBinding("r", [.command]), "\(saved)")
        // Reading it for a menu must not trap either.
        _ = store.keyboardShortcut(for: .refresh)
    }

    @Test func oneBadEntryDoesNotDropTheGoodOnes() throws {
        let (defaults, suite) = try makeTestDefaults("LaerShortcutStoreMixed")
        defer { discardTestDefaults(defaults, suite: suite) }
        let saved = #"{"refresh":{"key":"","modifiers":8},"home":{"key":"j","modifiers":12},"gone.command":{"key":"x","modifiers":8}}"#
        defaults.set(Data(saved.utf8), forKey: ShortcutStore.defaultsKey)
        let store = ShortcutStore(defaults: defaults)
        #expect(store.binding(for: .home) == ShortcutBinding("j", [.command, .shift]))
        #expect(store.binding(for: .refresh) == ShortcutBinding("r", [.command]))
    }

    @Test func aBindingWithNoUsableKeyStillMakesAShortcutWithoutTrapping() {
        for key in ["", "nonsense", "ab"] {
            _ = ShortcutBinding(key, [.command]).keyboardShortcut
        }
    }

    // MARK: Conflicts

    @Test func aKeyAnotherLaerCommandHasNamesThatCommand() {
        let store = store()
        let taken = ShortcutCommand.home.defaultBinding!
        guard case .laer(let others) = store.validate(taken, for: .assignments) else {
            Issue.record("Expected a clash with Home")
            return
        }
        #expect(others == [.home])
        #expect(others.first?.qualifiedTitle() == "Go ▸ Home")
    }

    @Test func aCommandMayAlwaysTakeItsOwnKeyBack() {
        let store = store()
        #expect(store.validate(ShortcutCommand.home.defaultBinding!, for: .home) == .ok)
        // Close Tab's ⌘W is the system's Close, and the command still owns it.
        #expect(store.validate(ShortcutBinding("w", [.command]), for: .closeTab) == .ok)
    }

    @Test func systemKeysAreRefusedAndNameTheirAction() {
        let store = store()
        let quit = store.validate(ShortcutBinding("q", [.command]), for: .refresh)
        guard case .system(let system) = quit else {
            Issue.record("Expected a system key, got \(quit)")
            return
        }
        #expect(system.action.localizedCaseInsensitiveContains("quit"))
        for keys in [ShortcutBinding("c", [.command]), ShortcutBinding(.space, [.command]), ShortcutBinding(.tab, [.command]),
                     ShortcutBinding("3", [.command, .shift]), ShortcutBinding("h", [.command]),
                     ShortcutBinding("w", [.command, .shift])] {
            if case .system = store.validate(keys, for: .refresh) { continue }
            Issue.record("\(keys.glyphs) should be a system key")
        }
    }

    @Test func aKeyWithoutCommandOrControlIsRefused() {
        let store = store()
        for binding in [ShortcutBinding("k"), ShortcutBinding("k", [.shift]), ShortcutBinding("k", [.option]),
                        ShortcutBinding(.space), ShortcutBinding(.left, [.shift])] {
            #expect(store.validate(binding, for: .refresh) == .needsModifier, "\(binding.glyphs)")
        }
        // A function key stands alone.
        #expect(store.validate(ShortcutBinding(.f6), for: .refresh) == .ok)
        #expect(store.validate(ShortcutBinding("k", [.control]), for: .refresh) == .ok)
    }

    @Test func aKeyLaerKeepsForItselfIsRefused() {
        let store = store()
        guard case .fixed(let fixed) = store.validate(ShortcutBinding(.return, [.command]), for: .refresh) else {
            Issue.record("⌘↩ starts a new line in a message")
            return
        }
        #expect(fixed.id == "messages.newLine")
    }

    @Test func commandsThatNeverShareAScreenMayShareAKey() {
        let store = store()
        // Calendar's Day, Week and Month are on ⌃⌘1 to ⌃⌘3, like the course tabs on a course page.
        #expect(store.validate(ShortcutBinding("1", [.control, .command]), for: .calendarDay) == .ok)
        #expect(store.clashes(of: .calendarDay).isEmpty)
        // Something that runs everywhere does clash with a course tab.
        guard case .laer(let others) = store.validate(ShortcutBinding("1", [.control, .command]), for: .refresh) else {
            Issue.record("Expected a clash")
            return
        }
        #expect(Set(others) == [.courseTab1, .calendarDay])
    }

    @Test func replaceTakesTheKeyAndLeavesTheOtherCommandWithNone() {
        let store = store()
        let home = ShortcutCommand.home.defaultBinding!
        store.assign(home, to: .assignments, resolving: .replace)
        #expect(store.binding(for: .assignments) == home)
        #expect(store.binding(for: .home) == nil)
        #expect(store.clashes(of: .assignments).isEmpty)
    }

    @Test func swapGivesTheOtherCommandTheKeyThisOneHad() {
        let store = store()
        let home = ShortcutCommand.home.defaultBinding!
        let assignments = ShortcutCommand.assignments.defaultBinding!
        store.assign(home, to: .assignments, resolving: .swap)
        #expect(store.binding(for: .assignments) == home)
        #expect(store.binding(for: .home) == assignments)
        #expect(store.clashes(of: .home).isEmpty)
    }

    @Test func aClashKeptOnPurposeSurvivesARelaunch() throws {
        let (defaults, suite) = try makeTestDefaults("LaerShortcutClash")
        defer { discardTestDefaults(defaults, suite: suite) }
        let goToPage = try #require(ShortcutCommand.goToPage.defaultBinding)
        ShortcutStore(defaults: defaults).assign(goToPage, to: .assignments, resolving: .keepBoth)
        #expect(ShortcutStore(defaults: defaults).binding(for: .goToPage) == goToPage)
    }

    @Test func keepBothMarksBothSidesOfTheClash() {
        let store = store()
        let home = ShortcutCommand.home.defaultBinding!
        store.assign(home, to: .assignments, resolving: .keepBoth)
        #expect(store.clashes(of: .assignments) == [.home])
        #expect(store.clashes(of: .home) == [.assignments])
        store.reset(.assignments)
        #expect(store.clashes(of: .home).isEmpty)
    }

    @Test func aTooltipNamesTheCurrentShortcutAndDropsItWhenCleared() {
        let store = store()
        #expect(store.hint("Search", .search) == "Search (⌘K)")
        #expect(store.hint("Find next", .findNext, also: "↩") == "Find next (↩ or ⌘G)")
        store.clear(.search)
        #expect(store.hint("Search", .search) == "Search")
        store.set(ShortcutBinding("j", [.command, .shift]), for: .search)
        #expect(store.hint("Search", .search) == "Search (⇧⌘J)")
    }

    // MARK: VoiceOver

    @Test func everyFixedKeyIsSpokenAsWordsNotGlyphs() {
        let glyphs = Set("⌘⌃⌥⇧⎋↩⌫⌦⇞⇟↑↓←→–".map { $0 })
        for fixed in FixedShortcut.all {
            let spoken = fixed.spokenKeys
            #expect(!spoken.isEmpty, "\(fixed.id)")
            #expect(!spoken.contains { glyphs.contains($0) }, "\(fixed.id) reads \(spoken)")
        }
    }

    // MARK: Keys as the pane records them

    private func event(_ characters: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16, base: String? = nil) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: base ?? characters, isARepeat: false, keyCode: keyCode
        ))
    }

    @Test func escapeCancelsAndABareDeleteClears() throws {
        #expect(ShortcutKeyOutcome.interpret(try event("\u{1B}", [], keyCode: 53)) == .cancel)
        #expect(ShortcutKeyOutcome.interpret(try event("\u{7F}", [], keyCode: 51)) == .clear)
        // With a modifier, delete is a shortcut like any other.
        #expect(ShortcutKeyOutcome.interpret(try event("\u{7F}", [.command], keyCode: 51))
                == .record(ShortcutBinding(.delete, [.command])))
    }

    @Test func aModifierOnItsOwnRecordsNothing() throws {
        let flagsChanged = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55
        ))
        #expect(ShortcutKeyOutcome.interpret(flagsChanged) == .ignore)
    }

    // MARK: The recording flow

    @Test func recordingAFreeKeyAppliesAtOnce() {
        let editor = ShortcutEditor(store: store())
        editor.begin(.assignments)
        #expect(editor.isListening)
        editor.receive(.record(ShortcutBinding("j", [.command, .shift])))
        #expect(editor.recording == nil)
        #expect(editor.store.binding(for: .assignments) == ShortcutBinding("j", [.command, .shift]))
    }

    @Test func escapeKeepsTheOldShortcut() {
        let editor = ShortcutEditor(store: store())
        editor.begin(.assignments)
        editor.receive(.cancel)
        #expect(editor.recording == nil)
        #expect(editor.store.binding(for: .assignments) == ShortcutCommand.assignments.defaultBinding)
    }

    @Test func aRefusedKeyKeepsListeningAndSaysWhy() {
        let editor = ShortcutEditor(store: store())
        editor.begin(.assignments)
        editor.receive(.record(ShortcutBinding("k")))
        #expect(editor.isListening)
        #expect(editor.feedback == .rejected(ShortcutBinding("k"), .needsModifier))
        #expect(editor.store.binding(for: .assignments) == ShortcutCommand.assignments.defaultBinding)
        // Then a good key still lands.
        editor.receive(.record(ShortcutBinding("k", [.command, .shift])))
        #expect(editor.recording == nil)
        #expect(editor.store.binding(for: .assignments) == ShortcutBinding("k", [.command, .shift]))
    }

    @Test func aClashWaitsForAChoiceAndChangesNothingUntilThen() {
        let editor = ShortcutEditor(store: store())
        let home = ShortcutCommand.home.defaultBinding!
        editor.begin(.assignments)
        editor.receive(.record(home))
        #expect(!editor.isListening)
        #expect(editor.feedback == .choosing(home, [.home]))
        #expect(editor.store.binding(for: .assignments) == ShortcutCommand.assignments.defaultBinding)
        editor.resolve(.swap)
        #expect(editor.recording == nil)
        #expect(editor.store.binding(for: .assignments) == home)
        #expect(editor.store.binding(for: .home) == ShortcutCommand.assignments.defaultBinding)
    }

    @Test func swapIsNotOfferedToACommandWithNoShortcut() throws {
        let editor = ShortcutEditor(store: store())
        editor.store.clear(.assignments)
        editor.begin(.assignments)
        // Only a clash offers a swap at all, so take Home's shortcut.
        let home = try #require(ShortcutCommand.home.defaultBinding)
        editor.receive(.record(home))
        try #require(editor.feedback == .choosing(home, [.home]))
        #expect(!editor.canSwap)
        #expect(editor.swapObstacle == .noShortcut)
    }

    @Test func swapIsNotOfferedWhenItWouldGiveTheOtherCommandAClash() {
        let editor = ShortcutEditor(store: store())
        // Calendar's Day (⌃⌘1) takes Refresh's ⌘R. Swapping would give Refresh ⌃⌘1, which Course tab 1 has.
        editor.begin(.calendarDay)
        editor.receive(.record(ShortcutBinding("r", [.command])))
        #expect(editor.feedback == .choosing(ShortcutBinding("r", [.command]), [.refresh]))
        #expect(!editor.canSwap)
        #expect(editor.swapObstacle != nil)
    }

    @Test func swapIsNotOfferedWhenItWouldGiveTheOtherCommandAKeyMacOSOwns() {
        let editor = ShortcutEditor(store: store())
        // Close Tab holds ⌘W, which is also the system's Close. New Tab may not be handed it.
        editor.begin(.closeTab)
        editor.receive(.record(ShortcutBinding("t", [.command])))
        #expect(editor.feedback == .choosing(ShortcutBinding("t", [.command]), [.newTab]))
        #expect(!editor.canSwap)
        guard case .blocked(.newTab, _, .system)? = editor.swapObstacle else {
            Issue.record("Expected a system key as the obstacle, got \(String(describing: editor.swapObstacle))")
            return
        }
    }

    @Test func swapNeverLeavesTwoCommandsOnOneKey() {
        let store = store()
        // Even if asked for directly, a swap that would clash hands the key over like Replace and leaves no clash.
        store.assign(ShortcutBinding("r", [.command]), to: .calendarDay, resolving: .swap)
        #expect(store.binding(for: .calendarDay) == ShortcutBinding("r", [.command]))
        #expect(store.binding(for: .refresh) == nil)
        #expect(ShortcutCommand.allCases.allSatisfy { store.clashes(of: $0).isEmpty })
    }

    @Test func cancellingAClashChangesNothing() {
        let editor = ShortcutEditor(store: store())
        editor.begin(.assignments)
        editor.receive(.record(ShortcutCommand.home.defaultBinding!))
        editor.cancel()
        #expect(!editor.store.hasCustomisations)
    }

    @Test func clearAndResetWorkFromTheEditor() {
        let editor = ShortcutEditor(store: store())
        editor.begin(.refresh)
        editor.receive(.clear)
        #expect(editor.store.binding(for: .refresh) == nil)
        #expect(editor.recording == nil)
        editor.reset(.refresh)
        #expect(editor.store.binding(for: .refresh) == ShortcutBinding("r", [.command]))
        editor.store.clear(.refresh)
        editor.resetAll()
        #expect(!editor.store.hasCustomisations)
    }
}
