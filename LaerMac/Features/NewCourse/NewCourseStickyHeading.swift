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
    }

    var place: Place
    /// The space above the list's content inside the scroller: the head's band, whose cover hides the list whole.
    var inset: CGFloat
    /// The pinned heading's top, below the scroller's top edge.
    var pinTop: CGFloat
    /// How far a pinned heading's backing reaches above its text: to the canvas's top in the head's row, so no
    /// sliver of a row shows above it; a little under the controls.
    var backingAbove: CGFloat { place == .head ? pinTop : Space.s4 }
    /// How far down the cover with its fade and a pinned heading's soft backing reach: a heading that comes up to here is
    /// drawn over them.
    var headingReach: CGFloat { max(inset + NewCoursePlanPositions.landingLine, pinTop + Self.push) }
    /// All that the layer over the list's top reaches: down to the foot of a heading that has just come up to it.
    var layerHeight: CGFloat { headingReach + Self.push }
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
        let title = NSFont.systemFont(ofSize: NewCourseHead.titleSize, weight: .semibold)
        let heading = NSFont.systemFont(ofSize: NewCourseMetrics.topicSize, weight: .semibold)
        let line = title.ascender - title.descender + title.leading
        let baseline = (NewCourseHead.band - NewCourseHead.controlHeight) / 2 + (NewCourseHead.controlHeight - line) / 2 + title.ascender
        return (baseline - heading.ascender).rounded()
    }()

    /// `leading`: where the headings' text starts across the course pane. `controlsMinX`: where the head's controls
    /// start (the tabs). `searchRoom`: what Today and an open search field take before the tabs. `nameWidth`: the course's
    /// whole name's, which is never cut to make room for a topic.
    static func make(leading: CGFloat, controlsMinX: CGFloat?, searchRoom: CGFloat = 0, nameWidth: CGFloat) -> Self {
        let titleRoom = leading - titleGap - Space.pageEdge
        if let controlsMinX, titleRoom >= nameWidth {
            let headingRoom = controlsMinX - Space.s8 - leading - searchRoom
            if headingRoom >= headingFloor {
                return Self(place: .head, inset: NewCourseHead.band, pinTop: headPinTop,
                            headingRoom: headingRoom, titleRoom: titleRoom)
            }
        }
        // Clear of the course's name, or the two read as one crowded heading.
        let top = NewCourseHead.band + Space.s8
        return Self(place: .belowHead, inset: top, pinTop: top, headingRoom: nil, titleRoom: nil)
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
    /// From where the controls start to the pane's trailing edge.
    var controlsRoom: CGFloat?
    /// The room Today and an open search field take before the tabs.
    var searchRoom: CGFloat = 0
    var titleRoom: CGFloat?

    /// A pinned plan, which the head's pin button lists and goes to.
    struct Pin: Identifiable, Equatable {
        var id: Int
        var title: String
        var date: String?

        init(_ entry: NewCoursePlanEntry) { (id, title, date) = (entry.id, entry.oneLineTitle, entry.when.date) }
    }
    var pins: [Pin] = []
    private(set) var requestedPin: Int?
    /// The same pin may be asked for again.
    private(set) var pinRequests = 0

    func go(to pin: Pin) {
        requestedPin = pin.id
        pinRequests += 1
    }
}

/// The topic whose heading is pinned and the next one coming up to push it out, and where their tops are below the
/// scroller's top, from the top down. Written only when it changes: with one topic under the head, only while the next
/// pushes it out.
@MainActor @Observable final class NewCoursePinnedTopic {
    struct Place: Equatable, Identifiable {
        var marker: String
        var top: CGFloat
        var id: String { marker }
    }
    var places: [Place] = []
}

/// What stays put over the Plans list while it scrolls: the cover under the course head and the pinned topic's heading.
/// It is a layer of its own over the list. In the list, moving these two alone made SwiftUI go through every row at every
/// step (measured 23 Dec 2026). The list's own heading passes out of sight under them, so from where the cover begins to
/// hide it the same heading is drawn here, over it.
struct NewCoursePlansTopLayer<Heading: View>: View {
    let pinned: NewCoursePinnedTopic
    let chrome: NewCoursePlansChrome
    let tokens: NewUITokens
    @ViewBuilder let heading: (String) -> Heading

    var body: some View {
        ZStack(alignment: .top) {
            NewCourseHeadCover(tokens: tokens, height: chrome.inset)
            // The lower one last, so the soft edge of the one above never lies over its words.
            ForEach(pinned.places) { place in
                heading(place.marker)
                    .offset(y: place.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // Leaving, it is cut at the top of its backing's pinned place, and by nothing beside it.
                    .mask {
                        Rectangle().padding(.horizontal, -200).padding(.top, chrome.pinTop - chrome.backingAbove)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The list's own headings are what VoiceOver reads and moves through.
        .accessibilityHidden(true)
    }
}

/// The canvas behind the whole of the head's row in Plans. Plans pass out of sight under it, so no scrap of a line
/// shows between the course's name and the controls (owner, 22 Dec 2026). It lies over the list
/// and below the pinned heading, so a topic can still pin beside the name. It takes the clicks of what it hides.
struct NewCourseHeadCover: View {
    let tokens: NewUITokens
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            tokens.canvas.frame(height: height)
            // As tall as the clear space a jump leaves above a plan, so a plan at rest is never dimmed.
            LinearGradient(colors: [tokens.canvas, tokens.canvas.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: NewCoursePlanPositions.landingLine)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}

/// Keep crossing text soft at the end of a pinned topic's line.
struct NewCourseTitleBacking: View {
    let tokens: NewUITokens
    /// Below the heading: the clear space there is before the next plan.
    private static let reach = NewCoursePlansChrome.push - NewCourseMetrics.topicHeaderHeight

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
        .padding(.top, -Space.s8)
        // The blur alone is a little see-through along its edges: on the topic's own line nothing shows at all.
        .background(tokens.canvas)
        // What passes under is gone, then fades, in the clear space a jump leaves above a plan.
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                tokens.canvas.frame(height: Space.s4)
                LinearGradient(colors: [tokens.canvas, tokens.canvas.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.reach - Space.s4)
            }
            .offset(y: Self.reach)
        }
        // Nothing of it, the blur's end included, lies on the raised card a jump puts right under.
        .mask { Rectangle().padding(.top, -Space.s48).padding(.leading, -Space.s48).padding(.trailing, -Space.s48 * 6).padding(.bottom, -Self.reach) }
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
