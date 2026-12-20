import CoreGraphics
import Foundation

/// Where the Plans list's rows sit, and what follows from it: the plan in view, how far each topic header may
/// stick under the head, what a landing hides under the head, whether the list has landed, and a jump still
/// being aimed.
///
/// Plain data, fed recorded positions: rows only report where they sit in the content (or that they are
/// gone), the list how far it is scrolled, layout changes and scrolling by the person. `settle` then works out, once for everything
/// reported since the last time, what to publish and whether to scroll. The view calls it at most once a
/// run-loop pass, so a frame in which a dozen rows move computes all of this once, not a dozen times.
struct NewCoursePlansTracker {
    /// What the tracker needs to know of the list's layout.
    struct Outline: Equatable {
        struct Section: Equatable {
            var id: String
            var topicKey: String
            /// The topic's name; nil for plans with no topic, which have no header.
            var name: String?
            var range: String?
            var isPast: Bool
            var planIDs: [Int]
        }

        var undated: [Int] = []
        var sections: [Section] = []
        var isSearching = false
        /// The first plan that is a row of the list (undated first, then the first plan of an open topic).
        var firstPlanRow: Int?
        /// The plan the list lands on when it opens; nil while searching or when there is none.
        var landingPlanID: Int?

        /// Whether a plan or topic header marker belongs to this outline.
        func holds(_ marker: String) -> Bool {
            if marker.hasPrefix("plan-") { return Int(marker.dropFirst(5)).map { order[$0] != nil } ?? false }
            return sections.contains { NewCoursePlansTracker.headerMarker(sectionID: $0.id) == marker }
        }

        /// Each plan's place in reading order, so ties are broken the same way whatever order rows report in.
        fileprivate private(set) var order: [Int: Int] = [:]

        init(undated: [Int] = [], sections: [Section] = [], isSearching: Bool = false, firstPlanRow: Int? = nil,
             landingPlanID: Int? = nil) {
            self.undated = undated
            self.sections = sections
            self.isSearching = isSearching
            self.firstPlanRow = firstPlanRow
            self.landingPlanID = landingPlanID
            var order: [Int: Int] = [:]
            for id in undated where order[id] == nil { order[id] = order.count }
            for section in sections {
                for id in section.planIDs where order[id] == nil { order[id] = order.count }
            }
            self.order = order
        }
    }

    /// The scroll marker of a topic's header in the list.
    static func headerMarker(sectionID: String) -> String { "section-" + sectionID }

    /// The canvas a landing or a jump lays over the head's band, so nothing of the row above the plan it put
    /// under the head shows through (owner, 8 Dec 2026). It follows that plan: scrolling on down takes the
    /// rows above away with it, scrolling back up thins it out.
    struct Cover: Equatable {
        /// How far down from the scroller's top edge it reaches.
        var height: CGFloat
        var opacity: CGFloat
    }

    /// What the overview, the topic headers and the cover show.
    struct Published: Equatable {
        var current: Int?
        /// How far each topic header (by its marker) may slide down from where it sits in the list while it
        /// sticks under the head, before it would run into what follows its topic: the next topic's header
        /// pushes it up. Missing for the last, which sticks to the end. Changes only when the layout does.
        var rooms: [String: CGFloat] = [:]
        var cover: Cover?
    }

    /// A scroll to perform: put `target` (a scroll marker, or the row id of one not laid out yet) at
    /// `line` below the scroller's top edge.
    struct Scroll: Equatable {
        var target: String
        var line: CGFloat
    }

    /// A jump the list could not place at once, because its marker had not been laid out: the list was just
    /// built (a cold open) or the marker's topic just unfolded. It waits for the marker and the viewport to be
    /// laid out, however long that takes, then aims at the marker until it is placed, and ends there: a
    /// layout change after that never scrolls again.
    struct Jump: Equatable {
        var marker: String
        var line: CGFloat
        /// How many more times it may scroll.
        var scrollsLeft: Int
        /// How many more passes it may wait for its marker before giving up. Counted in the list's own
        /// layout passes, not in time, so a busy Mac waits as long as its layout takes.
        var waitsLeft: Int
    }

    /// The plan a jump went to, which stays the one in view while it stands where the jump left it, whatever
    /// plan crosses the reading line: a short plan put under the head has the next one at that line, and the
    /// clicked plan is the one marked (owner, 8 Dec 2026).
    struct Held: Equatable {
        var planID: Int
        /// Where its marker came to rest, below the scroller's top edge; nil while the jump is under way.
        var top: CGFloat?
        /// How many more passes it may wait for its marker to report once the jump is over.
        var waitsLeft: Int
    }

    /// Whether the list is scrolled as far as it goes at either end, so a marker that cannot reach its line
    /// counts as placed.
    struct Edges: Equatable {
        var atStart = false
        var atEnd = false
    }

    /// The most times one jump scrolls, its first scroll included.
    static let maxScrolls = 6
    /// The most passes a jump waits for its marker to be laid out.
    static let maxWaits = 120

    /// The scroll-marker id of a plan and the row id of a marker whose place the list has not reported yet.
    static func planMarker(_ id: Int) -> String { "plan-\(id)" }
    static func rowID(_ marker: String) -> String { "row-" + marker }

    /// The head's band: what scrolls under the head.
    let band: CGFloat
    /// Where a jump puts its marker: under the head's band and fade.
    let landingLine: CGFloat
    /// A topic header's row, below its scroll marker.
    let headerHeight: CGFloat
    /// The clear space a stuck header keeps above whatever pushes it up.
    static let pushGap: CGFloat = 8

    /// Where each plan the list has built starts (its row, above the space over it), below the content's top.
    private(set) var planOffsets: [Int: CGFloat] = [:]
    /// Where each built plan's scroll marker sits in the content: its start plus the space above it.
    private(set) var planMarkerOffsets: [Int: CGFloat] = [:]
    /// Where each built topic header's scroll marker sits in the content.
    private(set) var headerOffsets: [String: CGFloat] = [:]
    /// How far the content is scrolled: what is subtracted from an offset to place it below the scroller's top edge.
    private(set) var scrollOffset: CGFloat = 0
    private(set) var outline = Outline()
    private(set) var height: CGFloat = 0
    private(set) var hasLanded = false
    private(set) var jump: Jump?
    private(set) var held: Held?
    private(set) var published = Published()
    /// A scroll changes the reading line, never the positions in the document. Rebuild once after
    /// a batch of measurements (resize, disclosure, fold, refresh) and binary search between them.
    private var geometryChanged = true
    private var starts: [(id: Int, offset: CGFloat)] = []
    #if DEBUG
    /// Full layout passes, counted separately from scroll steps.
    private(set) var geometryPasses = 0
    #endif
    /// The marker the last landing or jump put under the head, and the line it aimed for.
    private(set) var landed: Jump?
    /// The person has scrolled since: the cover goes for good once it has thinned or shrunk away.
    private var coverReleases = false
    /// A landing or a jump is moving the list and has not yet come to rest.
    private var arriving = false

    init(band: CGFloat, landingLine: CGFloat, headerHeight: CGFloat) {
        self.band = band
        self.landingLine = landingLine
        self.headerHeight = headerHeight
    }

    // MARK: Inputs

    /// Each built plan's top below the scroller's top edge.
    var tops: [Int: CGFloat] { planOffsets.mapValues { $0 - scrollOffset } }
    /// Each built topic header marker's top below the scroller's top edge.
    var headerTops: [String: CGFloat] { headerOffsets.mapValues { $0 - scrollOffset } }

    /// A built plan moved in the content, or (with a nil offset) the list let go of it. True when anything changed.
    @discardableResult
    mutating func plan(_ id: Int, offset: CGFloat?, spaceAbove: CGFloat = 0) -> Bool {
        let marker = offset.map { $0 + spaceAbove }
        guard planOffsets[id] != offset || planMarkerOffsets[id] != marker else { return false }
        geometryChanged = true
        planOffsets[id] = offset
        planMarkerOffsets[id] = marker
        return true
    }

    /// A topic header's scroll marker moved in the content, or (with a nil offset) the list let go of it.
    @discardableResult
    mutating func header(_ marker: String, offset: CGFloat?) -> Bool {
        guard headerOffsets[marker] != offset else { return false }
        geometryChanged = true
        headerOffsets[marker] = offset
        return true
    }

    /// The content scrolled, by anyone: `offset` is how far its top sits above the scroller's top edge.
    @discardableResult
    mutating func scrolled(to offset: CGFloat) -> Bool {
        guard scrollOffset != offset else { return false }
        scrollOffset = offset
        return true
    }

    /// The list's layout changed: a refresh renamed or re-sectioned a topic, a fold, a search.
    @discardableResult
    mutating func layoutChanged(_ outline: Outline) -> Bool {
        guard self.outline != outline else { return false }
        geometryChanged = true
        self.outline = outline
        // A jump aims at a plan or header of the list it started on: searching or the marker leaving ends it.
        if let jump, outline.isSearching || !outline.holds(jump.marker) { self.jump = nil }
        if let held, outline.isSearching || !outline.holds(Self.planMarker(held.planID)) { self.held = nil }
        if let landed, outline.isSearching || !outline.holds(landed.marker) { self.landed = nil }
        return true
    }

    @discardableResult
    mutating func viewportChanged(height: CGFloat) -> Bool {
        guard self.height != height else { return false }
        self.height = height
        return true
    }

    /// The person scrolled (wheel, keys, scroller): a jump still being aimed stops at once.
    mutating func personScrolled() {
        jump = nil
        held = nil
        isGliding = false
        coverReleases = true
        arriving = false
    }

    /// The person folded or unfolded a topic: a jump still waiting is not theirs any more. The cover stays while
    /// the plan it was laid for stays put; a fold that takes the plan's marker away ends it in `layoutChanged`.
    mutating func endJump() {
        jump = nil
        held = nil
    }

    /// Until the list has landed the plan in view is the one landing marks, not the first rows the list builds.
    var awaitsLanding: Bool { !hasLanded && outline.landingPlanID != nil && !outline.isSearching }

    /// Whether the list should land now; once it says yes it never does again.
    mutating func shouldLand() -> Bool {
        guard awaitsLanding else { return false }
        hasLanded = true
        return true
    }

    /// Marks a plan as the one in view at once, as a landing or a jump does before the list has moved.
    /// Returns what to publish, if it changed.
    mutating func mark(_ id: Int?) -> Published? {
        guard published.current != id else { return nil }
        published.current = id
        return published
    }

    /// Starts a jump: puts `marker` at `line`. A marker laid out in a laid-out viewport is scrolled to at once,
    /// which lands exactly, and the jump ends once the list reports it there. One that has not reported where
    /// it sits yet (the list was just built, or its topic just unfolded) is not scrolled to yet: the jump waits
    /// and aims once it has, until it is placed (only for a row the list has, as a plan in a folded topic has
    /// none). A scroll asked for before the list is laid out would be carried out by the list after it, over
    /// anything the person did meanwhile. `plan`, the plan jumped to, stays the one in view while it stands
    /// where the jump leaves it. Returns the scroll to make now, if any.
    /// `covers`: canvas hides what is above the marker; off when returning to a place mid-list, where the rows
    /// above it are part of what was on screen.
    mutating func startJump(marker: String, line: CGFloat, isRow: Bool, plan: Int? = nil, covers: Bool = true) -> Scroll? {
        held = plan.map { Held(planID: $0, top: nil, waitsLeft: Self.maxWaits) }
        landed = covers ? Jump(marker: marker, line: line, scrollsLeft: 0, waitsLeft: 0) : nil
        coverReleases = false
        arriving = true
        let isLaidOut = top(ofMarker: marker) != nil && height > 0
        guard isRow else {
            jump = nil
            return scroll(to: marker, line: line)
        }
        jump = Jump(marker: marker, line: line, scrollsLeft: Self.maxScrolls - (isLaidOut ? 1 : 0), waitsLeft: Self.maxWaits)
        return isLaidOut ? scroll(to: marker, line: line) : nil
    }

    // MARK: Settling

    /// Works out what everything reported since the last call means. `publish` is set only when what the
    /// overview, the headers or the cover show changed; `scroll` when a pending jump needs aiming again.
    mutating func settle(edges: Edges = Edges()) -> (publish: Published?, scroll: Scroll?) {
        // A glide is over once the list has brought its marker to its line, or as near as the list goes,
        // whenever the animation reports.
        if isGliding, let jump, let top = top(ofMarker: jump.marker), Self.isPlaced(top: top, line: jump.line, edges: edges) {
            isGliding = false
        }
        let scroll = aimJump(edges: edges)
        holdJumpedPlan()
        var next = published
        if geometryChanged {
            #if DEBUG
            geometryPasses += 1
            #endif
            starts = planOffsets.map { (id: $0.key, offset: $0.value) }.sorted { a, b in
                if a.offset != b.offset { return a.offset < b.offset }
                return (outline.order[a.id] ?? a.id) < (outline.order[b.id] ?? b.id)
            }
            next.rooms = rooms()
            geometryChanged = false
        }
        let inView = held?.planID ?? planInView()
        if inView != next.current, !awaitsLanding || next.current == nil { next.current = inView }
        next.cover = cover()
        if next.cover == nil, coverReleases { landed = nil }
        if jump == nil, !isGliding { arriving = false }
        guard next != published else { return (nil, scroll) }
        published = next
        return (next, scroll)
    }

    private func offset(ofMarker marker: String) -> CGFloat? {
        marker.hasPrefix("plan-") ? Int(marker.dropFirst(5)).flatMap { planMarkerOffsets[$0] } : headerOffsets[marker]
    }

    private func top(ofMarker marker: String) -> CGFloat? {
        offset(ofMarker: marker).map { $0 - scrollOffset }
    }

    /// A reported marker is reached by itself, which lands exactly; one not reported yet (a row just unfolded or
    /// not laid out) only by its row.
    private func scroll(to marker: String, line: CGFloat) -> Scroll {
        Scroll(target: top(ofMarker: marker) != nil ? marker : Self.rowID(marker), line: line)
    }

    /// While a jump's first scroll glides there, the list is meant to be off its line: nothing re-aims until
    /// the glide ends.
    private(set) var isGliding = false

    mutating func glide(_ on: Bool) { isGliding = on }

    /// A marker is where a jump put it on its line, or as near as the list goes: scrolled to its end with the
    /// marker still below the line, or to its start with it above.
    private static func isPlaced(top: CGFloat, line: CGFloat, edges: Edges) -> Bool {
        abs(top - line) <= 0.5 || (top > line && edges.atEnd) || (top < line && edges.atStart)
    }

    private mutating func aimJump(edges: Edges) -> Scroll? {
        guard let jump, !isGliding else { return nil }
        // Its marker or the viewport is still being laid out: wait, a bounded number of passes.
        guard height > 0, let top = top(ofMarker: jump.marker) else {
            if jump.waitsLeft > 0 { self.jump?.waitsLeft -= 1 } else { self.jump = nil }
            return nil
        }
        // Where it should be, or as near as the list goes: scrolled to its end with the marker still below the
        // line, or to its start with it above. Placed, the jump is over.
        guard !Self.isPlaced(top: top, line: jump.line, edges: edges), jump.scrollsLeft > 0 else {
            self.jump = nil
            return nil
        }
        self.jump?.scrollsLeft -= 1
        return scroll(to: jump.marker, line: jump.line)
    }

    /// Keeps the plan a jump went to while the jump is under way and, once it is over, while the plan stands
    /// where it came to rest; anything that moves it (the person scrolling, a layout change) lets it go.
    private mutating func holdJumpedPlan() {
        guard let held, jump == nil else { return }
        let top = top(ofMarker: Self.planMarker(held.planID))
        switch (held.top, top) {
        case (nil, let top?): self.held?.top = top
        case (nil, nil): if held.waitsLeft > 0 { self.held?.waitsLeft -= 1 } else { self.held = nil }
        case (let rest?, let top?) where abs(top - rest) <= 0.5: break
        default: self.held = nil
        }
    }

    /// Last start at or above the reading line, or the first below it. Equal starts are
    /// ordered by reading order, independent of the order SwiftUI reported their frames.
    private func planInView() -> Int? {
        guard !starts.isEmpty else { return outline.firstPlanRow }
        return starts[index(at: scrollOffset + band + (height - band) / 3)].id
    }

    /// Where the list is scrolled: the first plan starting on screen, or the one that fills it. Nil until the
    /// list has come to rest where it opened, and while searching, whose results are not the course.
    var place: PlansPlace? {
        guard hasLanded, jump == nil, !outline.isSearching, !starts.isEmpty else { return nil }
        let first = index(at: scrollOffset)
        return [first, first + 1].compactMap { index -> PlansPlace? in
            guard starts.indices.contains(index), let top = planMarkerOffsets[starts[index].id] else { return nil }
            return PlansPlace(planID: starts[index].id, top: top - scrollOffset)
        }.first { $0.top >= 0 && $0.top < height } ?? planMarkerOffsets[starts[first].id].map {
            PlansPlace(planID: starts[first].id, top: $0 - scrollOffset)
        }
    }

    /// Keep a viewport on either side ready before a flick reaches it. Include the plan that
    /// crosses the upper edge even if its own start is several screens above it.
    var nearbyPlans: Set<Int> {
        guard !starts.isEmpty else { return [] }
        let first = index(at: scrollOffset - height)
        let last = index(at: scrollOffset + 2 * height)
        return Set(starts[first...last].map(\.id))
    }

    private func index(at line: CGFloat) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let mid = low + (high - low) / 2
            if starts[mid].offset <= line { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    /// How far each laid-out topic header may slide down while it sticks: up to whatever starts next after its
    /// topic (the next header's title, or the first plan of a section with no header), less its own height and
    /// a little clear space. Only offsets in the content are read, so scrolling never changes it.
    private func rooms() -> [String: CGFloat] {
        var rooms: [String: CGFloat] = [:]
        let sections = outline.sections
        for (index, section) in sections.enumerated() where section.name != nil {
            let marker = Self.headerMarker(sectionID: section.id)
            guard let top = headerOffsets[marker] else { continue }
            let next = sections.dropFirst(index + 1).lazy.compactMap { later -> CGFloat? in
                later.name != nil ? headerOffsets[Self.headerMarker(sectionID: later.id)]
                    : later.planIDs.first.flatMap { planOffsets[$0] }
            }.first
            if let next { rooms[marker] = max(next - top - headerHeight - Self.pushGap, 0) }
        }
        return rooms
    }

    /// The cover over the head's band while the last landing or jump holds: down to the marker it put under
    /// the head, and no further than the band and its soft edge, fully there while the marker stands at or
    /// above its line and thinning out over one band's height as the list scrolls back up past it. Before the
    /// jump has brought it there, as through a glide, it thins out over a band's height either side of its line,
    /// so the canvas is never solid over the band while the rows above it are still passing through.
    private func cover() -> Cover? {
        guard let anchor = landed, !outline.isSearching, let top = top(ofMarker: anchor.marker) else { return nil }
        let height = min(max(top, 0), landingLine)
        let off = arriving ? abs(top - anchor.line) : top - anchor.line
        let opacity = min(max(1 - off / landingLine, 0), 1)
        guard height > 0.5, opacity > 0.01 else { return nil }
        return Cover(height: height, opacity: opacity)
    }
}
