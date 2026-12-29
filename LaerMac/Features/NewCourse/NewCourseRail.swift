import SwiftUI

/// A thin rail of ticks, one per plan, at the far left of the course content (owner, 7 Dec 2026): where in the course the
/// list stands, and a click from any other place in it. The plans on screen have full ink and the next one is longer. The
/// tick under the pointer grows like a Dock icon, its neighbours a little less, and a small preview of the plan floats
/// beside it, over the content.
///
/// The rail keeps its own state, so the pointer moving along it redraws the rail and nothing else: the
/// list of plans does not read it.
struct NewCourseRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    let layout: NewCoursePlansLayout
    let marks: [NewCourseRailMark]
    /// Read here, not passed in, so the plan in view changing redraws the rail alone.
    let positions: NewCoursePlanPositions
    let hue: NewUITokens.CourseColors
    let availableHeight: CGFloat
    let select: (Int) -> Void

    /// The plan whose tick the pointer is on.
    @State private var hovered: Int?

    init(
        layout: NewCoursePlansLayout, marks: [NewCourseRailMark], positions: NewCoursePlanPositions, hue: NewUITokens.CourseColors,
        availableHeight: CGFloat, select: @escaping (Int) -> Void
    ) {
        self.layout = layout
        self.marks = marks
        self.positions = positions
        self.hue = hue
        self.availableHeight = availableHeight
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
        layout.markedPlanID(openFile: model.reader.item?.id, inView: positions.current)
    }

    var body: some View {
        // The ticks are centred in their room.
        let top = Geometry.railTop(ticksHeight: Geometry.contentHeight(of: marks, spacing: spacing(for: marks)), room: availableHeight)
        ticks(marks)
        .padding(.top, top)
        .frame(width: Geometry.railWidth)
        .overlay(alignment: .topLeading) { preview(marks, railTop: top) }
        .motion(Motion.fast, value: hovered == nil)
    }

    // MARK: Ticks

    /// A long course's ticks close up to fit under the header instead of running off the window.
    private func spacing(for marks: [NewCourseRailMark]) -> CGFloat {
        Geometry.spacing(for: marks, fitting: max(availableHeight, 0))
    }

    private func ticks(_ marks: [NewCourseRailMark]) -> some View {
        let spacing = spacing(for: marks)
        let falloffs = Geometry.falloffs(of: marks, hovered: hovered, spacing: spacing)
        let marked = current, shown = positions.onScreen
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(marks.enumerated()), id: \.offset) { index, mark in
                tick(mark, falloff: falloffs[index], current: marked, onScreen: shown)
            }
        }
        .padding(.vertical, Geometry.inset)
        // Ticks grow towards the content, past the rail's own width.
        .padding(.leading, Geometry.leadingInset)
        .frame(width: Geometry.railWidth, alignment: .leading)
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
        .motion(Motion.fast, value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Jump to plan")
        .accessibilityValue(planTitle(positions.current) ?? "")
        .accessibilityAdjustableAction { direction in step(direction, marks: marks) }
        .accessibilityIdentifier("course.plans.ticks")
    }

    @ViewBuilder private func tick(_ mark: NewCourseRailMark, falloff: CGFloat, current: Int?, onScreen: Set<Int>) -> some View {
        switch mark {
        case .tick(let id, let folded, let isNext):
            // The open file's plan is the one looked at, wherever the list stands.
            let isOpen = model.reader.item != nil && (current == id || current.map(folded.contains) == true)
            let isShown = onScreen.contains(id) || folded.contains(where: onScreen.contains)
            let _ = isShown ? NewCourseRenders.note(.currentMark) : ()
            Capsule()
                .fill(isOpen ? hue.hue : isNext || id == hovered ? tokens.text : isShown ? tokens.muted : tokens.railTick)
                .frame(width: Geometry.width(isNext: isNext, falloff: falloff), height: Geometry.thickness(falloff: falloff))
                .frame(height: Geometry.tickHeight)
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
                    content: preview(of: entry, marks: marks), isCancelled: entry.isCancelled
                )
            }
            .padding(.leading, Geometry.widest + Space.s8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    /// A folded topic's tick says which topic it is.
    private func preview(of entry: NewCoursePlanEntry, marks: [NewCourseRailMark]) -> NewCourseRailPreview {
        let folded = marks.lazy.compactMap { if case .tick(entry.id, let folded, _) = $0 { folded } else { nil } }.first ?? []
        guard !folded.isEmpty else { return NewCourseRailPreview(entry: entry) }
        guard let section = layout.section(containing: entry.id) else {
            return NewCourseRailPreview(topic: String(localized: "Undated"), range: nil, plans: layout.undated)
        }
        return NewCourseRailPreview(topic: section.name ?? entry.oneLineTitle, range: section.range, plans: section.entries)
    }

    // MARK: Accessibility

    private func planTitle(_ id: Int?) -> String? {
        guard let id else { return nil }
        return layout.entriesInOrder.first { $0.id == id }?.displayTitle
    }

    /// VoiceOver's adjust gesture moves through the plans and jumps to each, from the one in view: an open file's plan
    /// stays the marked one wherever the list goes.
    private func step(_ direction: AccessibilityAdjustmentDirection, marks: [NewCourseRailMark]) {
        let ids = marks.compactMap { mark -> Int? in
            if case .tick(let id, _, _) = mark { id } else { nil }
        }
        guard !ids.isEmpty else { return }
        let inView = positions.current
        let index = marks.filter { $0 != .gap }.firstIndex { mark in
            if case .tick(let id, let folded, _) = mark { id == inView || inView.map(folded.contains) == true } else { false }
        }
        switch direction {
        case .increment: select(ids[min((index ?? -1) + 1, ids.count - 1)])
        case .decrement: select(ids[max((index ?? ids.count) - 1, 0)])
        @unknown default: break
        }
    }
}

/// The floating preview beside a hovered tick: the plan's title in bold, when it takes place and two or
/// three lines of what it holds.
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
        .floatingSurface(in: shape, depth: .panel)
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
