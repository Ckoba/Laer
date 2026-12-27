import AppKit
import SwiftUI

extension View {
    /// Tells whether this view's window is in front: it has the keyboard and is not minimised, covered or on another Space.
    func onFrontWindowChange(_ changed: @escaping @MainActor (Bool) -> Void) -> some View {
        background(FrontWindowReader(changed: changed))
    }
}

private struct FrontWindowReader: NSViewRepresentable {
    let changed: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> FrontWindowView { FrontWindowView() }
    func updateNSView(_ view: FrontWindowView, context: Context) { view.changed = changed }
}

private final class FrontWindowView: NSView {
    var changed: (@MainActor (Bool) -> Void)?
    private var isFront = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
                center.addObserver(self, selector: #selector(update), name: name, object: window)
            }
        }
        // Not while SwiftUI is still placing the view.
        Task { [weak self] in self?.update() }
    }

    @objc private func update() {
        let isFront = window.map { $0.isKeyWindow && $0.occlusionState.contains(.visible) } ?? false
        guard isFront != self.isFront else { return }
        self.isFront = isFront
        changed?(isFront)
    }
}
