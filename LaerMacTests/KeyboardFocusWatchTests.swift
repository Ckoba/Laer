import AppKit
import SwiftUI
import Testing
@testable import Laer

/// Gives the keyboard to what SwiftUI puts in the window for Tab to stop at.
@MainActor enum KeyboardStops {
    /// The keyboard goes to the key window, which a test's never is.
    final class Window: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    static func all(in view: NSView) -> [NSView] {
        (String(describing: type(of: view)).contains("KeyViewProxy") ? [view] : []) + view.subviews.flatMap(all)
    }

    /// Moves the keyboard from stop to stop until `isReached`.
    static func reach(in window: NSWindow, until isReached: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            // There may be no stop yet: SwiftUI puts them in once it has the main actor.
            try await Task.sleep(for: .milliseconds(5))
            for stop in window.contentView.map(all) ?? [] {
                window.makeFirstResponder(stop)
                for _ in 0..<20 {
                    if isReached() { return true }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
        } while ContinuousClock.now < deadline
        return false
    }
}

@MainActor @Suite(.serialized) struct KeyboardFocusWatchTests {
    @Observable final class Seen {
        var button = false
        var stop = false
    }

    private struct Controls: View {
        @Bindable var seen: Seen

        var body: some View {
            VStack {
                Button {} label: {
                    Text(verbatim: "Example").background { KeyboardFocusWatch(isFocused: $seen.button) }
                }
                .buttonStyle(.plain)
                Color.clear.frame(width: 40, height: 20)
                    .background { KeyboardFocusWatch(isFocused: $seen.stop) }
                    .focusable(interactions: .activate)
            }
        }
    }

    @Test func aControlKnowsWhenItHasTheKeyboard() async throws {
        let seen = Seen()
        let window = KeyboardStops.Window(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Controls(seen: seen))
        window.alphaValue = 0.02
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil); window.contentView = nil }
        #expect(try await KeyboardStops.reach(in: window) { seen.button && !seen.stop }, "the button does not know it has the keyboard")
        #expect(try await KeyboardStops.reach(in: window) { seen.stop && !seen.button }, "the bare stop does not know it has the keyboard")
    }
}
