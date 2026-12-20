import AppKit
import SwiftUI

/// A pane that offers Find: the side reader, or the course page beside it.
enum FindPane: Equatable { case reader, page }

/// Which pane ⌘F, ⌘G and ⇧⌘G search when the course page and the side reader both offer Find: the pane last
/// clicked or holding keyboard focus (lead decision, 19 Dec 2026). The reader wins until either pane is used.
///
/// Each pane marks its frame with `findPane(_:)`. One local event monitor reads where a click lands and,
/// for a key press, where the window's focused view sits, before the menu handles the key.
@MainActor
@Observable
final class FindPaneTracker {
    static let shared = FindPaneTracker()

    private(set) var owner: FindPane = .reader

    private struct Marker {
        let pane: FindPane
        weak var view: NSView?
    }

    @ObservationIgnored private var markers: [Marker] = []
    @ObservationIgnored private var monitor: Any?

    /// The marked pane under a point. Nested or overlapping panes resolve to the smallest one.
    static func pane(at point: CGPoint, in frames: [(pane: FindPane, frame: CGRect)]) -> FindPane? {
        frames.filter { $0.frame.contains(point) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?.pane
    }

    /// The Find target for the menu: the owner's when it offers Find, else the other pane's.
    static func pick<Target>(owner: FindPane, reader: Target?, page: Target?) -> Target? {
        switch owner {
        case .reader: reader ?? page
        case .page: page ?? reader
        }
    }

    func pick<Target>(reader: Target?, page: Target?) -> Target? {
        Self.pick(owner: owner, reader: reader, page: page)
    }

    fileprivate func register(_ view: NSView, as pane: FindPane) {
        markers.removeAll { $0.view == nil || $0.view === view }
        markers.append(Marker(pane: pane, view: view))
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            MainActor.assumeIsolated { FindPaneTracker.shared.record(event) }
            return event
        }
    }

    fileprivate func unregister(_ view: NSView) {
        markers.removeAll { $0.view == nil || $0.view === view }
    }

    private func record(_ event: NSEvent) {
        guard let window = event.window ?? NSApp.keyWindow else { return }
        let point: CGPoint
        if event.type == .keyDown {
            guard let focused = window.firstResponder as? NSView, focused.window === window else { return }
            point = focused.convert(CGPoint(x: focused.bounds.midX, y: focused.bounds.midY), to: nil)
        } else {
            point = event.locationInWindow
        }
        let frames = markers.compactMap { marker -> (pane: FindPane, frame: CGRect)? in
            guard let view = marker.view, view.window === window else { return nil }
            return (marker.pane, view.convert(view.bounds, to: nil))
        }
        if let pane = Self.pane(at: point, in: frames), pane != owner { owner = pane }
    }
}

extension View {
    /// Marks this view's frame as a pane whose Find the menu prefers once the pane is clicked or focused.
    func findPane(_ pane: FindPane) -> some View {
        background(FindPaneMarker(pane: pane))
    }
}

private struct FindPaneMarker: NSViewRepresentable {
    let pane: FindPane

    func makeNSView(context: Context) -> MarkerView { MarkerView(pane: pane) }

    func updateNSView(_ view: MarkerView, context: Context) {
        guard view.pane != pane else { return }
        view.pane = pane
        if view.window != nil { FindPaneTracker.shared.register(view, as: pane) }
    }

    final class MarkerView: NSView {
        var pane: FindPane

        init(pane: FindPane) {
            self.pane = pane
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // Only marks a frame; clicks pass to the pane's own views.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { FindPaneTracker.shared.unregister(self) } else { FindPaneTracker.shared.register(self, as: pane) }
        }
    }
}
