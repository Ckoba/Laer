import AppKit

/// Keeps an overlay scroll bar from showing for anything but a scroll. macOS shows it when two fingers come to rest on
/// the trackpad, which is also how a pinch starts, and again each time a scroll view's insets change, as focus mode's do
/// with the zoom; so it came up at full strength for every pinch and faded after it (owner, 22 Dec 2026: "when i zoom the
/// scrolling indicator flickers"). Scroll bars set to always show are left alone.
///
/// Uses the scroll view's own lock on its overlay scroll bars (private, seen on macOS 27.3). Without it macOS shows the
/// bar as it likes.
@MainActor
final class ReaderScrollBar {
    /// Fingers that rest this long without moving are looking for the scroll bar, not starting a pinch.
    var restDelay: Duration = .milliseconds(400)

    /// How long after its last step a zoom is over.
    var zoomDelay: Duration = .milliseconds(200)

    private weak var scroll: NSScrollView?
    private var isPinching = false
    private var rest: Task<Void, Never>?
    private(set) var isHidden = false

    private static let lock = NSSelectorFromString("_lockOverlayScrollerState:")
    private static let unlock = NSSelectorFromString("_unlockOverlayScrollerState")
    private static let shown = NSSelectorFromString("_overlayScrollersShown")
    private static let isAvailable: Bool = {
        func takes(_ selector: Selector, _ type: String) -> Bool {
            guard let method = class_getInstanceMethod(NSScrollView.self, selector),
                  let encoding = method_getTypeEncoding(method) else { return false }
            return String(cString: encoding).filter { !$0.isNumber } == type
        }
        return takes(lock, "v@:Q") && takes(unlock, "v@:") && takes(shown, "B@:")
    }()

    init(_ scroll: NSScrollView) { self.scroll = scroll }

    /// Whether the scroll bar is on screen now, for a scroll that is under way or just over.
    private var isShown: Bool {
        guard Self.isAvailable, let scroll else { return false }
        typealias Shown = @convention(c) (NSScrollView, Selector) -> Bool
        return unsafeBitCast(scroll.method(for: Self.shown), to: Shown.self)(scroll, Self.shown)
    }

    private func hide() {
        guard !isHidden, Self.isAvailable, let scroll, scroll.scrollerStyle == .overlay else { return }
        typealias Lock = @convention(c) (NSScrollView, Selector, UInt) -> Void
        unsafeBitCast(scroll.method(for: Self.lock), to: Lock.self)(scroll, Self.lock, 0)
        isHidden = true
    }

    /// Lets macOS show the bar again; it does so at the next scroll.
    private func release() {
        guard isHidden else { return }
        isHidden = false
        scroll?.perform(Self.unlock)
    }

    /// A step of a zoom by keyboard, menu or double tap, which has no end to wait for.
    func zoomed() {
        guard !isPinching else { return }
        rest?.cancel()
        hide()
        guard isHidden else { return }
        rest = Task { [weak self, zoomDelay] in
            try? await Task.sleep(for: zoomDelay)
            if !Task.isCancelled { self?.endRest() }
        }
    }

    func pinchBegan() {
        endRest()
        isPinching = true
        hide()
    }

    func pinchEnded() {
        isPinching = false
        release()
    }

    /// Runs a change that is not a scroll without showing the bar.
    func quietly(_ change: () -> Void) {
        guard !isHidden, !isShown else { return change() }
        hide()
        change()
        release()
    }

    /// Hears each scroll event before the scroll view does.
    func hear(_ phase: NSEvent.Phase) {
        guard !isPinching else { return }
        if phase == .mayBegin {
            guard rest == nil, !isShown else { return }
            hide()
            guard isHidden else { return }
            rest = Task { [weak self, restDelay] in
                try? await Task.sleep(for: restDelay)
                guard !Task.isCancelled, let self else { return }
                self.endRest()
                self.scroll?.flashScrollers()
            }
        } else {
            // A scroll that starts, or fingers that lift.
            endRest()
        }
    }

    /// Lets the bar show again unless a pinch is hiding it.
    private func endRest() {
        rest?.cancel()
        rest = nil
        if !isPinching { release() }
    }
}
