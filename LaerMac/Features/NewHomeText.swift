import AppKit
import SwiftUI

/// AppKit selection colors scoped to the redesigned Home, including its field editor.
struct NewHomeSelectableText: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    let text: String

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.focusRingType = .none
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let tokens = NewUITokens(scheme: scheme)
        if view.string != text { view.string = text }
        view.font = NewUITokens.nativeFont(.content)
        view.textColor = NSColor(tokens.text)
        view.selectedTextAttributes = [.backgroundColor: NSColor(tokens.selection)]
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NewUITokens.nativeFont(.content)]
        )
        return CGSize(width: width, height: ceil(bounds.height) + 2)
    }
}
