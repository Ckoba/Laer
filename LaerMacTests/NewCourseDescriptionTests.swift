import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor @Suite(.serialized) struct NewCourseDescriptionTests {
    private static let words = "Read chapter two before the seminar and bring the questions you could not answer.\nThe room has changed."

    /// Plays a press at `down` released at `up`, in the text's own coordinates.
    private func press(_ view: NSTextView, from down: CGPoint, to up: CGPoint) throws {
        let window = try #require(view.window)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ))
        }
        // The text tracks the button itself until it is released, so what follows the press waits in the queue.
        if down != up { NSApp.postEvent(try event(.leftMouseDragged, up), atStart: false) }
        NSApp.postEvent(try event(.leftMouseUp, up), atStart: false)
        view.mouseDown(with: try event(.leftMouseDown, down))
    }

    @Test func aClickOnTheFirstLineFoldsAndADragSelects() throws {
        var clicks = 0
        let host = NSHostingView(rootView: NewCourseDescriptionText(
            text: Self.words, ink: .labelColor, fold: FoldClick(height: 22, action: { clicks += 1 })
        ).frame(width: 260, height: 120, alignment: .topLeading))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 260, height: 120),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSTextView? { view as? NSTextView ?? view.subviews.lazy.compactMap(find).first }
        let text = try #require(find(host))

        try press(text, from: CGPoint(x: 80, y: 8), to: CGPoint(x: 80, y: 8))
        #expect(clicks == 1)
        // Below the first line the words are only words.
        try press(text, from: CGPoint(x: 80, y: 30), to: CGPoint(x: 80, y: 30))
        #expect(clicks == 1)
        try press(text, from: CGPoint(x: 10, y: 8), to: CGPoint(x: 150, y: 8))
        #expect(clicks == 1)
        #expect(text.selectedRange().length > 5)
        // The click that lets go of a selection does only that.
        try press(text, from: CGPoint(x: 80, y: 8), to: CGPoint(x: 80, y: 8))
        #expect(clicks == 1)
        #expect(text.selectedRange().length == 0)
    }
}
