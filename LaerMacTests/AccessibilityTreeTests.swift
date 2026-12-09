import AppKit
import SwiftUI
import Testing

/// Headless: the accessibility walk the specs read text from handles every element SwiftUI builds.
@MainActor
struct AccessibilityTreeTests {
    /// A SwiftUI menu button's title is an attributed string. Read through the typed getter it raised an
    /// exception that aborted the whole test host when the read ran inside an async test.
    @Test func readsAMenuButtonsTitle() async throws {
        let size = CGSize(width: 300, height: 60)
        let host = NSHostingView(rootView: Menu("Example actions") { Button("Example") {} }
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        let menu = try #require(AccessibilityTree.elements(in: host).first { $0.accessibilityRole?() == .menuButton })
        #expect(AccessibilityTree.title(of: menu) == "Example actions")
        #expect(AccessibilityTree.texts(in: host).contains("Example actions"))
    }
}
