import AppKit
import SwiftUI
import Testing
@testable import Laer

/// The swipe shift wraps the whole page, so it must keep only its own offset still: a course
/// tab's sliding pill and page are animations made inside that page.
@MainActor
struct HistorySwipeShiftTests {
    @Observable final class Toggle {
        var isOn = false
    }

    final class Seen {
        var animation: Animation?
    }

    struct Probe: View {
        let toggle: Toggle
        let seen: Seen

        var body: some View {
            Color.clear
                .frame(width: toggle.isOn ? 40 : 20, height: 20)
                .transaction { seen.animation = $0.animation }
        }
    }

    @Test func keepsAnimationsMadeInsideThePage() {
        let toggle = Toggle()
        let seen = Seen()
        let host = NSHostingView(rootView:
            Probe(toggle: toggle, seen: seen)
                .modifier(HistorySwipeShift())
                .environment(Navigation())
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        withAnimation(Motion.base) { toggle.isOn = true }
        host.layoutSubtreeIfNeeded()
        #expect(seen.animation != nil)
    }
}
