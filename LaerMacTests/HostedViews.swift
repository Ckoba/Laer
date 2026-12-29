import AppKit
import Testing
@testable import Laer

/// Puts `content` in a window that is never shown, which is all most hosted specs need. The caller takes it out again:
/// `defer { window.contentView = nil }`. A `deferred` window has no window number until it is shown, so a spec that sends
/// events needs one that is not. A spec that shows its window does so with `showAwayFromPointer()`.
@MainActor
func unshownWindow(
    _ content: NSView, _ width: CGFloat, _ height: CGFloat, _ style: NSWindow.StyleMask = .titled, deferred: Bool = false
) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: style, backing: .buffered, defer: deferred)
    window.isReleasedWhenClosed = false
    window.contentView = content
    return window
}

extension NSView {
    /// Lays the view out and lets other work run, up to `passes` times or until `done` holds, and says whether it did. It
    /// does not fail when `done` never comes: the spec's own check does. A `done` that a layout brings about gets the
    /// pause after it as well, because what the layout started can end a moment later. `waitUntil` needs no layout.
    @discardableResult
    func layOut(_ passes: Int, every milliseconds: Int = 20, until done: @autoclosure () -> Bool = false) async throws -> Bool {
        for _ in 0..<passes {
            let held = done()
            layoutSubtreeIfNeeded()
            if held, done() { return true }
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
        layoutSubtreeIfNeeded()
        return done()
    }

    /// Puts the pointer on `place`, in the window's coordinates, as far as SwiftUI's hovers can tell. The window stays unshown.
    func enterPointer(at place: CGPoint) {
        // A row with a hosting view of its own hears of the pointer itself.
        for view in subviews where !view.isHidden { view.enterPointer(at: place) }
        guard let window, bounds.contains(convert(place, from: nil)), let area = trackingAreas.first, let event = NSEvent.enterExitEvent(
            with: .mouseEntered, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: Int(bitPattern: ObjectIdentifier(area)), userData: nil
        ) else { return }
        mouseEntered(with: event)
    }

    /// Takes the pointer away from every view it could have been in.
    func leavePointer(to place: CGPoint) {
        for view in subviews { view.leavePointer(to: place) }
        guard let window, let area = trackingAreas.first, let event = NSEvent.enterExitEvent(
            with: .mouseExited, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: Int(bitPattern: ObjectIdentifier(area)), userData: nil
        ) else { return }
        mouseExited(with: event)
    }

    /// This view and every view under it that is a `Kind`, depth first.
    func views<Kind: NSView>(_ kind: Kind.Type) -> [Kind] {
        ((self as? Kind).map { [$0] } ?? []) + subviews.flatMap { $0.views(kind) }
    }
}

extension NSEvent {
    /// A key going down, as the keyboard sends it. `base` is the key's character without its modifiers, when it differs.
    static func key(
        _ characters: String, _ code: UInt16, _ modifiers: ModifierFlags = [], base: String? = nil, isRepeat: Bool = false,
        in window: NSWindow? = nil
    ) throws -> NSEvent {
        try #require(keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: base ?? characters, isARepeat: isRepeat, keyCode: code
        ))
    }

    /// A step of the mouse at `place` in `window`.
    static func mouse(_ type: EventType, at place: CGPoint = .zero, clicks: Int = 1, in window: NSWindow? = nil) throws -> NSEvent {
        try #require(mouseEvent(
            with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : clicks,
            pressure: type == .leftMouseUp || type == .mouseMoved ? 0 : 1
        ))
    }

    /// Makes a key the app's current event. A click another test left there would pass for this one's.
    @MainActor
    static func makeKeyCurrent(in window: NSWindow) throws {
        NSApp.postEvent(try key("\r", 36, in: window), atStart: true)
        _ = try #require(NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true))
        try #require(NewHomeInput.isKeyPress)
    }

    /// The same for Space let go, which is when it presses a button.
    @MainActor
    static func makeSpaceReleaseCurrent(in window: NSWindow) throws {
        let release = try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        NSApp.postEvent(release, atStart: true)
        _ = try #require(NSApp.nextEvent(matching: .keyUp, until: .distantPast, inMode: .default, dequeue: true))
    }

    /// Makes a click the app's current event, which is how Laer tells a click from a key.
    @MainActor
    static func makeClickCurrent(clicks: Int = 1, in window: NSWindow) throws {
        NSApp.postEvent(try mouse(.leftMouseUp, clicks: clicks, in: window), atStart: true)
        _ = try #require(NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true))
        try #require(NewHomeInput.isPointer)
    }
}

extension NSTextField {
    /// What an empty field says, in the system's colour or in one of Laer's.
    var hint: String? { placeholderString?.nonEmpty ?? placeholderAttributedString?.string }
}
