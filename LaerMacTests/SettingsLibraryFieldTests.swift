import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct SettingsLibraryFieldTests {
    @Test func redesignedSearchSettingsHideTheLibraryFieldAndKeepItsSavedAddress() async throws {
        let suite = "LaerLibraryField-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let key = LibrarySearchAddress.preferenceKey
        let saved = "https://example.itslearning.com/catalog?q={query}"
        defaults.set(saved, forKey: key)
        defer { defaults.removePersistentDomain(forName: suite) }

        try await withTestModel { model in
            let host = NSHostingView(rootView: RedesignedSettingsView(initialPane: .search)
                .environment(model).defaultAppStorage(defaults))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 456),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()

            #expect(!containsLibraryField(in: host))
            #expect(defaults.string(forKey: key) == saved)
            #expect(!window.isVisible)
        }
    }

    private func containsLibraryField(in view: NSView) -> Bool {
        if let field = view as? NSTextField, field.accessibilityLabel() == "Library search address" { return true }
        return view.subviews.contains { containsLibraryField(in: $0) }
    }
}
