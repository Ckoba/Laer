import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct UpdaterSpecTests {
    @Test func availableUpdateKeepsOnlyItsOwnReleaseNotes() {
        let updater = Updater()
        updater.found(version: "2.0", notes: "  - Open readings from Calendar.\n", format: "markdown") { _ in }
        #expect(updater.phase == .available(version: "2.0"))
        #expect(updater.releaseNotes == "- Open readings from Calendar.")

        updater.found(version: "2.1", notes: "  ", format: "plain-text") { _ in }
        #expect(updater.releaseNotes == nil)
    }

    @Test func embeddedHTMLNotesBecomeInertText() {
        let updater = Updater()
        updater.found(version: "2.0", notes: "<p>Open <b>readings</b> from Calendar.</p>", format: "html") { _ in }
        #expect(updater.releaseNotes == "Open readings from Calendar.")
    }

    /// Check for Updates opens the answer in the sidebar, also when Laer is current.
    @Test func checkForUpdatesAnswersInTheSidebar() async throws {
        @MainActor final class Found { var action: UpdateCheckAction? }
        struct Menu: View {
            @FocusedValue(\.checkForUpdate) private var action
            let found: Found
            var body: some View {
                found.action = action
                return Color.clear.frame(width: 1, height: 1)
            }
        }
        let (preferences, suite) = try makeTestDefaults("UpdaterSpec")
        defer { discardTestDefaults(preferences, suite: suite) }
        try await withTestModel { model in
            let found = Found()
            let host = NSHostingView(rootView: VStack { MainView(); Menu(found: found) }
                .environment(model).environment(model.navigation).environment(Updater())
                .defaultAppStorage(preferences).frame(width: 1200, height: 800))
            let window = unshownWindow(host, 1200, 800)
            defer { window.contentView = nil }
            await waitUntil(timeout: .seconds(2)) { host.layoutSubtreeIfNeeded(); return found.action != nil }
            try #require(found.action).actions()
            await waitUntil { host.layoutSubtreeIfNeeded(); return AccessibilityTree.texts(in: host).contains("App update") }
            #expect(AccessibilityTree.texts(in: host).contains("App update"))
        }
    }
}
