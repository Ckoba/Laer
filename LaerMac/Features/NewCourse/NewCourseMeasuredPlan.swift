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
        var files: [NewCourseFileRow.Room]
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
        let model: AppModel

        @MainActor var width: CGFloat { max((block.textWidth ?? NewCourseMetrics.planColumn) - inset, 0) }

        @MainActor var layout: Layout {
            Layout(
                shape: block.shape, width: width, typeSize: typeSize, locale: locale, scale: scale,
                expanded: slot.showsDescription && !block.entry.descriptionText.isEmpty,
                files: block.entry.elements.map {
                    NewCourseFileRow.Room(Resource(planElement: $0, courseId: nil).id, model: model)
                }
            )
        }

        @MainActor func height(in layout: Layout) -> CGFloat? {
            NewCourseRenders.note(.planHeight, item: String(block.entry.id))
            return NewCoursePlanHeight(
                block: block, width: layout.width, isExpanded: layout.expanded,
                lines: .shared(typeSize: typeSize, locale: locale, scale: scale), model: model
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
        return height
    }

    func stays(at width: CGFloat) -> Bool {
        guard height != nil, let layout, prepare(for: width) else { return false }
        guard let ready else { return true }
        return ready.height == height && ready.layout.shape == layout.shape
    }

    func prepare(for width: CGFloat) -> Bool {
        guard var question = last else { return true }
        if !question.block.showsSpine { question.block.textWidth = width }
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
    /// Without a width, which is the slot's.
    let block: NewCoursePlanBlock
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.displayScale) private var displayScale
    @Environment(\.plansScrollerInset) private var scrollerInset
    @Environment(AppModel.self) private var model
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
        var block = block
        block.textWidth = block.showsSpine ? nil : slot.width
        return .init(slot: slot, block: block, inset: block.showsSpine ? 0 : scrollerInset, typeSize: typeSize, locale: locale,
                     scale: displayScale, model: model)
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
            NewCoursePlanHost(slot: slot, block: question.block, staysDrawn: voiceOver)
                .padding(.horizontal, -block.sideReach)
                .padding(.vertical, -block.bleed)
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

extension NewCoursePlanBlock {
    /// How far a plan draws past its column on either side: its date in the margin, or the raised card's edge.
    var sideReach: CGFloat { showsSpine ? NewCourseMetrics.spineWidth + NewCourseMetrics.spineGap : bleed }
}

/// A plan with its controls, in a hosting view of its own while it is near the window.
private struct NewCoursePlanHost: NSViewRepresentable {
    let slot: NewCoursePlanSlot
    let block: NewCoursePlanBlock
    /// VoiceOver reads the whole course, not only what is near the window.
    let staysDrawn: Bool

    func makeNSView(context: Context) -> NewCoursePlanHostView { NewCoursePlanHostView() }

    func updateNSView(_ view: NewCoursePlanHostView, context: Context) {
        slot.views.add(view)
        view.show(block, in: context.environment, slot: slot, staysDrawn: staysDrawn)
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
        /// SwiftUI builds what VoiceOver reads once something asks for it, which each hosting view hears for itself.
        @Environment(\.accessibilityEnabled) private var isAccessible

        var body: some View {
            block
                .padding(.horizontal, block.sideReach)
                .padding(.vertical, block.bleed)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .environment(\.accessibilityEnabled, isAccessible)
                .environment(\.self, environment)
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
    private var host: Host?
    private let motion = NewCoursePlansMotion()
    /// What a scroll bar beside the list takes of the plan's width.
    private var inset: CGFloat = 0

    /// SwiftUI looks again for what is under the pointer whenever a hosting view moves on screen, in every drawn plan at
    /// every step of a scroll. A plan that has been drawn stands as it is while the list scrolls, and catches up after.
    fileprivate final class Host: NewCoursePlansHostingView<Root> {
        private(set) var drawnSize: CGSize?
        private(set) var isBehind = false

        override func layout() {
            if drawnSize == bounds.size, rootView.block.positions?.holdsStill == true, motion?.isPlaying != true {
                isBehind = true
                return
            }
            isBehind = false
            drawnSize = bounds.size
            super.layout()
        }
    }

    fileprivate var hasHost: Bool { host != nil }
    fileprivate var isDrawn: Bool { host?.drawnSize != nil }

    /// The plan it draws, or nil while it draws none.
    var drawnBlock: NewCoursePlanBlock? { isDrawn ? root?.block : nil }

    fileprivate func catchUp() { if let host, host.isBehind { host.needsLayout = true } }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeHost()
    }

    /// The plan has the width the list has for it, whether its row has been laid out for that yet or not. Its row may have
    /// been given a width and not have it: a plan placed by the two ran under the file beside it.
    fileprivate func placeHost() {
        guard let host else { return }
        let width = if let slot, let block = root?.block, !block.showsSpine {
            max(slot.shownWidth - inset, 0) + 2 * block.sideReach
        } else { bounds.width }
        let frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        if host.frame != frame { host.frame = frame }
    }

    fileprivate func show(_ block: NewCoursePlanBlock, in environment: EnvironmentValues, slot: NewCoursePlanSlot, staysDrawn: Bool) {
        self.slot = slot
        self.staysDrawn = staysDrawn
        inset = environment.plansScrollerInset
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
            let host = Host(rootView: root)
            host.motion = motion
            host.sizingOptions = []
            host.safeAreaRegions = []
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
