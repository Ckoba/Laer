import AppKit
import SwiftUI
import Testing
@testable import Laer

/// ⌘1 to ⌘9 pick the open file's tabs, with the reader split, maximised or in focus mode, and the course tabs moved
/// to ⌃⌘1 to ⌃⌘4 (owner, 10 Dec 2026: "⌘1–9 always switch file tabs; course tabs move to ⌃⌘1–4"). ⇧⌘[ and ⇧⌘] move
/// along the tabs like a browser's, and wrap.
@MainActor
struct FileTabShortcutTests {
    private func openTabs(_ model: AppModel, _ count: Int) {
        for number in 1...count {
            model.viewerItem = ViewerItem(id: "tab-\(number)", title: "File \(number).pdf", fileURL: nil)
        }
    }

    @Test(arguments: [
        (1, 5, 0), (2, 5, 1), (5, 5, 4), (9, 5, 4), (9, 1, 0), (9, 12, 11), (8, 12, 7),
    ])
    func aNumberPicksThatTabAndNineIsAlwaysTheLast(number: Int, count: Int, index: Int) {
        #expect(AppModel.tabIndex(forNumber: number, tabCount: count) == index)
    }

    @Test(arguments: [(6, 5), (8, 3), (2, 1)])
    func aNumberPastTheOpenTabsPicksNone(number: Int, count: Int) {
        #expect(AppModel.tabIndex(forNumber: number, tabCount: count) == nil)
    }

    @Test func withNoFileOpenTheNumbersDoNothing() async throws {
        try await withTestModel { model in
            for number in 0...10 { #expect(!model.showTab(number: number)) }
            #expect(model.viewerItem == nil)
        }
    }

    @Test func commandOneShowsTheFirstTabAndNineTheLast() async throws {
        try await withTestModel { model in
            openTabs(model, 4)
            #expect(model.viewerItem?.id == "tab-4")
            #expect(model.showTab(number: 1))
            #expect(model.viewerItem?.id == "tab-1")
            #expect(model.showTab(number: 3))
            #expect(model.viewerItem?.id == "tab-3")
            #expect(model.showTab(number: 9))
            #expect(model.viewerItem?.id == "tab-4")
        }
    }

    @Test func aNumberBeyondTheTabsLeavesTheShowingTabAlone() async throws {
        try await withTestModel { model in
            openTabs(model, 3)
            model.showTab(number: 2)
            #expect(!model.showTab(number: 7))
            #expect(model.viewerItem?.id == "tab-2")
        }
    }

    @Test func numbersWorkWithTheReaderMaximised() async throws {
        try await withTestModel { model in
            openTabs(model, 3)
            model.viewerIsFull = true
            model.showTab(number: 1)
            #expect(model.viewerItem?.id == "tab-1")
            #expect(model.viewerIsFull)
        }
    }

    @Test func numbersAndArrowsSwitchTabsInFocusModeAndKeepItOn() async throws {
        try await withTestModel { model in
            openTabs(model, 3)
            model.setReaderFocused(true)
            try #require(model.readerIsFocused)

            model.showTab(number: 1)
            #expect(model.viewerItem?.id == "tab-1" && model.readerIsFocused)
            model.showTab(number: 9)
            #expect(model.viewerItem?.id == "tab-3" && model.readerIsFocused)
            // ⇧⌘[ and ⇧⌘] are showTab(offset:).
            model.showTab(offset: -1)
            #expect(model.viewerItem?.id == "tab-2" && model.readerIsFocused)
            model.showTab(offset: 1)
            #expect(model.viewerItem?.id == "tab-3" && model.readerIsFocused)
        }
    }

    @Test func nextAndPreviousWrapRoundLikeABrowser() async throws {
        try await withTestModel { model in
            openTabs(model, 3)
            model.showTab(number: 1)
            model.showTab(offset: -1)
            #expect(model.viewerItem?.id == "tab-3", "Previous from the first goes to the last")
            model.showTab(offset: 1)
            #expect(model.viewerItem?.id == "tab-1", "Next from the last goes to the first")
        }
    }

    @Test func aTabWithNothingToReadEndsFocusModeAsAnyTabSwitchDoes() async throws {
        try await withTestModel { model in
            openTabs(model, 2)
            model.openNewTab()
            model.showTab(number: 1)
            model.setReaderFocused(true)
            try #require(model.readerIsFocused)
            model.showTab(number: 9)
            #expect(model.viewerItem?.isNewTab == true)
            #expect(!model.readerIsFocused)
        }
    }

    // MARK: The menus

    private func windowMenu(_ model: AppModel) throws -> NSMenu {
        guard #available(macOS 14.4, *) else { throw ShortcutMenuUnavailable() }
        let commands = LaerCommandContent(model: model, updater: Updater())
        let menu = NSHostingMenu(rootView: Group { commands.windowArrangement })
        menu.update()
        return menu
    }

    private func goMenu(_ model: AppModel) throws -> NSMenu {
        guard #available(macOS 14.4, *) else { throw ShortcutMenuUnavailable() }
        let commands = LaerCommandContent(model: model, updater: Updater())
        let menu = NSHostingMenu(rootView: Group { commands.go })
        menu.update()
        return menu
    }

    private func press(_ character: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16, base: String? = nil) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: character, charactersIgnoringModifiers: base ?? character, isARepeat: false, keyCode: keyCode
        ))
    }

    @Test func theWindowMenuListsTheOpenTabsOnCommandNumbersAndTheLastOnNine() async throws {
        try await withTestModel { model in
            openTabs(model, 3)
            let menu = try windowMenu(model)
            for number in 1...3 {
                let item = try #require(menu.item(withTitle: "File \(number).pdf"))
                #expect(item.keyEquivalent == String(number))
                #expect(item.keyEquivalentModifierMask == [.command])
            }
            #expect(menu.item(withTitle: "File 3.pdf")?.state == .on, "The showing tab is checked")
            #expect(menu.item(withTitle: "File 1.pdf")?.state == .off)
            let last = try #require(menu.item(withTitle: "Show Last Tab"))
            #expect(last.keyEquivalent == "9" && last.keyEquivalentModifierMask == [.command])
            // A tab that isn't open has no item, so its number does nothing.
            #expect(!menu.items.contains { $0.keyEquivalent == "4" })
        }
    }

    @Test func theFileMenuHasCloseWindowOnShiftCommandW() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            openTabs(model, 2)
            let commands = LaerCommandContent(model: model, updater: Updater())
            let menu = NSHostingMenu(rootView: Group { commands.closeItem })
            menu.update()
            #expect(menu.items.contains { $0.keyEquivalent == "w" && $0.keyEquivalentModifierMask == [.command] })
            let closeWindow = try #require(menu.item(withTitle: "Close Window"))
            #expect(closeWindow.keyEquivalent == "w" && closeWindow.keyEquivalentModifierMask == [.shift, .command])
        }
    }

    /// Signed in, Change Institution… asks before signing out, as Settings does (owner, 16 Dec 2026).
    @Test func changeInstitutionAsksFirstWhileSignedIn() async throws {
        guard #available(macOS 14.4, *) else { return }
        try await withTestModel { model in
            let site = try #require(model.site)
            let commands = LaerCommandContent(model: model, updater: Updater())
            let menu = NSHostingMenu(rootView: Group { commands.appSettings })
            menu.update()
            let item = try #require(menu.item(withTitle: "Change Institution…"))
            menu.performActionForItem(at: menu.index(of: item))
            #expect(model.confirmsChangingInstitution)
            #expect(model.site == site)
        }
    }

    @Test func theWindowMenuHasNoNumberedItemsWithNoFileOpen() async throws {
        try await withTestModel { model in
            let menu = try windowMenu(model)
            #expect(!menu.items.contains { $0.keyEquivalent == "1" })
            #expect(menu.item(withTitle: "Show Last Tab") == nil)
        }
    }

    @Test func nextAndPreviousTabAreOnShiftCommandBrackets() async throws {
        try await withTestModel { model in
            openTabs(model, 2)
            let menu = try windowMenu(model)
            let previous = try #require(menu.item(withTitle: "Show Previous Tab"))
            let next = try #require(menu.item(withTitle: "Show Next Tab"))
            #expect(previous.keyEquivalent == "[" && previous.keyEquivalentModifierMask == [.shift, .command])
            #expect(next.keyEquivalent == "]" && next.keyEquivalentModifierMask == [.shift, .command])
        }
    }

    @Test func courseTabsAreOnControlCommandNumbers() async throws {
        try await withTestModel { model in
            let menu = try goMenu(model)
            let tabs = menu.items.filter { ["1", "2", "3", "4"].contains($0.keyEquivalent) }
            #expect(tabs.count == 4)
            for tab in tabs {
                #expect(tab.keyEquivalentModifierMask == [.control, .command], "\(tab.title)")
            }
            #expect(!menu.items.contains { ["5", "6", "7", "8", "9"].contains($0.keyEquivalent) })
        }
    }

    @Test func aReboundShortcutRunsItsCommandAndTheOldKeyDoesNot() async throws {
        try await withTestModel { model in
            await model.refreshCourses()
            let oldKey = try press("\u{F701}", [.option, .command], keyCode: 125)
            let newKey = try press("J", [.shift, .command], keyCode: 38, base: "j")
            model.navigation.show(.home)

            #expect(try goMenu(model).performKeyEquivalent(with: oldKey), "⌥⌘↓ is Next Course to begin with")
            #expect(model.selection != .home)

            model.navigation.show(.home)
            model.shortcuts.set(ShortcutBinding("j", [.shift, .command]), for: .nextCourse)
            let menu = try goMenu(model)
            #expect(!menu.performKeyEquivalent(with: oldKey), "The old key no longer moves to the next course")
            #expect(model.selection == .home)
            #expect(menu.performKeyEquivalent(with: newKey))
            #expect(model.selection != .home)
        }
    }

    @Test func aClearedShortcutLeavesItsMenuItemWithoutAKey() async throws {
        try await withTestModel { model in
            model.shortcuts.clear(.assignments)
            let item = try #require(try goMenu(model).item(withTitle: "Assignments"))
            #expect(item.keyEquivalent.isEmpty)
        }
    }
}

private struct ShortcutMenuUnavailable: Error {}
