import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct ArmedActionTests {
    @Test func aConfirmingButtonIgnoresActivationUntilItsPauseEnds() async throws {
        let pauses = AsyncStream.makeStream(of: Duration.self)
        let release = AsyncStream.makeStream(of: Void.self)
        defer {
            pauses.continuation.finish()
            release.continuation.finish()
        }
        var activations = 0
        let host = NSHostingView(rootView:
            ArmedAction { activations += 1 } content: { action in
                Button("Remove", action: action).keyboardShortcut("r", modifiers: [.command, .option])
            } pause: { duration in
                pauses.continuation.yield(duration)
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
            }
            .frame(width: 200, height: 60)
        )
        let window = unshownWindow(host, 200, 60)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        var requests = pauses.stream.makeAsyncIterator()
        #expect(await requests.next() == ArmedAction<EmptyView>.delay)
        #expect(ArmedAction<EmptyView>.delay >= .milliseconds(300))
        let press = try NSEvent.key("r", 15, [.command, .option], in: window)
        // The second click of a double-click arrives while the pause is still running.
        #expect(host.performKeyEquivalent(with: press))
        #expect(activations == 0)

        release.continuation.yield()
        // Waits for the armed state to land; ends as soon as the press goes through.
        for _ in 0..<50 where activations == 0 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            host.layoutSubtreeIfNeeded()
            _ = host.performKeyEquivalent(with: press)
        }
        #expect(activations == 1)
    }
}
