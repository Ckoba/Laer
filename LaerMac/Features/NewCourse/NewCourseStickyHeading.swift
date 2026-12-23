import SwiftUI

/// Where the Plans list's topic headings pin, and how the list's top is laid out around the course head.
///
/// The list's scroller reaches the top of the course canvas, so plans scroll freely under the head; only the
/// course's name, its controls and the pinned topic cover what passes beneath them, each with its own footprint.
/// The content starts `inset` below the scroller's top (the head's band), so at rest nothing sits under the head.
/// Every position the list's logic reads (`NewCoursePlansTracker`) is measured from that line, as before the
/// scroller reached the top: `planLine` and `headerLine` are where jumps put a plan or a topic's header on it.
///
/// A topic's heading is the one heading for its section: it scrolls with its plans until its top reaches `pinTop`,
/// stays there while the section's plans pass under it, and the next section's start pushes it up and out,
/// `push` above it (owner's brief, 21 Dec 2026: one heading, driven by the scroll alone).
struct NewCoursePlansChrome: Equatable {
    enum Place: Equatable {
        /// In the head's row, on the course name's baseline, between the name and the controls.
        case head
        /// Just under the head's controls: the name leaves the topic no room beside it.
        case belowHead
        /// At the top of the list under the overview stacked above it (beside a reader).
        case belowIndex
    }

    var place: Place
    /// The space above the list's content inside the scroller: the head's band, or none under a stacked index,
    /// whose lower edge is the scroller's top.
    var inset: CGFloat
    /// The pinned heading's top, below the scroller's top edge.
    var pinTop: CGFloat
    /// How far a pinned heading's backing reaches above its text: to the canvas's top in the head's row, so no
    /// sliver of a row shows above it; a little under the controls.
    var backingAbove: CGFloat { place == .head ? pinTop : Space.s4 }
    /// The widest a heading's line may be, so a heading fits the room it pins into before it moves; nil for the
    /// column's own width.
    var headingRoom: CGFloat?
    /// The most of the course's name the head shows, so it stays clear of the topic beside it; nil for no limit.
    var titleRoom: CGFloat?

    /// How far apart two headings stay while one pushes the other out: a header's row and clear space.
    nonisolated static let push: CGFloat = NewCourseMetrics.topicHeaderHeight + Space.s12
    /// The nearest a heading's text comes to the course's name: room for its hung chevron, and clear space.
    static let titleGap: CGFloat = NewCourseTopicHeading.chevronWidth + Space.s12
    /// Below this a pinned heading has too little room in the head's row and pins under it instead.
    static let headingFloor: CGFloat = 150

    /// Where a jump puts a plan's top, below the content's top line: clear of the pinned heading.
    var planLine: CGFloat { max(NewCoursePlanPositions.landingLine, pinTop + Self.push - inset) }
    /// Where a jump puts a topic's header: in the place it pins, so it lands already pinned.
    var headerLine: CGFloat { pinTop - inset }
    /// What floats over the scroller's top: a row the keyboard reaches comes to rest below it.
    var coveredTop: CGFloat { inset + planLine }

    /// The heading's top in the head's row: its baseline on the course name's, which is centred in the row.
    static let headPinTop: CGFloat = {
        let title = NSFont.systemFont(ofSize: NewCourseHead.titleSize, weight: .medium)
        let heading = NSFont.systemFont(ofSize: TypeScale.heading, weight: .semibold)
        let line = title.ascender - title.descender + title.leading
        let baseline = (NewCourseHead.band - NewCourseHead.controlHeight) / 2 + (NewCourseHead.controlHeight - line) / 2 + title.ascender
        return (baseline - heading.ascender).rounded()
    }()

    /// `leading`: where the plans' text starts across the course pane. `controlsMinX`: where the head's controls
    /// start (the tabs). `indexWidth`: the
    /// overview's width beside the list, zero when closed or stacked.
    /// `searchRoom`: what Today and an open search field take before the tabs. Keep the same text origin even
    /// when the remaining space forces the heading below the controls.
    static func make(leading: CGFloat, controlsMinX: CGFloat?, searchRoom: CGFloat = 0, indexWidth: CGFloat,
                     stackedIndex: Bool) -> Self {
        if stackedIndex {
            return Self(place: .belowIndex, inset: 0, pinTop: Space.s6, headingRoom: nil, titleRoom: nil)
        }
        // The name keeps left of the topic's chevron and, with the overview open, inside the overview's column.
        let titleEnd = min(leading - titleGap, indexWidth > 0 ? indexWidth - Space.s12 : .infinity)
        let titleRoom = titleEnd - Space.pageEdge
        if let controlsMinX, titleRoom >= NewCourseHead.titleFloor {
            let headingRoom = controlsMinX - Space.s8 - leading - searchRoom
            if headingRoom >= headingFloor {
                return Self(place: .head, inset: NewCourseHead.band, pinTop: headPinTop,
                            headingRoom: headingRoom, titleRoom: titleRoom)
            }
        }
        return Self(place: .belowHead, inset: NewCourseHead.band, pinTop: NewCourseHead.band, headingRoom: nil,
                    titleRoom: indexWidth > 0 ? indexWidth - Space.s12 - Space.pageEdge : nil)
    }

    /// Where a heading whose top would sit at `natural` (below the scroller's top) is drawn: with its section until
    /// it reaches `pin`, held there, then pushed up by the next section's start, `distance` below it in the content
    /// (nil: nothing follows). The scroll alone decides, so it reverses with it and rests wherever the scroll does.
    nonisolated static func top(natural: CGFloat, distance: CGFloat?, pin: CGFloat) -> CGFloat {
        let held = max(natural, pin)
        guard let distance else { return held }
        return min(held, natural + distance - push)
    }
}

/// The course head's share of the layout with the Plans list: where its controls start (written by the head) and
/// how much of the course's name it shows (written by the list). Each is written only when it changes.
@MainActor @Observable final class NewCourseHeadLayout {
    var controlsMinX: CGFloat?
    /// The room Today and an open search field take before the tabs.
    var searchRoom: CGFloat = 0
    var titleRoom: CGFloat?
}

/// How far below a sticky heading the next section starts in the content; changes only with the layout.
@MainActor @Observable final class NewCourseStickySlot {
    var distance: CGFloat?
}

/// Pins a topic's heading (see `NewCoursePlansChrome`). Each frame's position comes from the heading's own place
/// in the scroller, read while drawing, so scrolling redraws no view and the heading moves in the same frame as
/// the plans. Leaving, it is cut at the top of its backing's pinned place (the canvas's top in the head's row),
/// and by nothing beside it.
///
/// A visual effect's geometry includes the effects of the views around it, so the mask, inside the offset, sees
/// where the heading is drawn and keeps everything above the pinned line hidden.
struct NewCourseStickyHeading: ViewModifier {
    let slot: NewCourseStickySlot
    let pin: CGFloat
    /// How far its backing reaches above it, which leaves with it: the cut is that far above the pinned line.
    let reach: CGFloat
    /// The scroller's coordinate space.
    let space: String

    func body(content: Content) -> some View {
        let distance = slot.distance
        return content
            .mask(alignment: .top) {
                // Reaches past the heading's sides and foot: the hung chevron, the hover fill and the soft backing.
                Rectangle()
                    .padding(.horizontal, -200)
                    .padding(.bottom, -200)
                    .padding(.top, -reach)
                    .visualEffect { [pin, space] effect, geometry in
                        effect.offset(y: max(0, pin - geometry.frame(in: .named(space)).minY))
                    }
            }
            .visualEffect { [pin, space] effect, geometry in
                let natural = geometry.frame(in: .named(space)).minY
                return effect.offset(y: NewCoursePlansChrome.top(natural: natural, distance: distance, pin: pin) - natural)
            }
    }
}

/// The canvas behind the whole of the head's row in Plans. Plans pass out of sight under it, so no scrap of a line
/// shows between the course's name and the controls (owner, 22 Dec 2026). It is part of the list, above the plans
/// and below the headings, so a topic can still pin beside the name. It takes the clicks of what it hides.
struct NewCourseHeadCover: View {
    let tokens: NewUITokens
    let height: CGFloat
    /// The scroller's coordinate space.
    let space: String

    var body: some View {
        VStack(spacing: 0) {
            tokens.canvas.frame(height: height)
            // As tall as the clear space a jump leaves above a plan, so a plan at rest is never dimmed.
            LinearGradient(colors: [tokens.canvas, tokens.canvas.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: NewCoursePlanPositions.landingLine)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
        .visualEffect { [space] effect, geometry in
            effect.offset(y: -geometry.frame(in: .named(space)).minY)
        }
    }
}

/// Keep crossing text soft at the end of a pinned topic's line.
struct NewCourseTitleBacking: View {
    let tokens: NewUITokens

    var body: some View {
        let fade = Space.s48 * 3
        HStack(spacing: 0) {
            tokens.canvas
            LinearGradient(colors: [tokens.canvas, tokens.canvas.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: fade)
        }
        .compositingGroup()
        .blur(radius: Space.s8)
        .padding(.leading, -Space.s16)
        .padding(.trailing, -Space.s32 - fade)
        .padding(.vertical, -Space.s8)
        // The blur alone is a little see-through along its edges: on the topic's own line nothing shows at all.
        .background(tokens.canvas)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A canvas backing fitted to a piece of text or an icon floating over content that scrolls beneath it, so it stays
/// readable without a band (the course's name, Today, ⋯): solid over the text's own box and a
/// little around it, feathered outside that so nothing passing under ends at a hard edge. Over bare canvas it is
/// unseen.
struct NewCourseHalo: View {
    let tokens: NewUITokens
    var horizontal: CGFloat = Space.s8
    private let vertical = Space.s2

    var body: some View {
        ZStack {
            Capsule().fill(tokens.canvas).padding(.horizontal, -horizontal - 4).padding(.vertical, -vertical - 3)
                .blur(radius: 5)
            RoundedRectangle(cornerRadius: Radius.m).fill(tokens.canvas).padding(.horizontal, -horizontal)
                .padding(.vertical, -vertical)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
