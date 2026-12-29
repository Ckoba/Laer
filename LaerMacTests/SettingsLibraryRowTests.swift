import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct SettingsLibraryRowTests {
    /// What is typed is kept as soon as it would open, and an address that would not never replaces one that does.
    @Test func onlyAnAddressThatOpensIsSaved() async throws {
        let (defaults, suite) = try makeTestDefaults("LaerLibraryRow")
        defer { discardTestDefaults(defaults, suite: suite) }
        let key = LibrarySearchAddress.preferenceKey(account: "7-1")
        let host = NSHostingView(rootView: SettingsLibraryRow(customerId: 7, account: "7-1", schools: [:]).defaultAppStorage(defaults).frame(width: 520))
        let window = unshownWindow(host, 520, 120)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let typed = try #require(AccessibilityTree.first(in: host) { ($0 as? NSTextField)?.isEditable == true } as? NSTextField)
        try #require(window.makeFirstResponder(typed))
        let editor = try #require(typed.currentEditor() as? NSTextView)
        func type(_ text: String) { editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count)) }

        let works = "https://library.example/find?q=gravity"
        type(works)
        #expect(defaults.string(forKey: key) == works)
        type("https://library.example/find")
        #expect(defaults.string(forKey: key) == works)
        type("")
        #expect(defaults.string(forKey: key) == "")
    }
}
