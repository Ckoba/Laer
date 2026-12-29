import AppKit
import SwiftUI

/// The screen beside the file panel. Both share the rounded container in the window.
struct ViewerSplit<Detail: View>: View {
    @Environment(AppModel.self) private var model
    var focusesDocument = false
    let sweep: ReaderSweepLayout
    var slide = SidebarSlide()
    var focus = ReaderFocusSlide()
    var courseFill = Color.stage
    var drag = ReaderDrag()
    var onRestingSplit: ((ReaderSweepLayout) -> Void)? = nil
    @ViewBuilder var detail: () -> Detail
    @State private var resting = RestingDetail()

    var body: some View {
        let hasFile = model.reader.item != nil
        // Build the document and its controls outside the changing layout. A step only gives them a new frame.
        let viewer = hasFile ? FileViewerHost(focusesDocument: focusesDocument) : nil
        let held = focus.isFocused ? resting.unfocused : nil
        GeometryReader { proxy in
            let sweep = layout()
            // Toggling the sidebar mid-slide must not reflow the course frame by frame.
            let detailLayoutWidth = sweep.isSliding ? resting.width ?? sweep.hiddenDetailLayoutWidth : sweep.hiddenDetailLayoutWidth
            let total = proxy.size.width
            let restingWidth = hasFile ? min(total, sweep.readerWidth) : 0
            let readerWidth = max(0, restingWidth - (drag.isHeld ? ReaderDrag.readying : 0))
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
                    // The course ends at the reader's edge, or at the window's. Hidden, it has no edge to follow.
                    .detailWidthSlide(
                        slide, width: held?.width ?? laidDetailWidth,
                        travel: preservesDetailLayout || focus.isFocused ? 0 : -slide.panelTravel,
                        readerTravel: preservesDetailLayout || focus.isFocused || !hasFile ? 0 : slide.panelTravel
                    )
                    .frame(height: held?.height, alignment: .topLeading)
                    .frame(width: focus.isFocused ? focus.courseWidth : visibleDetailWidth, height: proxy.size.height,
                           alignment: .topTrailing)
                    .clipShape(OpenTrailingEdge(room: preservesDetailLayout ? 0 : detailRoom(hasFile: hasFile)))
                    // The held course is shorter than focus mode's panel, and as the sidebar opens it leaves room before
                    // the reader's edge. Its own colour fills both.
                    .background { courseFill.padding(.trailing, hasFile ? -detailRoom(hasFile: true) : 0) }
                    // In focus mode the course rests just outside the window, where its slide out ends.
                    .frame(width: visibleDetailWidth, alignment: .topTrailing)
                    .focusSlide(focus, from: focus.readerEdge)
                    // It covers the reader's leading part until it has left.
                    .zIndex(focus.isFocused ? 1 : 0)
                    .contentShape(Rectangle())
                    .allowsHitTesting(visibleDetailWidth >= 1)
                    // Hiding alone left a clipped column's controls in the tree (a second Sign in at its position).
                    .accessibilityElement(children: visibleDetailWidth < 1 ? .ignore : .contain)
                    .accessibilityHidden(visibleDetailWidth < 1)
                if let viewer {
                    VStack(spacing: 0) {
                        if SessionCue.place(full: model.reader.isFull, focused: model.reader.isFocused,
                                            detailClosed: sweep.closesDetail) == .readerPanel,
                           let notice = model.sessionNotice {
                            SessionBanner(message: notice)
                        }
                        viewer
                            // The page is centred, so it moves half as far as the reader's edge.
                            .environment(\.readerSlide, slide)
                            .readerSlide(slide, travel: -slide.panelTravel / 2)
                    }
                        .frame(width: readerWidth)
                        .background(Color.readerStage)
                        .overlay(alignment: .leading) {
                            if !model.reader.isFocused {
                                ReaderResizeHandle(total: total, panel: restingWidth, drag: drag)
                            }
                        }
                        // The page settles past the reader's own edge as that edge moves in; the panel clips it.
                        .clipShape(OpenTrailingEdge(room: slide.panelTravel))
                        // The panel carries the reader along; beside a course its own edge moves less.
                        .readerSlide(slide, travel: slide.panelTravel)
                        .sidebarSlide(slide, travel: -slide.panelTravel)
                        // Half the way, so the page starts where it was: its column is centred in the wider reader.
                        .focusSlide(focus, from: focus.readerEdge / 2)
                        .anchorPreference(key: ReaderTitleBarBounds.self, value: .bounds) { [.reader: $0] }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onChange(of: CGSize(width: laidDetailWidth, height: proxy.size.height), initial: true) { _, size in
                if !focus.isFocused { resting.unfocused = size }
            }
            .onChange(of: sweep.hiddenDetailLayoutWidth, initial: true) { holdDetailWidth(sweep) }
            .onChange(of: sweep.isSliding) { holdDetailWidth(sweep) }
            .onChange(of: sweep.resting(full: model.reader.isFull), initial: true) { _, split in
                if !focus.isFocused { onRestingSplit?(split) }
            }
        }
    }

    /// Observe the drag here, so the sidebar, title bar and course keep their view trees as their frames move.
    private func layout() -> ReaderSweepLayout {
        var layout = sweep
        if layout.preferredReaderShare == nil { layout.preferredReaderShare = model.reader.share }
        return layout
    }

    /// How far the course reaches past its settled width as the sidebar opens.
    private func detailRoom(hasFile: Bool) -> CGFloat {
        guard slide.isExpanded, !focus.isFocused else { return 0 }
        return max(0, slide.panelTravel - (hasFile ? slide.readerTravel : 0))
    }

    private func holdDetailWidth(_ sweep: ReaderSweepLayout) {
        if !sweep.isSliding { resting.width = sweep.hiddenDetailLayoutWidth }
    }
}

/// The course's last layout sizes. Not observed: they are only read once a slide or focus mode has begun, and as view
/// state each step of a resize laid the whole window out a second time.
@MainActor private final class RestingDetail {
    /// The width when the reader last rested, held for the length of a slide.
    var width: CGFloat?
    /// The size outside focus mode, held while focus mode hides the course so it never reflows: a list that lays out
    /// again at another size loses its scroll place (Plans came back blank).
    var unfocused: CGSize?
}

/// A clip that lets its content run on past the trailing edge.
private struct OpenTrailingEdge: Shape {
    let room: CGFloat
    nonisolated func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width + room, height: rect.height))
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
struct ReaderSweepLayout: Equatable {
    /// Dragging within this distance of the far edge fills the available space.
    static let snapToFull: CGFloat = 200
    static let minimumReaderWidth: CGFloat = 320

    let windowWidth: CGFloat
    private(set) var sidebarWidth: CGFloat
    /// The reader's share of the split, where the person has chosen one.
    var preferredReaderShare: CGFloat?
    private(set) var progress: CGFloat
    /// The course column has nothing to show, so with no width chosen by dragging it closes and the reader takes
    /// the whole content area. The session cue then sits across the top of the reader (`SessionCue`).
    var detailIsEmpty = false
    /// The reader's usual share of the split, and so the course's usual width beside it.
    private static let usualReaderShare: CGFloat = 0.62

    var isSliding: Bool { progress > 0 && progress < 1 }
    private var splitWidth: CGFloat { max(0, windowWidth - sidebarWidth) }
    private var splitReaderWidth: CGFloat { Self.splitReaderWidth(in: splitWidth, preferredShare: preferredReaderShare, detailIsEmpty: detailIsEmpty) }
    var detailWidth: CGFloat { splitWidth - splitReaderWidth }
    /// An empty course column, with no width dragged, is closed: the reader fills the split.
    var closesDetail: Bool { detailIsEmpty && preferredReaderShare == nil }
    /// The width the course is laid out at while it is hidden, so closing it never reflows it.
    var hiddenDetailLayoutWidth: CGFloat { closesDetail ? splitWidth * (1 - Self.usualReaderShare) : detailWidth }
    var readerWidth: CGFloat {
        splitReaderWidth + (splitWidth - splitReaderWidth) * progress
    }

    /// The reader's leading edge in the window.
    var readerEdge: CGFloat { windowWidth - readerWidth }

    /// Focus starts at the resting edge, even if a maximise or restore is still on its way.
    func resting(full: Bool) -> Self {
        var layout = self
        layout.progress = full ? 1 : 0
        return layout
    }

    /// The same reader beside a sidebar of another width.
    func matchingSidebar(_ width: CGFloat) -> Self {
        var layout = self
        layout.sidebarWidth = width
        return layout
    }

    private static func splitReaderWidth(in total: CGFloat, preferredShare: CGFloat?, detailIsEmpty: Bool) -> CGFloat {
        let minimum = min(minimumReaderWidth, total)
        let maximum = max(minimum, total - (detailIsEmpty ? 0 : snapToFull))
        // An empty column closes, so the reader fills the split; a share chosen by dragging still wins.
        let share = preferredShare ?? (detailIsEmpty ? 1 : usualReaderShare)
        return min(max(total * share, minimum), maximum)
    }
}

extension Notification.Name {
    /// The divider beside the reader is held. Sent before the first change of width, which a list as costly to lay
    /// out as Plans has to know of in time.
    static let readerResizeWillStart = Self("LaerReaderResizeWillStart")
    static let readerResizeDidEnd = Self("LaerReaderResizeDidEnd")
}

/// The divider being dragged. The split alone observes it: as state of the window, taking the divider and letting it go each
/// built everything in the window again.
@MainActor @Observable final class ReaderDrag {
    /// How wide the reader was when the divider was first moved, nil while nobody drags it.
    @ObservationIgnored var startWidth: CGFloat?
    /// The pointer is down on the divider, moved yet or not.
    var isHeld = false
    /// The first step after a rest took four times as long as the next, with nothing of the window at hand in memory. So the
    /// press lays the window out, by far less than shows, and the first step finds it ready.
    static let readying: CGFloat = 0.001
}

/// The divider on the reader's leading edge. It owns its hover state, so hovering it redraws only the handle.
struct ReaderResizeHandle: View {
    /// The drag strip's width; the Pages hover targets keep clear of it on the leading side.
    nonisolated static let width: CGFloat = 10

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let total: CGFloat
    let panel: CGFloat
    let drag: ReaderDrag
    @State private var isOverHandle = false
    @GestureState private var isDragging = false
    @State private var steps = ReaderResizeSteps()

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
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($isDragging) { _, isDragging, transaction in
                        transaction.tracksVelocity = false
                        isDragging = true
                    }
                    .onChanged { value in
                        // A press that only trembles moves nothing.
                        guard isMoved(by: value) else { return }
                        steps.take(value.translation.width, drag(by:))
                    }
                    .onEnded { value in
                        if isMoved(by: value) { steps.finish(value.translation.width, drag(by:)) }
                        endDrag()
                    }
            )
            // A drag the system cancels has no end of its own; only its state goes back.
            .onChange(of: isDragging) { if isDragging { hold() } else { endDrag() } }
            // The file can close, or focus mode begin, with the divider still held.
            .onDisappear(perform: endDrag)
            .help("Drag the divider to resize the reader")
            .accessibilityElement()
            .accessibilityLabel("Resize file panel")
            .accessibilityValue("\(Int(panel.rounded())) points")
            .accessibilityHint("Swipe up or down to widen or narrow the file panel")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(by: Self.step)
                case .decrement: adjust(by: -Self.step)
                @unknown default: break
                }
            }
    }

    /// How far one VoiceOver step moves the divider, as at the sidebar's.
    private static let step: CGFloat = 24

    /// Stops where a drag would fill the window; Expand reader does that.
    private func adjust(by distance: CGFloat) {
        let widest = max(ReaderSweepLayout.minimumReaderWidth, total - ReaderSweepLayout.snapToFull)
        take(min(max(panel + distance, ReaderSweepLayout.minimumReaderWidth), widest))
        model.reader.isFull = false
    }

    /// Kept as a share of the split. It is of the width that is shown: one below the least would come out in a wider window
    /// as less than the person ever saw.
    private func take(_ width: CGFloat) {
        guard total > 0 else { return }
        model.reader.share = max(width, min(ReaderSweepLayout.minimumReaderWidth, total)) / total
    }

    private func isMoved(by value: DragGesture.Value) -> Bool {
        drag.startWidth != nil || hypot(value.translation.width, value.translation.height) >= 1
    }

    private func hold() {
        guard !drag.isHeld else { return }
        NotificationCenter.default.post(name: .readerResizeWillStart, object: nil)
        drag.isHeld = true
    }

    private func drag(by distance: CGFloat) {
        // A gesture has SwiftUI follow how fast all that can animate in the window moves, which laid the whole window out
        // again after each step. Nothing goes on moving when the divider is let go.
        var step = Transaction()
        step.tracksVelocity = false
        withTransaction(step) { resize(by: distance) }
    }

    private func resize(by distance: CGFloat) {
        hold()
        let start = drag.startWidth ?? panel
        drag.startWidth = start
        let width = start - distance
        let isFull = total - width < ReaderSweepLayout.snapToFull
        if !isFull { take(width) }
        model.reader.isFull = isFull
    }

    private func endDrag() {
        steps.stop()
        guard drag.isHeld else { return }
        drag.startWidth = nil
        drag.isHeld = false
        NotificationCenter.default.post(name: .readerResizeDidEnd, object: nil)
    }
}

/// Moves the divider once for each picture the screen shows, to where the pointer is by then. A mouse says where it is twice
/// as often as most screens draw, and each time laid the whole window out: every second picture came too late.
@MainActor final class ReaderResizeSteps {
    private var waiting: (distance: CGFloat, move: (CGFloat) -> Void)?
    /// Where the divider was last moved to.
    private var moved: CGFloat?
    private var link: CADisplayLink?

    func take(_ distance: CGFloat, _ move: @escaping (CGFloat) -> Void) {
        if link == nil, let screen = NSApp.currentEvent?.window?.screen ?? NSScreen.main {
            // The first one is seen at once.
            link = screen.displayLink(target: Frame { [weak self] in self?.takeLast() }, selector: #selector(Frame.next))
            link?.add(to: .main, forMode: .common)
            go(distance, move)
        } else if link == nil {
            go(distance, move)
        } else {
            waiting = (distance, move)
        }
    }

    func takeLast() {
        guard let waiting else { return }
        self.waiting = nil
        go(waiting.distance, waiting.move)
    }

    /// The divider ends where the pointer lets go, which may be further than the last place a drag told of.
    func finish(_ distance: CGFloat, _ move: (CGFloat) -> Void) {
        if distance != moved { go(distance, move) }
        stop()
    }

    private func go(_ distance: CGFloat, _ move: (CGFloat) -> Void) {
        moved = distance
        move(distance)
    }

    func stop() {
        waiting = nil
        moved = nil
        link?.invalidate()
        link = nil
    }

    /// The link keeps its target until it is stopped.
    private final class Frame: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func next() { action() }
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
    var window: NSWindow? { pane?.window }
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
