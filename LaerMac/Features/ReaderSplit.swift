import AppKit
import SwiftUI

/// The screen beside the file panel. Both share the rounded container in the window.
struct ViewerSplit<Detail: View>: View {
    @Environment(AppModel.self) private var model
    var focusesDocument = false
    let sweep: ReaderSweepLayout
    @Binding var dragStartWidth: CGFloat?
    var onToggleFull: () -> Void
    @ViewBuilder var detail: () -> Detail
    /// The course's layout width when the reader last rested, held for the length of a slide.
    @State private var restingDetailWidth: CGFloat?
    /// The course's layout size outside focus mode, held while focus mode hides it so it never reflows: a list
    /// that lays out again at another size loses its scroll place (Plans came back blank).
    @State private var unfocusedDetail: CGSize?
    @Environment(\.readerFocusProgress) private var focus

    var body: some View {
        let hasFile = model.viewerItem != nil
        // Toggling the sidebar mid-slide must not reflow the course frame by frame.
        let detailLayoutWidth = sweep.isSliding ? restingDetailWidth ?? sweep.hiddenDetailLayoutWidth : sweep.hiddenDetailLayoutWidth
        let held = focus > 0 ? unfocusedDetail : nil
        GeometryReader { proxy in
            let total = proxy.size.width
            let readerWidth = hasFile ? min(total, sweep.readerWidth) : 0
            let visibleDetailWidth = max(0, total - readerWidth)
            let preservesDetailLayout = hasFile && (sweep.progress > 0 || sweep.closesDetail)
            let laidDetailWidth = preservesDetailLayout ? detailLayoutWidth : visibleDetailWidth
            // While the reader grows, the course keeps its split layout and slides out to the left
            // with the reader's edge, behind the sidebar, rather than being covered or reflowed.
            HStack(spacing: 0) {
                detail()
                    .transaction(value: hasFile) { transaction in
                        // Reflow the page together when the reader opens or closes.
                        transaction.animation = nil
                    }
                    .frame(width: held?.width ?? laidDetailWidth, height: held?.height, alignment: .topLeading)
                    .frame(width: visibleDetailWidth, height: proxy.size.height, alignment: .topTrailing)
                    .clipped()
                    .contentShape(Rectangle())
                    .allowsHitTesting(visibleDetailWidth >= 1)
                    // Hiding alone left a clipped column's controls in the tree (a second Sign in at its position).
                    .accessibilityElement(children: visibleDetailWidth < 1 ? .ignore : .contain)
                    .accessibilityHidden(visibleDetailWidth < 1)
                if hasFile {
                    VStack(spacing: 0) {
                        if SessionCue.place(full: model.viewerIsFull, focused: model.readerIsFocused || focus > 0,
                                            detailClosed: sweep.closesDetail) == .readerPanel,
                           let notice = model.sessionNotice {
                            SessionBanner(message: notice, usesNewUI: true)
                        }
                        FileViewerHost(focusesDocument: focusesDocument, onToggleFull: onToggleFull)
                    }
                        .frame(width: readerWidth)
                        .background(Color.stage)
                        .overlay(alignment: .leading) {
                            if !model.readerIsFocused {
                                ReaderResizeHandle(total: total, panel: readerWidth, dragStartWidth: $dragStartWidth)
                            }
                        }
                        .clipped()
                        .anchorPreference(key: ReaderTitleBarBounds.self, value: .bounds) { [.reader: $0] }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onChange(of: CGSize(width: laidDetailWidth, height: proxy.size.height), initial: true) { _, size in
                if focus == 0 { unfocusedDetail = size }
            }
        }
        .onChange(of: sweep.hiddenDetailLayoutWidth, initial: true, holdDetailWidth)
        .onChange(of: sweep.isSliding, holdDetailWidth)
    }

    private func holdDetailWidth() {
        if !sweep.isSliding { restingDetailWidth = sweep.hiddenDetailLayoutWidth }
    }
}

/// Where the session notice's Sign in is offered, so a student always sees one and never two. The course pane
/// carries it unless something hides that pane: the reader filling the window (the sidebar takes over), or an
/// empty course column closed beside the reader (the reader's top edge takes over). Focus mode shows none.
enum SessionCue {
    case coursePane, readerPanel, sidebar

    static func place(full: Bool, focused: Bool, detailClosed: Bool) -> SessionCue? {
        if focused { return nil }
        // With the column already closed, expanding changes nothing beside the reader, so the cue stays put
        // rather than moving to the sidebar and shifting the page.
        if detailClosed { return .readerPanel }
        return full ? .sidebar : .coursePane
    }
}

/// Lays out the course at split size while the reader's leading edge pushes it out to the left.
/// The sidebar keeps its width throughout.
struct ReaderSweepLayout {
    /// Dragging within this distance of the far edge fills the available space.
    static let snapToFull: CGFloat = 200
    private static let minimumReaderWidth: CGFloat = 320

    let windowWidth: CGFloat
    private(set) var sidebarWidth: CGFloat
    let preferredReaderWidth: CGFloat?
    let progress: CGFloat
    /// The course column has nothing to show, so with no width chosen by dragging it closes and the reader takes
    /// the whole content area. The session cue then sits across the top of the reader (`SessionCue`).
    var detailIsEmpty = false
    /// The reader's usual share of the split, and so the course's usual width beside it.
    private static let usualReaderShare: CGFloat = 0.62

    var isSliding: Bool { progress > 0 && progress < 1 }
    private var splitWidth: CGFloat { max(0, windowWidth - sidebarWidth) }
    private var splitReaderWidth: CGFloat { Self.splitReaderWidth(in: splitWidth, preferred: preferredReaderWidth, detailIsEmpty: detailIsEmpty) }
    var detailWidth: CGFloat { splitWidth - splitReaderWidth }
    /// An empty course column, with no width dragged, is closed: the reader fills the split.
    var closesDetail: Bool { detailIsEmpty && preferredReaderWidth == nil }
    /// The width the course is laid out at while it is hidden, so closing it never reflows it.
    var hiddenDetailLayoutWidth: CGFloat { closesDetail ? splitWidth * (1 - Self.usualReaderShare) : detailWidth }
    var readerWidth: CGFloat {
        splitReaderWidth + (splitWidth - splitReaderWidth) * progress
    }

    /// The sidebar can animate independently of the reader.
    func matchingSidebar(_ width: CGFloat) -> Self {
        var layout = self
        layout.sidebarWidth = width
        return layout
    }

    private static func splitReaderWidth(in total: CGFloat, preferred: CGFloat?, detailIsEmpty: Bool) -> CGFloat {
        let minimum = min(minimumReaderWidth, total)
        let maximum = max(minimum, total - (detailIsEmpty ? 0 : snapToFull))
        // An empty column closes, so the reader fills the split; a dragged width still wins.
        let resting = detailIsEmpty ? total : total * usualReaderShare
        return min(max(preferred ?? resting, minimum), maximum)
    }
}

/// The divider on the reader's leading edge. It owns its hover state, so hovering it redraws only the handle.
struct ReaderResizeHandle: View {
    /// The drag strip's width; the Pages hover targets keep clear of it on the leading side.
    nonisolated static let width: CGFloat = 10

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let total: CGFloat
    let panel: CGFloat
    @Binding var dragStartWidth: CGFloat?
    @State private var isOverHandle = false

    var body: some View {
        // The line sits on the panel's own leading edge, so the strip and the page share it. No line when
        // the file fills the window; the drag still works over the same 10pt.
        Color.clear
            .frame(width: Self.width)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(total - panel < 1 ? Color.clear : (isOverHandle ? Color.borderStrong : Color.border))
                    .frame(width: 1)
            }
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.textFaint)
                    .frame(width: 3, height: 36)
                    .padding(.leading, Space.s2)
                    .opacity(isOverHandle ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    NSCursor.resizeLeftRight.set()
                    isOverHandle = true
                case .ended:
                    NSCursor.arrow.set()
                    withMotion(Motion.fast, reduceMotion: reduceMotion) { isOverHandle = false }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? panel
                        dragStartWidth = start
                        let width = start - value.translation.width
                        let isFull = total - width < ReaderSweepLayout.snapToFull
                        if !isFull { model.viewerWidth = width }
                        model.viewerIsFull = isFull
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
            .help("Drag the divider to resize the reader")
            .accessibilityLabel("Resize file panel")
    }
}

/// Samples the reader edge in window coordinates so the sidebar and course share its motion.
struct ReaderExpansion<Content: View>: View, Animatable {
    @Environment(\.readerExpansionSample) private var sample
    nonisolated var progress: CGFloat
    @ViewBuilder var content: (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        content(min(max(sample ?? progress, 0), 1))
    }
}

extension EnvironmentValues {
    /// Lets an offscreen render hold a particular frame of the reader sweep.
    @Entry var readerExpansionSample: CGFloat?
}

/// Keeps typing out of the course page while the maximised reader hides it. Maximising moves focus from a text
/// field outside the reader (the Plans search, say) to the document; restoring returns it, if nothing else took it
/// meanwhile. The reader's own Find field keeps focus.
@MainActor
final class ReaderFocusHandoff {
    fileprivate weak var pane: NSView?
    private weak var returnTarget: NSResponder?
    private weak var handedTo: NSResponder?

    func maximise(document: NSView?) {
        guard let window = pane?.window, let editor = window.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField, !(field is ReaderFindField.Field) else { return }
        returnTarget = field
        if let document, document.acceptsFirstResponder, window.makeFirstResponder(document) {
            handedTo = document
        } else if window.makeFirstResponder(nil) {
            handedTo = window
        }
    }

    func restore() {
        defer { returnTarget = nil; handedTo = nil }
        guard let window = pane?.window, let returnTarget, let handedTo, window.firstResponder === handedTo else { return }
        window.makeFirstResponder(returnTarget)
    }
}

/// An invisible view that gives a `ReaderFocusHandoff` the reader's window.
struct ReaderPaneProbe: NSViewRepresentable {
    let handoff: ReaderFocusHandoff

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { handoff.pane = view }
}
