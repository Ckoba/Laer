import SwiftUI

/// Moves a view while it is drawn and never lays it out again. The layout settles in one pass; the view then travels
/// from where it was to where it now is. The sidebar and focus mode move the PDF this way, because PDFKit is too slow to
/// reflow it on every frame.
struct RenderSlide: GeometryEffect {
    /// The animated sample, which reaches `target` when the slide ends.
    nonisolated var progress: CGFloat
    let target: CGFloat
    /// How far the view's settled place moves as progress goes from 0 to 1.
    let travel: CGFloat
    var axis: Axis = .horizontal

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    nonisolated var offset: CGFloat { travel * (progress - target) }

    nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: axis == .horizontal ? offset : 0,
                                              y: axis == .vertical ? offset : 0))
    }
}

/// Passes the sample of a slide to the few small views that need it, such as a mask or a sidebar row's reveal.
struct SlideSample<Content: View>: View, Animatable {
    nonisolated var progress: CGFloat
    /// Off where the sample is a place that may lie anywhere (`SidebarSlide.readerPlace`).
    var isFraction = true
    @ViewBuilder var content: (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        // Each sample already places what it draws.
        content(isFraction ? min(max(progress, 0), 1) : progress).transaction(value: progress) { $0.animation = nil }
    }
}

/// The sidebar toggle, as everything that follows its edge needs it.
struct SidebarSlide: Equatable {
    var isExpanded = true
    /// How far the panel's leading edge moves, and how far the reader's does: beside a course it moves less.
    var panelTravel: CGFloat = 0
    var readerTravel: CGFloat = 0
    /// Where the reader's leading edge rests, in panel travels counted on from toggle to toggle. What follows the reader
    /// slides to this. A reader whose width was fixed by dragging does not move with the sidebar, so its place stays, and
    /// a slide it was still on goes on to its end when the sidebar turns back.
    var readerPlace: CGFloat = 0
    /// Focus mode hides the sidebar, so changing it then starts no slide.
    private(set) var snaps = false

    /// An offscreen render can hold the slide between its two layouts.
    var sample: CGFloat?
    var target: CGFloat { isExpanded ? 1 : 0 }
    var progress: CGFloat { sample ?? target }
    /// The same for the reader, whose place is not a fraction.
    var readerSample: CGFloat?
    var readerProgress: CGFloat { readerSample ?? readerPlace }
    @MainActor var animation: Animation? {
        if snaps { return nil }
        return isExpanded ? Motion.sidebarExpand : Motion.sidebarCollapse
    }

    /// A slide already under way when focus mode slides in finishes beneath it, so the page goes on from where it was
    /// drawn. When focus mode snaps in, the slide is dropped and the page is in place at once.
    func during(_ focus: ReaderFocusSlide) -> Self {
        guard focus.isFocused else { return self }
        var slide = self
        slide.snaps = true
        if !focus.slides {
            slide.panelTravel = 0
            slide.readerTravel = 0
        }
        return slide
    }
}

/// The sidebar's last toggle: the layout its slide began in, which holds even if the divider is dragged on the way.
struct SidebarChange {
    let isExpanded: Bool
    let layout: ReaderSweepLayout
    let readerPlace: CGFloat

    /// The toggle the sidebar is at now, `last` or a new one from `resting`.
    /// - Parameter widths: The sidebar's, collapsed and expanded.
    static func following(
        _ last: SidebarChange?, isExpanded: Bool, resting: ReaderSweepLayout, widths: ClosedRange<CGFloat>
    ) -> SidebarChange {
        if let last, last.isExpanded == isExpanded { return last }
        let way = readerTravel(in: resting, widths) / (widths.upperBound - widths.lowerBound)
        return SidebarChange(isExpanded: isExpanded, layout: resting, readerPlace: (last?.readerPlace ?? 0) + (isExpanded ? way : -way))
    }

    func slide(widths: ClosedRange<CGFloat>) -> SidebarSlide {
        SidebarSlide(
            isExpanded: isExpanded, panelTravel: widths.upperBound - widths.lowerBound,
            readerTravel: Self.readerTravel(in: layout, widths), readerPlace: readerPlace
        )
    }

    private static func readerTravel(in layout: ReaderSweepLayout, _ widths: ClosedRange<CGFloat>) -> CGFloat {
        layout.matchingSidebar(widths.upperBound).readerEdge - layout.matchingSidebar(widths.lowerBound).readerEdge
    }
}

/// Where the reader and the course were when focus mode began.
struct ReaderFocusSlide: Equatable {
    var isFocused = false
    /// Entered from the reader's own control. A key or a menu command snaps, and so does leaving.
    var slides = false
    /// The reader's leading edge in the window before focus mode.
    var readerEdge: CGFloat = 0
    var sidebarWidth: CGFloat = 0

    var progress: CGFloat { isFocused ? 1 : 0 }
    @MainActor var animation: Animation? { isFocused && slides ? Motion.sidebarCollapse : nil }
    /// The course's visible width before focus mode, 0 when the reader hid it.
    var courseWidth: CGFloat { max(0, readerEdge - sidebarWidth) }
}

/// Animates one effect and nothing else. `animation(_:value:)` around a view also animates the view's own place in its
/// parent, so the layout's move would add to the slide and the page would start twice as far away.
private struct EffectMotion<Effect: ViewModifier>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation?
    let effect: Effect

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation) { $0.modifier(effect) }
    }
}

/// How one pane of the reader follows the sidebar. The reader's content travels half as far as the reader's leading
/// edge, which keeps a centred page centred; what belongs to one of the pane's edges makes up the difference.
/// The travels are those of a reader that moves as far as the panel: times the way to `readerPlace`, they are the rest.
struct ReaderPaneSlide: Equatable {
    var slide = SidebarSlide()
    var leadingTravel: CGFloat = 0
    var trailingTravel: CGFloat = 0

    /// - Parameter pane: The pane's leading and trailing edges as fractions of the reader's width.
    init(slide: SidebarSlide = SidebarSlide(), pane: ClosedRange<CGFloat> = 0...1) {
        self.slide = slide
        leadingTravel = slide.panelTravel * (0.5 - pane.lowerBound)
        trailingTravel = slide.panelTravel * (0.5 - pane.upperBound)
    }
}

extension EnvironmentValues {
    @Entry var readerSlide = SidebarSlide()
    @Entry var readerPaneSlide = ReaderPaneSlide()
}

private struct ReaderEdgeSlide: ViewModifier {
    @Environment(\.readerPaneSlide) private var pane
    let edge: HorizontalEdge

    func body(content: Content) -> some View {
        content.readerSlide(pane.slide, travel: edge == .leading ? pane.leadingTravel : pane.trailingTravel)
    }
}

/// Lays the page beside the sidebar out at its width on the way. What sits at its trailing edge, or in its middle, is
/// then where that width puts it, which sliding the settled page cannot do. Only the PDF is too slow for this.
private struct DetailWidthSlide: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    let slide: SidebarSlide
    let width: CGFloat
    let travel: CGFloat
    let readerTravel: CGFloat

    func body(content: Content) -> some View {
        let settled = content.transaction(value: slide.isExpanded) { $0.animation = nil }
        SlideSample(progress: slide.progress) { sample in
            SlideSample(progress: slide.readerProgress, isFraction: false) { place in
                let rest = travel * (sample - slide.target) + readerTravel * (place - slide.readerPlace)
                settled
                    .frame(width: Self.width(settled: width, rest: rest, scale: displayScale), alignment: .topLeading)
                    .clipped()
            }
            .motion(slide.animation, value: slide.isExpanded)
        }
        .motion(slide.animation, value: slide.isExpanded)
        .frame(width: width, alignment: .topLeading)
    }

    /// The width on the way, in whole pixels from the settled one. The slide's end takes as many samples as its way, all
    /// within a pixel, and each laid the whole page out again for nothing that shows.
    static func width(settled: CGFloat, rest: CGFloat, scale: CGFloat) -> CGFloat {
        max(0, settled + (rest * scale).rounded() / scale)
    }
}

private struct Fade: ViewModifier {
    let opacity: CGFloat
    func body(content: Content) -> some View { content.opacity(opacity) }
}

extension View {
    func sidebarSlide(_ slide: SidebarSlide, travel: CGFloat) -> some View {
        modifier(EffectMotion(
            animation: slide.animation,
            effect: RenderSlide(progress: slide.progress, target: slide.target, travel: travel).ignoredByLayout()
        ))
    }

    /// Slides with the reader's leading edge.
    /// - Parameter travel: How far the view goes while that edge goes as far as the panel does.
    func readerSlide(_ slide: SidebarSlide, travel: CGFloat) -> some View {
        modifier(EffectMotion(
            animation: slide.animation,
            effect: RenderSlide(progress: slide.readerProgress, target: slide.readerPlace, travel: travel).ignoredByLayout()
        ))
    }

    /// Keeps a control with its edge of the reader's pane while the sidebar slides.
    func followsReaderEdge(_ edge: HorizontalEdge) -> some View { modifier(ReaderEdgeSlide(edge: edge)) }

    /// Gives the page beside the sidebar the width between its two moving edges.
    /// - Parameter travel: How much the page widens as the sidebar opens; negative when it narrows.
    /// - Parameter readerTravel: How much it widens while the reader's edge goes as far as the panel does.
    func detailWidthSlide(_ slide: SidebarSlide, width: CGFloat, travel: CGFloat, readerTravel: CGFloat = 0) -> some View {
        modifier(DetailWidthSlide(slide: slide, width: width, travel: travel, readerTravel: readerTravel))
    }

    /// Starts `distance` from its settled place as focus mode slides in, and rests there otherwise.
    func focusSlide(_ slide: ReaderFocusSlide, from distance: CGFloat, axis: Axis = .horizontal) -> some View {
        modifier(EffectMotion(
            animation: slide.animation,
            effect: RenderSlide(progress: slide.progress, target: slide.progress,
                                travel: slide.isFocused ? -distance : 0, axis: axis).ignoredByLayout()
        ))
    }

    /// Fades out as focus mode slides in.
    func focusFade(_ slide: ReaderFocusSlide) -> some View {
        modifier(EffectMotion(animation: slide.animation, effect: Fade(opacity: 1 - slide.progress)))
    }
}
