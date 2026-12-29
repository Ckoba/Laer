import AppKit
import Quartz
import SwiftUI
import WebKit

/// Mouse back/forward buttons, AppKit's three-finger page swipe, and Safari-style two-finger
/// trackpad swipes when "Swipe between pages" allows scroll events, in this window only.
struct HistoryEventMonitor: NSViewRepresentable {
    let canGoBack: Bool
    let canGoForward: Bool
    let isSuspended: Bool
    let onBack: () -> Void
    let onForward: () -> Void
    let onSwipeProgress: (SwipeFeedback?) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView(self) }

    func updateNSView(_ view: MonitorView, context: Context) { view.monitor = self }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var monitor: HistoryEventMonitor
        private var token: Any?
        private var scrollState: ScrollSwipeState = .idle

        private enum ScrollSwipeState {
            case idle
            case deciding(dx: CGFloat, dy: CGFloat, origin: NSPoint)
            case tracking
            case ignored
        }

        init(_ monitor: HistoryEventMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .swipe, .scrollWheel]) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func stop() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
            if case .tracking = scrollState { monitor.onSwipeProgress(nil) }
            scrollState = .idle
        }

        private func isBlocked(in window: NSWindow) -> Bool {
            monitor.isSuspended || window.attachedSheet != nil || NSApp.modalWindow != nil
                || window.childWindows?.contains { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } == true
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window else { return event }
            if event.type == .scrollWheel {
                return handleScroll(event, in: window)
            }
            switch event.type {
            case .otherMouseDown where event.buttonNumber == 3: monitor.onBack()
            case .otherMouseDown where event.buttonNumber == 4: monitor.onForward()
            case .swipe where event.deltaX > 0: monitor.onBack()
            case .swipe where event.deltaX < 0: monitor.onForward()
            default: return event
            }
            return nil
        }

        private func handleScroll(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
            guard NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                  event.hasPreciseScrollingDeltas,
                  event.momentumPhase.isEmpty else {
                if event.phase == .ended || event.phase == .cancelled, case .deciding = scrollState {
                    scrollState = .idle
                }
                return event
            }

            if case .tracking = scrollState {
                // Let AppKit's active trackSwipeEvent session receive subsequent gesture events.
                return event
            }

            if event.phase == .ended || event.phase == .cancelled {
                scrollState = .idle
                return event
            }

            if event.phase == .began {
                guard !isBlocked(in: window),
                      monitor.canGoBack || monitor.canGoForward,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                    scrollState = .ignored
                    return event
                }
                scrollState = .deciding(dx: 0, dy: 0, origin: event.locationInWindow)
            }

            guard event.phase == .began || event.phase == .changed,
                  case .deciding(let accumulatedX, let accumulatedY, let origin) = scrollState else {
                return event
            }

            let dx = accumulatedX + event.scrollingDeltaX
            let dy = accumulatedY + event.scrollingDeltaY
            let magnitude = max(abs(dx), abs(dy))
            guard magnitude >= 3 else {
                scrollState = .deciding(dx: dx, dy: dy, origin: origin)
                return event
            }

            // Require a clearly horizontal gesture before handing off to AppKit's fluid swipe tracker.
            guard abs(dx) > abs(dy) * 1.5 else {
                scrollState = .ignored
                return event
            }

            // With natural scrolling off the deltas are flipped; fingers moving right always mean Back.
            let fingersRight = event.isDirectionInvertedFromDevice ? dx > 0 : dx < 0
            let direction: HistoryMove = fingersRight ? .back : .forward
            // Hit-testing the page can walk a long list. Do it only for a possible history swipe.
            guard direction == .back ? monitor.canGoBack : monitor.canGoForward,
                  !isHorizontallyScrollableTarget(at: origin, in: window) else {
                scrollState = .ignored
                return event
            }

            scrollState = .tracking
            // AppKit reports the gesture amount in scroll terms: positive while the deltas are.
            let sign: CGFloat = (dx > 0) ? 1 : -1
            let minThreshold: CGFloat = sign < 0 ? -1 : 0
            let maxThreshold: CGFloat = sign > 0 ? 1 : 0
            event.trackSwipeEvent(
                options: [.lockDirection, .clampGestureAmount],
                dampenAmountThresholdMin: minThreshold,
                max: maxThreshold
            ) { [weak self] gestureAmount, phase, isComplete, stop in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.handleSwipeTracking(
                        gestureAmount: gestureAmount,
                        phase: phase,
                        isComplete: isComplete,
                        direction: direction,
                        sign: sign
                    ) {
                        stop.pointee = true
                    }
                }
            }
            return nil
        }

        /// Follows the fingers, and moves the moment they lift past AppKit's threshold (phase
        /// `.ended`) rather than after the settle animation. Returns true to stop tracking.
        private func handleSwipeTracking(
            gestureAmount: CGFloat, phase: NSEvent.Phase, isComplete: Bool, direction: HistoryMove, sign: CGFloat
        ) -> Bool {
            guard case .tracking = scrollState else { return true }
            if phase == .ended || isComplete {
                scrollState = .idle
                monitor.onSwipeProgress(nil)
                if phase == .ended {
                    switch direction {
                    case .back where monitor.canGoBack: monitor.onBack()
                    case .forward where monitor.canGoForward: monitor.onForward()
                    default: break
                    }
                }
                return true
            }
            let progress = max(gestureAmount * sign, 0)
            monitor.onSwipeProgress(SwipeFeedback(direction: direction, progress: min(progress, 1)))
            return false
        }

        private func isHorizontallyScrollableTarget(at locationInWindow: NSPoint, in window: NSWindow) -> Bool {
            if NewHomeNotificationSwipe.Area.contains(locationInWindow, in: window) { return true }
            guard let contentView = window.contentView else { return false }
            let hitPoint = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
            var current = contentView.hitTest(hitPoint)
            while let view = current {
                if let textView = view as? NSTextView, textView.isEditable { return true }
                if let textField = view as? NSTextField, textField.isEditable { return true }
                if view is NSSlider || view is NSComboBox || view is QLPreviewView || view is WKWebView { return true }
                if let scrollView = view as? NSScrollView, let document = scrollView.documentView {
                    if document.bounds.width > scrollView.documentVisibleRect.width + 2 { return true }
                }
                current = view.superview
            }
            return false
        }
    }
}

/// Observes `navigation.swipeFeedback` in isolation so trackpad frames never re-render `MainView`.
struct HistorySwipeOverlay: View {
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if let feedback = navigation.swipeFeedback {
            HistorySwipeIndicator(feedback: feedback)
        }
    }
}

/// A small chevron in a circle sliding in from the leading or trailing edge during a two-finger swipe.
private struct HistorySwipeIndicator: View {
    let feedback: SwipeFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let diameter: CGFloat = Size.control + Space.s8

    var body: some View {
        let t = feedback.progress
        let isReady = t >= 0.5
        let isBack = feedback.direction == .back
        let travel = Self.diameter + Space.s16
        let offsetX: CGFloat = if reduceMotion {
            isBack ? Space.s16 : -Space.s16
        } else {
            isBack ? (-Self.diameter + t * travel) : (Self.diameter - t * travel)
        }
        ZStack(alignment: isBack ? .leading : .trailing) {
            Color.clear
            Image(systemName: isBack ? Symbol.back : Symbol.forward)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isReady ? Color.onAccent : Color.text)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Circle().fill(isReady ? Color.accentFill : Color.raised))
                .overlay(Circle().strokeBorder(isReady ? Color.accentFill : Color.borderStrong, lineWidth: 1))
                .shadow(color: Color.shadowPopup, radius: 6, y: 2)
                .offset(x: offsetX)
                .opacity(min(t * 4, 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
    }
}

/// Moves the page with the fingers during a two-finger history swipe, observed on its own so
/// trackpad frames never re-render the page itself.
struct HistorySwipeShift: ViewModifier {
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far the page travels at full progress.
    private static let travel: CGFloat = 120

    func body(content: Content) -> some View {
        let shift: CGFloat = if let feedback = navigation.swipeFeedback, !reduceMotion {
            (feedback.direction == .back ? 1 : -1) * feedback.progress * Self.travel
        } else {
            0
        }
        // Only the offset follows the fingers unanimated. A transaction modifier here would also
        // strip the page's own animations, such as a course tab's sliding pill and page.
        content.animation(nil) { $0.offset(x: shift) }
    }
}
