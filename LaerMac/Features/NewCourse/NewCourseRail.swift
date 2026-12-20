import SwiftUI

/// The collapsed Plans overview: a thin rail of ticks, one per plan, at the far left of the course content
/// (owner, 7 Dec 2026). The tick under the pointer grows like a Dock icon, its neighbours a little less, and a
/// small preview of the plan floats beside it, over the content. A click on a
/// tick jumps to that plan; the button above the ticks opens the overview panel.
///
/// The rail keeps its own state, so the pointer moving along it redraws the rail and nothing else: the
/// list of plans does not read it.
struct NewCourseRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let courseId: Int
    let layout: NewCoursePlansLayout
    /// Read here, not passed in, so the plan in view changing redraws the rail alone.
    let positions: NewCoursePlanPositions
    let hue: NewUITokens.CourseColors
    let availableHeight: CGFloat
    let open: () -> Void
    let select: (Int) -> Void

    /// The plan whose tick the pointer is on.
    @State private var hovered: Int?

    init(
        courseId: Int, layout: NewCoursePlansLayout, positions: NewCoursePlanPositions, hue: NewUITokens.CourseColors,
        availableHeight: CGFloat, open: @escaping () -> Void, select: @escaping (Int) -> Void
    ) {
        self.courseId = courseId
        self.layout = layout
        self.positions = positions
        self.hue = hue
        self.availableHeight = availableHeight
        self.open = open
        self.select = select
        #if DEBUG
        _hovered = State(initialValue: Self.forcedHover)
        #endif
    }

    #if DEBUG
    /// A plan the rail starts out hovered on, so a snapshot can show the preview without a pointer.
    @MainActor static var forcedHover: Int?
    #endif

    private typealias Geometry = NewCourseRailGeometry
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var current: Int? {
        layout.markedPlanID(openFile: model.viewerItem?.id, courseId: courseId, inView: positions.current)
    }

    var body: some View {
        let marks = layout.railMarks
        // Centred in its room, the overview button with the ticks.
        let top = Geometry.railTop(ticksHeight: Geometry.contentHeight(of: marks, spacing: spacing(for: marks)), room: availableHeight)
        VStack(alignment: .leading, spacing: 0) {
            header
            ticks(marks)
        }
        .padding(.top, top)
        .frame(width: NewCourseMetrics.railWidth)
        .overlay(alignment: .topLeading) { preview(marks, railTop: top) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered == nil)
    }

    private var header: some View {
        NewHomeButton(radius: Radius.small, action: open) {
            Image(systemName: Symbol.overview)
                .font(.system(size: GlyphSize.control))
                .foregroundStyle(tokens.muted)
                .frame(width: NewCourseMetrics.railWidth, height: Size.controlSmall)
        }
        .padding(.top, Space.s2)
        .frame(height: Geometry.headerHeight, alignment: .top)
        .accessibilityLabel("Plan overview")
        .help("Plan overview")
        .accessibilityIdentifier("course.overview.rail")
    }

    // MARK: Ticks

    /// A long course's ticks close up to fit under the header instead of running off the window.
    private func spacing(for marks: [NewCourseRailMark]) -> CGFloat {
        Geometry.spacing(for: marks, fitting: max(availableHeight - Geometry.headerHeight, 0))
    }

    private func ticks(_ marks: [NewCourseRailMark]) -> some View {
        let spacing = spacing(for: marks)
        let falloffs = Geometry.falloffs(of: marks, hovered: hovered, spacing: spacing)
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(marks.enumerated()), id: \.offset) { index, mark in
                tick(mark, falloff: falloffs[index])
            }
        }
        .padding(.vertical, Geometry.inset)
        // Ticks grow towards the content, past the rail's own width.
        .frame(width: NewCourseMetrics.railWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let id = Geometry.planID(atY: location.y, marks: marks, spacing: spacing)
                if id != hovered { hovered = id }
            case .ended:
                if hovered != nil { hovered = nil }
            }
        }
        .gesture(SpatialTapGesture().onEnded { tap in
            if let id = Geometry.planID(atY: tap.location.y, marks: marks, spacing: spacing) { select(id) }
        })
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Jump to plan")
        .accessibilityValue(planTitle(current) ?? "")
        .accessibilityAdjustableAction { direction in step(direction, marks: marks) }
        .accessibilityIdentifier("course.overview.ticks")
    }

    @ViewBuilder private func tick(_ mark: NewCourseRailMark, falloff: CGFloat) -> some View {
        switch mark {
        case .tick(let id, let isPast):
            let isCurrent = id == current
            let _ = isCurrent ? NewCourseRenders.note(.currentMark) : ()
            let fill = isCurrent ? hue.hue : id == hovered ? tokens.text : isPast ? tokens.coursePastMuted : tokens.muted
            Capsule()
                .fill(fill)
                .frame(width: Geometry.width(isCurrent: isCurrent, falloff: falloff), height: Geometry.thickness(falloff: falloff))
                .frame(height: Geometry.tickHeight)
        case .now:
            Capsule().fill(tokens.now)
                .frame(width: Geometry.nowWidth, height: Geometry.drawnThickness(of: mark))
                .frame(height: Geometry.height(of: mark))
        case .gap:
            Color.clear.frame(height: Geometry.gapHeight)
        }
    }

    // MARK: Preview

    @ViewBuilder private func preview(_ marks: [NewCourseRailMark], railTop: CGFloat) -> some View {
        if let hovered,
           let entry = layout.entriesInOrder.first(where: { $0.id == hovered }),
           let centre = Geometry.center(of: hovered, marks: marks, spacing: spacing(for: marks)) {
            NewCourseRailPreviewPlacement(tickCenter: centre, railTop: railTop, available: availableHeight) {
                NewCourseRailPreviewCard(
                    content: NewCourseRailPreview(entry: entry, now: .now, timeZone: model.profileTimeZone ?? .current, locale: locale),
                    isCancelled: entry.isCancelled
                )
            }
            .padding(.leading, Geometry.widest + 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    // MARK: Accessibility

    private func planTitle(_ id: Int?) -> String? {
        guard let id else { return nil }
        return layout.entriesInOrder.first { $0.id == id }?.displayTitle
    }

    /// VoiceOver's adjust gesture moves through the plans and jumps to each.
    private func step(_ direction: AccessibilityAdjustmentDirection, marks: [NewCourseRailMark]) {
        let ids = marks.compactMap { mark -> Int? in
            if case .tick(let id, _) = mark { id } else { nil }
        }
        guard !ids.isEmpty else { return }
        let index = current.flatMap(ids.firstIndex(of:))
        switch direction {
        case .increment: select(ids[min((index ?? -1) + 1, ids.count - 1)])
        case .decrement: select(ids[max((index ?? ids.count) - 1, 0)])
        @unknown default: break
        }
    }
}

/// The floating preview beside a hovered tick: the plan's title in bold, when it takes place and two or
/// three lines of what it holds. Glass, as everything that floats over the cards.
struct NewCourseRailPreviewCard: View {
    @Environment(\.colorScheme) private var scheme

    let content: NewCourseRailPreview
    var isCancelled = false

    static let width: CGFloat = 232
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.popover, style: .continuous)
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(verbatim: content.title)
                .font(NewUITokens.font(.control, .semibold))
                .foregroundStyle(isCancelled ? tokens.muted : tokens.text)
                .lineLimit(2)
            if let when = content.when {
                Text(verbatim: when)
                    .font(NewUITokens.font(.caption))
                    .foregroundStyle(tokens.muted)
                    .lineLimit(1)
            }
            if !content.lines.isEmpty {
                // A note runs on over its three lines; each file keeps one.
                VStack(alignment: .leading, spacing: Space.s2) {
                    ForEach(Array((content.isNote ? [content.lines.joined(separator: "\n")] : content.lines).enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(NewUITokens.font(.caption))
                            .foregroundStyle(tokens.text)
                            .lineLimit(content.isNote ? NewCourseRailPreview.maxLines : 1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.top, Space.s4)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, Space.cardPad)
        .padding(.vertical, Space.s8)
        .frame(width: Self.width, alignment: .leading)
        // A light tint under the glass keeps the text legible over the plans scrolling beneath.
        .background(shape.fill(tokens.glassPanelTint))
        .newUIGlass(in: shape, edged: false)
        .overlay { shape.strokeBorder(tokens.glassHairline, lineWidth: 0.5) }
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 14, y: 6)
    }
}

/// Puts its one child level with a tick, kept inside the room the rail has. Placed by the child's own
/// height, so the preview never has to be measured first.
struct NewCourseRailPreviewPlacement: Layout {
    var tickCenter: CGFloat
    var railTop: CGFloat
    var available: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(.unspecified) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(.unspecified)
        let top = NewCourseRailGeometry.previewTop(tickCenter: tickCenter, previewHeight: size.height, available: available, railTop: railTop)
        subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), proposal: ProposedViewSize(size))
    }
}
