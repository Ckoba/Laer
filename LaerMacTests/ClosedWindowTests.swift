import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// What still works with the main window closed.
@MainActor
struct ClosedWindowTests {
    /// macOS counts Settings as a visible window, so by itself a click in the Dock would only bring that forward.
    @Test func aDockClickOpensTheWindowBesideSettings() {
        let delegate = LaerAppDelegate()
        #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true), "Nothing to open the window with yet")

        var openings = 0
        delegate.showWindow = { openings += 1 }
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
        #expect(openings == 1)

        #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false), "macOS opens it when no window is open")
        #expect(openings == 1)
    }

    /// The answer is in the sidebar, which is made anew as the window opens.
    @Test func checkForUpdatesAnswersInTheWindowOpenedForIt() async throws {
        let (defaults, suite) = try makeTestDefaults("LaerClosedWindowUpdates")
        defer { discardTestDefaults(defaults, suite: suite) }
        try await withTestModel { model in
            let updater = Updater()
            let host = NSHostingView(rootView: MadeForEachOpening { MainView() }
                .environment(model).environment(updater).defaultAppStorage(defaults))
            let window = unshownWindow(host, 1200, 800)
            defer { window.contentView = nil }
            await waitUntil { host.layoutSubtreeIfNeeded(); return AccessibilityTree.texts(in: host).contains("Search") }
            try #require(!AccessibilityTree.texts(in: host).contains("App update"))

            window.contentView = nil
            host.layoutSubtreeIfNeeded()
            updater.checkAndAnswer()
            window.contentView = host
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(updater.isAnswerOpen, "Opening the window closed the answer")
            #expect(AccessibilityTree.texts(in: host).contains("App update"))
        }
    }
}
