import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewHomeButtonMotionTests {
    /// A quick pointer activation (a trackpad's light tap has no held press) still shows the press
    /// fill while its short pulse runs, Reduce Motion included; a keyboard activation shows none.
    @Test(arguments: [(true, false), (false, false), (true, true), (false, true)])
    func quickActivationShowsThePressFillOnlyForThePointer(pointer: Bool, reduceMotion: Bool) async throws {
        let pauses = AsyncStream.makeStream(of: Duration.self)
        let release = AsyncStream.makeStream(of: Void.self)
        defer {
            pauses.continuation.finish()
            release.continuation.finish()
        }
        var activations = 0
        let host = NSHostingView(rootView:
            NewHomeButton(pressScale: 0.97, pressFill: Color(red: 1, green: 0, blue: 0),
                          action: { activations += 1 }) {
                Color.clear.frame(width: 120, height: 40)
            }
            .environment(\.newHomePressInput, NewHomePressInput(
                isPointer: { pointer }, reduceMotion: reduceMotion, pause: { duration in
                    pauses.continuation.yield(duration)
                    var gate = release.stream.makeAsyncIterator()
                    _ = await gate.next()
                }
            ))
            .keyboardShortcut("p", modifiers: [.command, .option])
            .frame(width: 200, height: 80)
            .background(Color.white)
            // Reads the fill at its end value instead of mid-animation.
            .transaction { $0.disablesAnimations = true }
        )
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        #expect(try !centreIsPressFill(host))

        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "p",
            charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35
        ))
        #expect(host.performKeyEquivalent(with: event))
        #expect(activations == 1)

        guard pointer else {
            // A keyboard activation leaves nothing pressed: the render right after it is plain.
            #expect(try !centreIsPressFill(host))
            return
        }
        // The pulse is running (its pause has started) and the fill shows after the action.
        var requests = pauses.stream.makeAsyncIterator()
        #expect(await requests.next() == .milliseconds(100))
        #expect(try centreIsPressFill(host))

        // Ending the pause ends the press; waits for that, not for a fixed number of turns.
        release.continuation.yield()
        var pressed = true
        for _ in 0..<50 where pressed {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            pressed = try centreIsPressFill(host)
        }
        #expect(!pressed)
    }

    private func centreIsPressFill(_ host: NSView) throws -> Bool {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let colour = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.sRGB))
        // Colour management shifts the pure red a little; the canvas around it is white.
        return colour.redComponent > 0.8 && colour.greenComponent < 0.5 && colour.blueComponent < 0.5
    }
}
