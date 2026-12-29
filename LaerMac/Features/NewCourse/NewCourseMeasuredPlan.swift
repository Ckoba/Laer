import AppKit
import LaerCore
import SwiftUI

@MainActor @Observable final class NewCoursePlanSlot {
    var showsDescription = false
    /// The width of the plan's text. A plan far from the window keeps its last one, and its height with it, while the
    /// list's width changes; only the rows whose width changes are laid out.
    private(set) var width: CGFloat
    /// The same, for the list to look at while it hands a new width on: SwiftUI takes what is read there for something the
    /// window depends on, and laid the whole window out again for each plan's new width.
    @ObservationIgnored private var taken: CGFloat
    /// The list's width now, which the plan has yet to take.
    @ObservationIgnored private var nextWidth: CGFloat?
    /// The plan is drawn at the list's width already. Its row has yet to take it, which is all that is left to do: the
    /// height stays the same.
    @ObservationIgnored private(set) var isAhead = false
    /// The plan stands far from the window and keeps the height it had before the list was resized.
    var keepsHeight: Bool { nextWidth != nil && !isAhead }
    /// The plan's row in the list has yet to take the list's width.
    var rowWaits: Bool { nextWidth != nil }
    /// The width the plan is drawn at.
    fileprivate var shownWidth: CGFloat { isAhead ? nextWidth ?? taken : taken }

    init(width: CGFloat = 0) { (self.width, taken) = (width, width) }

    func resize(to width: CGFloat, keepsHeight: Bool) {
        let shown = shownWidth
        nextWidth = keepsHeight && width != taken ? width : nil
        isAhead = false
        if !keepsHeight, width != taken { (self.width, taken) = (width, width) }
        // Drawn ahead of its row, it goes back with nothing left for the row to take.
        if shownWidth != shown { views.allObjects.forEach { $0.placeHost() } }
    }

    func takeWidth() {
        if let nextWidth { resize(to: nextWidth, keepsHeight: false) }
    }

    /// Draws the plan at another width and leaves its row, and with it the whole list, as it is. False where the plan would
    /// take another height or size of type, or where only laying it out can tell.
    func follow(_ width: CGFloat) -> Bool {
        guard width != taken, hasView, height?.stays(at: width) == true else { return false }
        (nextWidth, isAhead) = (width, true)
        views.allObjects.forEach { $0.placeHost() }
        return true
    }

    /// Where the rows of the plan's files stand in it, once drawn.
    @ObservationIgnored var rows: [String: ClosedRange<CGFloat>] = [:]

    /// The height of the plan's row, which goes with the row.
    @ObservationIgnored fileprivate weak var height: NewCoursePlanRowHeight?

    /// Works out the height the plan takes once it no longer keeps its last one. False where only laying it out can tell.
    func prepareHeight() -> Bool { nextWidth.map { height?.prepare(for: $0) ?? true } ?? true }
    /// Whether the plan's controls are drawn. The list never reads this: it is told to the plan's own view, so a plan
    /// coming near the window lays out nothing else.
    @ObservationIgnored var nearby = false { didSet { if nearby != oldValue { views.allObjects.forEach { $0.update() } } } }
    /// More than one while a plan folded away is still fading and its topic is opened again.
    @ObservationIgnored fileprivate let views = NSHashTable<NewCoursePlanHostView>.weakObjects()

    /// The plan has been laid out in its view, not only asked for.
    var isDrawn: Bool { views.allObjects.contains(where: \.isDrawn) }

    /// Drawn or not yet, it has a view of its own, which is laid out again for a new width.
    var hasView: Bool { views.allObjects.contains(where: \.hasHost) }

    /// The list came to rest: what changed in the plan while it scrolled is drawn now.
    func catchUp() { views.allObjects.forEach { $0.catchUp() } }
}

/// The latest height worked out for a plan's row, kept with the row: nil where the plan has to be laid out for it.
@MainActor private final class NewCoursePlanRowHeight {
    struct Layout: Equatable {
        var shape: NewCoursePlanBlock.Shape
        var width: CGFloat
        var typeSize: DynamicTypeSize
        var locale: Locale
        /// The screen's: a window moved to another one has other pixels to fill.
        var scale: CGFloat
        var expanded: Bool
    }

    /// What the height follows from. It holds no view: a view holds this object, which would then never go.
    struct Question {
        let slot: NewCoursePlanSlot
        var block: NewCoursePlanBlock
        /// What a scroll bar beside the list takes of the width.
        let inset: CGFloat
        let typeSize: DynamicTypeSize
        let locale: Locale
        let scale: CGFloat

        /// Asked of the slot, for a plan drawn at a width its row has yet to take.
        @MainActor init(slot: NewCoursePlanSlot, block: NewCoursePlanBlock, inset: CGFloat, typeSize: DynamicTypeSize, locale: Locale, scale: CGFloat) {
            (self.slot, self.block, self.inset, self.typeSize, self.locale, self.scale) = (slot, block, inset, typeSize, locale, scale)
            take(slot.width)
        }

        mutating func take(_ width: CGFloat) { block.textWidth = max(width - inset, 0) }

        @MainActor var width: CGFloat { block.textWidth }

        @MainActor var layout: Layout {
            // The card's edge changes no height, so a resize past the point where it moves asks for none again.
            var shape = block.shape
            shape.isSlim = false
            return Layout(
                shape: shape, width: width, typeSize: typeSize, locale: locale, scale: scale,
                expanded: slot.showsDescription && !block.entry.descriptionText.isEmpty
            )
        }

        @MainActor func height(in layout: Layout) -> CGFloat? {
            NewCourseRenders.note(.planHeight, item: String(block.entry.id))
            return NewCoursePlanHeight(
                block: block, width: layout.width, isExpanded: layout.expanded,
                lines: .shared(typeSize: typeSize, locale: locale, scale: scale)
            ).value
        }
    }

    private var layout: Layout?
    private var height: CGFloat?
    private var last: Question?
    /// The height at the list's width now, found before the plan stops keeping the earlier one.
    private var ready: (layout: Layout, height: CGFloat?)?

    func value(for question: Question) -> CGFloat? {
        question.slot.height = self
        last = question
        let layout = question.layout
        guard self.layout != layout else { return height }
        height = if let ready, ready.layout == layout { ready.height } else { question.height(in: layout) }
        self.layout = layout
        ready = nil
        same = nil
        return height
    }

    /// Widths between which the row is known to stay as it is. A wider plan never takes more lines, nor fewer files beside one
    /// another, so what is the same at two widths is the same between them.
    private var same: ClosedRange<CGFloat>?
    /// How far ahead of a resize the next width is looked at: a few steps, which then ask for no height.
    private static let ahead: CGFloat = 48

    func stays(at width: CGFloat) -> Bool {
        if same?.contains(width) == true { return true }
        guard isSame(at: width) else { return false }
        let from = same.map { width > $0.upperBound ? $0.upperBound : $0.lowerBound } ?? layout?.width ?? width
        let next = width + (width < from ? -Self.ahead : Self.ahead)
        same = next > 0 && isSame(at: next) ? min(width, next)...max(width, next) : nil
        return true
    }

    private func isSame(at width: CGFloat) -> Bool {
        guard height != nil, let layout, prepare(for: width) else { return false }
        guard let ready else { return true }
        return ready.height == height && ready.layout.shape == layout.shape
    }

    func prepare(for width: CGFloat) -> Bool {
        guard var question = last else { return true }
        question.take(width)
        let next = question.layout
        if next == layout {
            ready = nil
            return height != nil
        }
        if ready?.layout != next { ready = (next, question.height(in: next)) }
        return ready?.height != nil
    }
}

/// The list holds only each plan's height, worked out from its texts (`NewCoursePlanHeight`) or, where that is not certain,
/// measured once at the column's width; the plan itself is drawn over that room
/// in a view of its own (`NewCoursePlanHost`). In the list's own view, every plan that came near the window made SwiftUI
/// lay out the whole course again, about 10 ms at every other frame of an ordinary scroll (measured 23 Dec 2026; owner:
/// "it stutters and doesnt scroll freely").
struct NewCourseMeasuredPlan: View {
    let slot: NewCoursePlanSlot
    /// The column has its full width and stands in the pane's middle, clear of a scroll bar.
    let isCentred: Bool
    /// Its width is the slot's.
    let block: NewCoursePlanBlock
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.displayScale) private var displayScale
    @Environment(\.plansScrollerInset) private var scrollerInset
    @State private var measurement: Measurement?
    @State private var worked = NewCoursePlanRowHeight()

    private struct Measurement: Equatable {
        var layout: NewCoursePlanRowHeight.Layout
        var size: CGSize

        /// Whether it was taken at the width it is kept for, give or take the rounding to the screen's pixels: while the
        /// list is resized, a plan is first laid out for its new width in the column's last one.
        func holds(for layout: NewCoursePlanRowHeight.Layout) -> Bool { self.layout == layout && abs(size.width - layout.width) < 1 }
    }

    private var question: NewCoursePlanRowHeight.Question {
        .init(slot: slot, block: block, inset: isCentred ? 0 : scrollerInset, typeSize: typeSize, locale: locale, scale: displayScale)
    }

    var body: some View {
        // Plans near the window wrap as its edge is dragged. Distant ones keep their last width and height through the drag
        // and find the new one once, at the final width.
        let question = question
        let height = worked.value(for: question)
        // A stack, not a group: a group would give each branch an overlay, and the plan a new view, of its own.
        ZStack {
            if let height {
                Color.clear.frame(height: height)
            } else if let measurement, measurement.holds(for: question.layout) {
                Color.clear.frame(height: measurement.size.height)
            } else {
                let layout = question.layout
                // As tall as it wants: the list may still offer its last height, and a file's row gives way to one too small.
                // Until its size is told, the row is as tall as this copy, so the copy itself is rounded.
                WholePixels(scale: displayScale) { question.block.measuringOnly.fixedSize(horizontal: false, vertical: true) }
                    .hidden()
                    .onGeometryChange(for: Measurement.self) { proxy in
                        Measurement(layout: layout, size: proxy.size)
                    } action: { measurement = $0 }
            }
        }
        .frame(width: question.width)
        .accessibilityHidden(true)
        .overlay {
            NewCoursePlanHost(slot: slot, block: question.block, inset: question.inset, staysDrawn: voiceOver)
                .padding(.leading, -block.leadingReach)
                .padding(.trailing, -block.trailingReach)
                .padding(.vertical, -NewCoursePlanLook.bleed)
        }
    }
}

/// As tall as its content, rounded up as `NewCoursePlanHeight` rounds.
private struct WholePixels: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: NewCoursePlanHeight.wholePixels(size.height, scale: scale))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}

extension EnvironmentValues {
    /// Width taken from the Plans list's document by a visible legacy vertical scroll bar.
    @Entry var plansScrollerInset: CGFloat = 0
}

/// A plan with its controls, in a hosting view of its own while it is near the window.
private struct NewCoursePlanHost: NSViewRepresentable {
    let slot: NewCoursePlanSlot
    let block: NewCoursePlanBlock
    /// What a scroll bar beside the list takes of the plan's width.
    let inset: CGFloat
    /// VoiceOver reads the whole course, not only what is near the window.
    let staysDrawn: Bool

    func makeNSView(context: Context) -> NewCoursePlanHostView { NewCoursePlanHostView() }

    func updateNSView(_ view: NewCoursePlanHostView, context: Context) {
        slot.views.add(view)
        view.show(block, in: context.environment, slot: slot, inset: inset, staysDrawn: staysDrawn)
    }

    /// The room it is given. AppKit's own answer comes from a round of constraints for each plan.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NewCoursePlanHostView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class NewCoursePlanHostView: NSView {
    fileprivate struct Root: View {
        let block: NewCoursePlanBlock
        let environment: EnvironmentValues
        let motion: NewCoursePlansMotion

        var body: some View {
            block
                .padding(.leading, block.leadingReach)
                .padding(.trailing, block.trailingReach)
                .padding(.vertical, NewCoursePlanLook.bleed)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .modifier(NewCoursePlansSurroundings(environment: environment))
                .reportsMotion(to: motion)
        }
    }

    /// What a plan's drawing depends on. The list hands its plans on whenever it redraws; one that is the same is left alone.
    private struct Key: Equatable {
        var shape: NewCoursePlanBlock.Shape
        var surroundings: NewCoursePlansSurroundingsKey
    }

    private weak var slot: NewCoursePlanSlot?
    private var root: Root?
    private var key: Key?
    private var staysDrawn = false
    private var host: NewCoursePlansHostingView<Root>?
    private let motion = NewCoursePlansMotion()
    private var inset: CGFloat = 0

    fileprivate var hasHost: Bool { host != nil }
    fileprivate var isDrawn: Bool { host?.laidSize != nil }

    /// The plan it draws, or nil while it draws none.
    var drawnBlock: NewCoursePlanBlock? { isDrawn ? root?.block : nil }

    fileprivate func catchUp() { host?.catchUp() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeHost()
    }

    /// The plan has the width the list has for it, whether its row has been laid out for that yet or not. Its row may have
    /// been given a width and not have it: a plan placed by the two ran under the file beside it.
    fileprivate func placeHost() {
        guard let host else { return }
        let width = if let slot, let block = root?.block {
            max(slot.shownWidth - inset, 0) + block.leadingReach + block.trailingReach
        } else { bounds.width }
        let frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        if host.frame != frame { host.frame = frame }
    }

    fileprivate func show(_ block: NewCoursePlanBlock, in environment: EnvironmentValues, slot: NewCoursePlanSlot, inset: CGFloat, staysDrawn: Bool) {
        self.slot = slot
        self.staysDrawn = staysDrawn
        self.inset = inset
        let key = Key(shape: block.shape, surroundings: .init(environment))
        if key != self.key {
            self.key = key
            let root = Root(block: block, environment: environment, motion: motion)
            self.root = root
            host?.rootView = root
        }
        update()
    }

    /// Draws the plan or lets it go. One the keyboard is in stays.
    fileprivate func update() {
        if staysDrawn || slot?.nearby == true {
            guard host == nil, let root else { return }
            let host = NewCoursePlansHostingView(rootView: root)
            host.positions = root.block.positions
            host.motion = motion
            self.host = host
            placeHost()
            addSubview(host)
        } else if let host, (window?.firstResponder as? NSView)?.isDescendant(of: host) != true {
            host.removeFromSuperview()
            self.host = nil
        }
    }
}

/// What a view of its own in the Plans list depends on in the list's surroundings.
struct NewCoursePlansSurroundingsKey: Equatable {
    var scheme: ColorScheme
    var contrast: ColorSchemeContrast
    var typeSize: DynamicTypeSize
    var locale: Locale
    var timeZone: TimeZone
    var direction: LayoutDirection
    var displayScale: CGFloat
    var reduceMotion: Bool
    var voiceOver: Bool
    var isEnabled: Bool
    var isTabActive: Bool

    init(_ environment: EnvironmentValues) {
        scheme = environment.colorScheme
        contrast = environment.colorSchemeContrast
        typeSize = environment.dynamicTypeSize
        locale = environment.locale
        timeZone = environment.timeZone
        direction = environment.layoutDirection
        displayScale = environment.displayScale
        reduceMotion = environment.accessibilityReduceMotion
        voiceOver = environment.accessibilityVoiceOverEnabled
        isEnabled = environment.isEnabled
        isTabActive = environment.courseTabActive
    }
}
