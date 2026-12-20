import AppKit
import SwiftUI

/// A horizontal two-finger scroll over a notification belongs to the row. Vertical scrolls
/// continue through to the native list, and a mouse drag uses the row’s SwiftUI gesture.
struct NewHomeNotificationSwipe: NSViewRepresentable {
    let isEnabled: () -> Bool
    let move: (CGFloat) -> Void
    let finish: (CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> Area { Area() }

    func updateNSView(_ view: Area, context: Context) {
        view.isEnabled = isEnabled
        view.move = move
        view.finish = finish
    }

    static func dismantleNSView(_ view: Area, coordinator: ()) { view.stop() }

    final class Area: NSView {
        private static let areas = NSHashTable<Area>.weakObjects()
        /// One monitor for every row, so a scroll tick reaches only the row the gesture began on.
        private static var monitor: Any?
        private static weak var active: Area?

        static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
            areas.allObjects.contains { $0.window === window && $0.isOver(point) }
        }

        static func dispatch(_ event: NSEvent) -> NSEvent? {
            guard let window = event.window, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return event }
            if event.phase == .began {
                // A gesture whose end never arrived must not keep its row mid-swipe.
                if let previous = active, previous.state != .idle {
                    let wasSwiping = previous.state == .horizontal
                    previous.state = .idle
                    if wasSwiping { previous.finish(0, 0) }
                }
                active = areas.allObjects.first { $0.window === window && $0.isOver(event.locationInWindow) }
            }
            guard let area = active else { return event }
            let result = area.handle(event)
            if area.state == .idle { active = nil }
            return result
        }

        private enum State {
            case idle
            case deciding
            case horizontal
        }

        var isEnabled: () -> Bool = { true }
        var move: (CGFloat) -> Void = { _ in }
        var finish: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var state = State.idle
        private var dx: CGFloat = 0
        private var dy: CGFloat = 0
        private var velocity: CGFloat = 0
        private var timestamp: TimeInterval = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            Self.areas.add(self)
            if Self.monitor == nil {
                Self.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { Self.dispatch($0) }
            }
        }

        func stop() {
            state = .idle
            if Self.active === self { Self.active = nil }
            Self.areas.remove(self)
            if Self.areas.allObjects.isEmpty, let monitor = Self.monitor {
                NSEvent.removeMonitor(monitor)
                Self.monitor = nil
            }
        }

        private func isOver(_ point: NSPoint) -> Bool {
            // A SwiftUI scroll view can report its full viewport as the area's visible rect.
            isEnabled() && !isHiddenOrHasHiddenAncestor
                && bounds.intersection(visibleRect).contains(convert(point, from: nil))
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, event.hasPreciseScrollingDeltas,
                  event.momentumPhase.isEmpty else { return event }
            if event.phase == .began {
                state = isOver(event.locationInWindow) ? .deciding : .idle
                dx = 0
                dy = 0
                velocity = 0
                timestamp = event.timestamp
            }
            if event.phase == .ended || event.phase == .cancelled {
                let wasHorizontal = state == .horizontal
                state = .idle
                guard wasHorizontal else { return event }
                let shouldFinish = event.phase == .ended
                let speed = event.timestamp - timestamp <= 0.10 ? velocity : 0
                finish(shouldFinish ? dx : 0, shouldFinish ? speed : 0)
                return nil
            }
            guard state != .idle, event.phase == .began || event.phase == .changed else { return event }
            let delta = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            let elapsed = event.timestamp - timestamp
            dx += delta
            dy += event.scrollingDeltaY
            if elapsed > 0 { velocity = delta / elapsed }
            timestamp = event.timestamp
            if state == .deciding {
                guard max(abs(dx), abs(dy)) >= 4 else { return event }
                guard abs(dx) > abs(dy) * 1.5 else {
                    state = .idle
                    return event
                }
                state = .horizontal
            }
            move(dx)
            return nil
        }
    }
}
