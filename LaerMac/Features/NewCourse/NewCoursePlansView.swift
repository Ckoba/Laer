import Combine
import LaerCore
import SwiftUI

/// The Plans list's position logic (`NewCoursePlansTracker`) wired to the screen. Rows only record where they
/// sit; the tracker settles once a run-loop pass, after every row that moved in it has reported, and only a
/// real change to the plan in view is published. Only the overview reads `current`, so it does not redraw the list.
@MainActor @Observable final class NewCoursePlanPositions {
    /// The least space between the head's lower edge (the content's top line) and a plan a jump puts there.
    nonisolated static let landingLine = Space.s6

    @ObservationIgnored private(set) var tracker = NewCoursePlansTracker()
    /// Where a jump puts a plan and a topic's header, below the content's top line (see `NewCoursePlansChrome`).
    @ObservationIgnored private(set) var planLine = landingLine
    @ObservationIgnored private(set) var headerLine = landingLine

    /// The lines moved: a jump still being aimed (as a cold open's, before the head was measured) aims at the new one.
    func setLines(plan: CGFloat, header: CGFloat, inset: CGFloat = 0, topReach: CGFloat = 0) {
        planLine = plan
        headerLine = header
        self.inset = inset
        self.topReach = topReach
        updatePinned()
        if jumpFollowsLines, tracker.moveJumpLine(plan: plan, header: header) { schedule() }
    }

    /// The current jump aims at the default lines, not a place of its own (Back returning to where the list was).
    @ObservationIgnored private var jumpFollowsLines = false
    /// The animations of the list itself, as a fold's.
    @ObservationIgnored let motion = NewCoursePlansMotion()
    @ObservationIgnored let pinned = NewCoursePinnedTopic()
    /// The content's top line below the scroller's top.
    @ObservationIgnored private var inset: CGFloat = 0
    /// Where the layer over the list's top begins to draw a heading on its way up, below the content's top line.
    @ObservationIgnored private var topReach: CGFloat = 0

    private func updatePinned() {
        let places = tracker.headings(at: headerLine, above: topReach).map { NewCoursePinnedTopic.Place(marker: $0.marker, top: $0.top + inset) }
        if pinned.places != places { pinned.places = places }
    }

    /// Performs a scroll the tracker asks for: at once, or gliding with `animation` and calling `done` when it ends.
    @ObservationIgnored var perform: (NewCoursePlansTracker.Scroll, _ animation: Animation?, _ done: @escaping () -> Void) -> Void
        = { _, _, done in done() }
    /// The glide the current jump's first scroll takes; nil for one that cuts (keyboard, landing, Reduce Motion).
    @ObservationIgnored private var glide: Animation?
    /// Counts glides, so only the latest one's end lets the jump re-aim: an earlier glide ending mid-way through
    /// a later one must not cut it short.
    @ObservationIgnored private var glideCount = 0
    /// Where a jump's target sits in the content, once the list has said.
    func offset(ofTarget target: String) -> CGFloat? { tracker.offset(ofTarget: target) }

    /// The list's scroller, to tell whether it is scrolled to an end.
    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored private var isScheduled = false

    #if DEBUG
    private static var made = 0
    /// The order lists were made in, so a spec reads the newest one.
    @ObservationIgnored let serial: Int = {
        made += 1
        return made
    }()
    #endif

    /// Each row observes only its own boundary crossings. A scroll within the current
    /// window of measured plans does no work in the row views.
    @ObservationIgnored private var slots: [Int: NewCoursePlanSlot] = [:]
    @ObservationIgnored private var active = Set<Int>()

    /// Where the list was when a search took it over.
    @ObservationIgnored private var beforeSearch: (marker: String, top: CGFloat)?

    func takePlaceBeforeSearch() -> (marker: String, top: CGFloat)? {
        defer { beforeSearch = nil }
        return beforeSearch
    }

    @ObservationIgnored private var showDescriptions: Bool
    @ObservationIgnored private var lastReading: (id: Int, top: CGFloat, offset: CGFloat)?
    @ObservationIgnored private var reflowAnchor: (id: Int, top: CGFloat)?

    init(showDescriptions: Bool = false) {
        self.showDescriptions = showDescriptions
        motion.ended = { [weak self] in self?.schedule() }
    }

    /// Keep the same lecture at the same distance from the reading line when lines rewrap or
    /// the descriptions above it change height. A gesture or explicit jump always takes priority.
    func keepReadingPlace() {
        guard tracker.jump == nil, !tracker.awaitsLanding, !tracker.outline.isSearching else { return }
        reflowAnchor = readingNow
    }

    /// The plan in view and where it stands. The list may have scrolled since its last pass said so, by a step or by many
    /// plans: then it is the plan in view now, unless the rows have moved too and do not all say where they are yet.
    private var readingNow: (id: Int, top: CGFloat)? {
        guard let lastReading else { return nil }
        if !tracker.geometryChanged, lastReading.offset != tracker.scrollOffset, let id = tracker.planInView(), let top = top(of: id) {
            return (id, top)
        }
        return (lastReading.id, lastReading.top + lastReading.offset - tracker.scrollOffset)
    }

    // MARK: Width

    /// The width the list's rows have now. Only the few rows that always fill the list read it: a plan and a topic's heading
    /// have their own (`NewCoursePlanSlot`, `NewCourseHeadingSlot`), so a step of a resize lays out those near the window and
    /// leaves the rest of the list as it is.
    private(set) var room = NewCoursePlansRoom()
    @ObservationIgnored private var latest = NewCoursePlansRoom()
    @ObservationIgnored private var headings: [String: NewCourseHeadingSlot] = [:]

    func heading(_ marker: String) -> NewCourseHeadingSlot {
        if let slot = headings[marker] { return slot }
        let slot = NewCourseHeadingSlot(room: latest.heading)
        // One that comes into a list on screen is there at once.
        slot.nearby = !active.isEmpty
        headings[marker] = slot
        return slot
    }

    /// The divider beside the list, the window's edge, the sidebar or the overview gives the list another width. The rows
    /// near the window take it at once, the others when it has stopped changing.
    /// - Parameter redrawsRows: The width takes the list over to another arrangement, which redraws every plan that is drawn.
    func resize(to room: NewCoursePlansRoom, redrawsRows: Bool) {
        guard room != latest else { return }
        let old = latest
        latest = room
        // Until the list has landed every row counts, for where it lands.
        let isLanded = !active.isEmpty
        if !isLanded || redrawsRows || !isPinnedGroupAway { self.room = room }
        if room.text != old.text {
            let near = isLanded ? tracker.plans(within: tracker.height / 4) : []
            if isLanded { holdPlace() }
            if isLanded, redrawsRows { letGoOfDistantPlans() }
            var wraps = false
            for (id, slot) in slots {
                let isFar = isLanded && tracker.planOffsets[id] != nil && !near.contains(id)
                if isLanded, !isFar, !redrawsRows, slot.follow(room.text) { continue }
                slot.resize(to: room.text, keepsHeight: isFar)
                wraps = wraps || (!isFar && tracker.planOffsets[id] != nil)
            }
            // A plan that takes another height moves those below it, now and not when all has come to rest.
            if isLanded, wraps { (scrollView as? NewCoursePlansScrollView)?.hasNews() }
        }
        if room.heading != old.heading {
            for (marker, slot) in headings {
                slot.next = room.heading
                if !isLanded || redrawsRows { slot.takeRow() } else if isNear(marker) { slot.take() }
            }
        }
        if isLanded { isChangingWidth = true; findHeightsWhenStill() }
    }

    /// The pinned plans at the list's top are out of sight, and take the width when it has stopped changing.
    private var isPinnedGroupAway: Bool { belowPinned.map { $0 > 0 && $0 < tracker.scrollOffset - tracker.height / 4 } ?? false }

    /// Where the plan in view was before the width began to change. Every step goes back to it: from step to step, each
    /// rounded to the screen's pixels, the list crept away.
    @ObservationIgnored private var placeHeld: (id: Int, top: CGFloat)?

    private func holdPlace() {
        guard tracker.jump == nil, !tracker.awaitsLanding, !tracker.outline.isSearching else { return }
        // A scroll that goes on meanwhile takes the place along.
        if isScrolling { placeHeld = nil } else if placeHeld == nil { placeHeld = readingNow }
        reflowAnchor = placeHeld ?? readingNow
    }

    /// The window's edge or the divider beside the list is held.
    @ObservationIgnored private(set) var isResizing = false
    /// The list's width changed a moment ago.
    @ObservationIgnored private(set) var isChangingWidth = false
    /// Its plans stay as drawn while it only moves them.
    var holdsStill: Bool { isScrolling || isResizing || isChangingWidth }
    /// Whether rows still have to take the list's width.
    var isCatchingUp: Bool {
        isChangingWidth || slots.values.contains(where: \.rowWaits) || headings.values.contains(where: \.rowWaits)
    }
    /// How long a width must hold to be the one the list keeps: longer than between two steps of the sidebar's slide.
    @ObservationIgnored var widthPause: Duration = .milliseconds(100)

    func liveResize(_ resizing: Bool) {
        guard isResizing != resizing else { return }
        isResizing = resizing
        if resizing {
            heights?.cancel()
            rest?.cancel()
        } else {
            findHeights()
        }
    }

    func isOnScreen(_ shown: Bool) {
        if !shown {
            heights?.cancel()
            rest?.cancel()
        } else if isCatchingUp {
            findHeightsWhenStill()
        }
    }

    private func findHeightsWhenStill() {
        rest?.cancel()
        heights?.cancel()
        guard !isResizing else { return }
        heights = Task { [weak self, widthPause] in
            try? await Task.sleep(for: widthPause)
            guard !Task.isCancelled else { return }
            self?.findHeights()
        }
    }

    @ObservationIgnored private var heights: Task<Void, Never>?
    /// How long the plans' heights may take of one turn of the run loop.
    private static let heightsTurn: Duration = .milliseconds(4)

    /// After a resize, gives the distant plans the width and height they went without: all at once, that held the main
    /// thread for as long as a step of the drag had. The heights are worked out between the frames and change in one layout. A
    /// plan that has to be laid out for its height, or is still drawn, follows by itself, the nearest first, while the list
    /// is still.
    private func findHeights() {
        heights?.cancel()
        isChangingWidth = false
        if !isScrolling { catchUp() }
        heights = Task { [weak self] in
            var prepared: [Int] = [], rest: [Int] = []
            var began = ContinuousClock.now
            for id in self?.plansKeepingHeight() ?? [] {
                guard let self, !Task.isCancelled else { return }
                letGoIfDistant(id)
                if slot(for: id).isAhead { prepared.append(id) } else if active.contains(id) || slot(for: id).hasView || !slot(for: id).prepareHeight() { rest.append(id) } else { prepared.append(id) }
                guard ContinuousClock.now - began > Self.heightsTurn else { continue }
                try? await Task.sleep(for: .milliseconds(1))
                began = .now
            }
            while !Task.isCancelled && self?.tracker.isGliding == true { try? await Task.sleep(for: .milliseconds(20)) }
            guard !Task.isCancelled else { return }
            self?.headings.values.forEach { $0.takeRow() }
            if let self, self.room != latest { self.room = latest }
            self?.takeHeights(prepared)
            for id in rest {
                repeat { try? await Task.sleep(for: .milliseconds(self?.isScrolling == true ? 100 : 8)) }
                    while !Task.isCancelled && (self?.isScrolling == true || self?.tracker.isGliding == true)
                guard let self, !Task.isCancelled else { return }
                takeHeights([id])
            }
            guard !Task.isCancelled, let self else { return }
            // Also for the pass that the last heights still have ahead of them.
            if placeHeld != nil { reflowAnchor = placeHeld }
            placeHeld = nil
            // With every height as it was no row has moved, and the place would wait for the next scroll.
            schedule()
            drawRestWhenStill()
        }
    }

    /// The nearest first.
    private func plansKeepingHeight() -> [Int] {
        let middle = tracker.scrollOffset + tracker.height / 2
        // A plan folded away has no row. It finds its height when it comes back.
        for (id, slot) in slots where tracker.planOffsets[id] == nil { slot.takeWidth() }
        return tracker.planOffsets.filter { slots[$0.key]?.rowWaits == true }
            .sorted { abs($0.value - middle) < abs($1.value - middle) }.map(\.key)
    }

    /// Gives these plans the heights they take at the list's width now. The list moves in the same turn, so nothing on
    /// screen does: a scroll in between would otherwise be taken back, or the plans above would push the page away.
    private func takeHeights(_ ids: [Int]) {
        let ids = ids.filter { slots[$0]?.rowWaits == true }
        guard !ids.isEmpty else { return }
        let anchor = tracker.jump == nil ? placeHeld ?? current.flatMap { id in top(of: id).map { (id: id, top: $0) } } : nil
        for id in ids { slot(for: id).takeWidth() }
        guard let scrollView = scrollView as? NewCoursePlansScrollView else { return }
        scrollView.layOutChange()
        guard let anchor else { return }
        guard let now = top(of: anchor.id), abs(now - anchor.top) > 0.01 else { return }
        let clip = scrollView.contentView
        let end = max((scrollView.documentView?.frame.height ?? 0) - clip.bounds.height, 0)
        keepPlace(scrollView, at: min(max(clip.bounds.minY + now - anchor.top, 0), end))
    }

    func setDescriptions(_ shown: Bool) {
        guard shown != showDescriptions else { return }
        defer { (scrollView as? NewCoursePlansScrollView)?.hasNews() }
        keepReadingPlace()
        letGoOfDistantPlans()
        showDescriptions = shown
        for slot in slots.values { slot.showsDescription = shown }
    }

    /// Whether a plan's controls are drawn, rather than only its height kept.
    func isDrawn(_ id: Int) -> Bool { slots[id]?.nearby ?? false }

    func slot(for id: Int) -> NewCoursePlanSlot {
        if let slot = slots[id] { return slot }
        let slot = NewCoursePlanSlot(width: latest.text)
        slot.showsDescription = showDescriptions
        slots[id] = slot
        return slot
    }

    /// The plans on screen, or about to be, are drawn at once; those up to a window further on one at a time between the
    /// frames. Drawing one costs a good part of a frame, so once the list has been still a moment the rest are drawn
    /// too, and the next scroll finds them ready.
    private func updateWindow() {
        guard tracker.height > 0, !tracker.awaitsLanding else { return }
        // Measure all rows without interactive controls through the initial landing jump,
        // then attach controls only to the rows around where the list came to rest.
        // Not a pass later: until its rows are filled in, the list is blank.
        if active.isEmpty, !tracker.isAtJump { return }
        for id in tracker.plans(within: tracker.height / 4) {
            if !active.contains(id) { draw(id, true) } else if slot(for: id).keepsHeight { followNow(id) }
        }
        drawHeadings()
        drawAhead()
        drawRestWhenStill()
    }

    private func draw(_ id: Int, _ drawn: Bool) {
        if drawn {
            active.insert(id)
            followNow(id)
        } else { active.remove(id) }
        slot(for: id).nearby = drawn
    }

    /// A plan near the window has the list's width, whether it was drawn ahead of a scroll or only now.
    private func followNow(_ id: Int) {
        if isResizing || isChangingWidth { takeWidth(id) } else { takeHeights([id]) }
    }

    private func isNear(_ heading: String, within reach: CGFloat? = nil) -> Bool {
        let reach = reach ?? tracker.height / 4
        let near = -reach ... tracker.height + reach
        return tracker.headerOffsets[heading].map { near.contains($0 - tracker.scrollOffset) } ?? true
    }

    /// The headings up to a window away. Far cheaper than plans, they need no turn each.
    private func drawHeadings() {
        for (marker, slot) in headings where !slot.nearby || slot.next != nil {
            if !slot.nearby, isNear(marker, within: tracker.height) { slot.nearby = true }
            if slot.next != nil, isNear(marker) { slot.take() }
        }
    }

    /// A plan comes near the window as it changes. The next pass keeps the plan in view in its place.
    private func takeWidth(_ id: Int) {
        guard slot(for: id).keepsHeight else { return }
        holdPlace()
        slot(for: id).takeWidth()
        (scrollView as? NewCoursePlansScrollView)?.hasNews()
    }

    @ObservationIgnored private var isDrawingAhead = false

    private func drawAhead() {
        guard !isDrawingAhead, next(within: tracker.height) != nil else { return }
        isDrawingAhead = true
        // A turn of the run loop each, which lets a frame and the scroll's own events in between.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isDrawingAhead = false
                if let next = self.next(within: self.tracker.height) { self.draw(next, true) }
                self.drawAhead()
            }
        }
    }

    /// The nearest plan within `reach` of the window that is not drawn yet.
    private func next(within reach: CGFloat) -> Int? {
        let middle = tracker.scrollOffset + tracker.height / 2
        return tracker.plans(within: reach).subtracting(active)
            .min { abs((tracker.planOffsets[$0] ?? 0) - middle) < abs((tracker.planOffsets[$1] ?? 0) - middle) }
    }

    #if DEBUG
    /// Off in the specs, which look at a list at rest; on for one that asks.
    static var drawsRest = true
    #else
    private static let drawsRest = true
    #endif
    /// The most plans kept drawn, a semester's: each takes 1 to 2 MB.
    private static let mostDrawn = 80
    @ObservationIgnored private var rest: Task<Void, Never>?

    private func drawRestWhenStill() {
        rest?.cancel()
        // The end of a scroll asks again.
        guard !isScrolling, Self.drawsRest,
              active.count < min(tracker.planOffsets.count, Self.mostDrawn) || headings.values.contains(where: { !$0.nearby }) else { return }
        rest = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled, let self, !holdsStill, headings.values.contains(where: { !$0.nearby }) {
                headings.values.lazy.filter { !$0.nearby }.prefix(4).forEach { $0.nearby = true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            while !Task.isCancelled {
                guard let self, !self.holdsStill, self.active.count < Self.mostDrawn,
                      let next = self.next(within: .greatestFiniteMagnitude) else { return }
                self.draw(next, true)
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    /// The plans are about to wrap again, or grow: only those near the window do so while someone looks on.
    func letGoOfDistantPlans() {
        rest?.cancel()
        let near = tracker.plans(within: tracker.height)
        for id in active.subtracting(near) { draw(id, false) }
    }

    /// A plan searched or folded away is drawn anew when it comes back, in its turn: kept as drawn, a whole course came back
    /// in one layout, which held the window (27 Dec 2026). One folded away by a click stays until it has faded.
    private func letGoOfAbsentPlans() {
        guard !motion.isPlaying else { return }
        for id in active where tracker.planOffsets[id] == nil { draw(id, false) }
    }

    private func letGoIfDistant(_ id: Int) {
        guard active.contains(id), !tracker.plans(within: tracker.height).contains(id) else { return }
        draw(id, false)
    }

    var current: Int?
    /// The person is scrolling the list. Its rows take no pointer meanwhile: rows sliding under a still pointer
    /// otherwise make SwiftUI test every hover area of the list on every frame, the scroll's largest cost
    /// (owner, 9 Dec 2026: "scrolling really aint smooth").
    private(set) var isScrolling = false
    @ObservationIgnored private var liveScroll = false
    @ObservationIgnored private var wheelTurns = 0
    /// How long after the wheel's last step its scroll counts as over: a plain mouse wheel has no gesture end.
    @ObservationIgnored var wheelPause: Duration = .milliseconds(150)
    /// The wait for the wheel's latest step to rest, so a spec can await it.
    @ObservationIgnored private(set) var wheelRest: Task<Void, Never>?

    /// A trackpad gesture or a dragged scroller began or ended, momentum included.
    func liveScroll(_ on: Bool) {
        wheelRest?.cancel()
        liveScroll = on
        wheelTurns += 1
        scrolling(on)
    }

    /// Plans of this list whose text is selectable now; see `NewCourseSelectableOnceHovered`. Each list keeps
    /// its own, so scrolling one window's list leaves a selection in another's alone.
    @ObservationIgnored private var heldText: [NewHoverFlag] = []

    /// The pointer reached a plan: its text is selectable until this list next scrolls.
    func holdText(_ flag: NewHoverFlag) {
        guard !flag.holdsText else { return }
        flag.holdsText = true
        lastHeld = flag
        heldText.append(flag)
    }

    /// The plan under a still pointer: its text is selectable again once the scroll that let it go has ended.
    @ObservationIgnored private weak var lastHeld: NewHoverFlag?

    private func releaseText() {
        heldText.forEach { $0.holdsText = false }
        heldText = []
    }

    private func scrolling(_ on: Bool) {
        guard isScrolling != on else { return }
        isScrolling = on
        if on {
            rest?.cancel()
            letGoOfPlace()
            releaseText()
        } else {
            drawRestWhenStill()
            if !holdsStill { catchUp() }
            if let lastHeld, lastHeld.isOn { holdText(lastHeld) }
        }
    }

    /// Draws what changed in the list while it was held still.
    private func catchUp() {
        slots.values.forEach { $0.catchUp() }
        headings.values.forEach { $0.catchUp() }
        (scrollView as? NewCoursePlansScrollView)?.catchUp()
    }

    /// A wheel or trackpad step over the list: scrolling until the wheel rests a moment, or a live scroll ends.
    func wheelTurned() {
        // AppKit sends a definite end for a live gesture, including momentum. Only an
        // unphased wheel needs a timeout, and only its last step can end the scroll.
        guard !liveScroll else { return }
        wheelRest?.cancel()
        wheelTurns += 1
        let turn = wheelTurns
        scrolling(true)
        wheelRest = Task { [weak self, wheelPause] in
            try? await Task.sleep(for: wheelPause)
            guard let self, turn == wheelTurns, !liveScroll else { return }
            scrolling(false)
        }
    }

    /// Where a jump to a plan aims: its start at the landing line, right under the head. The first plan of a
    /// named topic (in a search's results too) brings its header with it; any other plan comes first, and the
    /// head names its topic.
    static func landing(on id: Int, in layout: NewCoursePlansLayout) -> String {
        guard let section = layout.section(containing: id), section.name != nil, section.entries.first?.id == id else {
            return NewCoursePlansTracker.planMarker(id)
        }
        return NewCoursePlansTracker.headerMarker(sectionID: section.id)
    }

    /// A plan's top below the scroller's top edge, while the list holds it.
    func top(of planID: Int) -> CGFloat? { tracker.planOffsets[planID].map { $0 - tracker.scrollOffset } }
    var tops: [Int: CGFloat] { tracker.tops }
    var headerTops: [String: CGFloat] { tracker.headerTops }
    var pendingJump: NewCoursePlansTracker.Jump? { tracker.jump }
    var place: PlansPlace? { tracker.place }
    /// The list will land once it is laid out, and has not yet.
    var awaitsLanding: Bool { tracker.awaitsLanding }

    func plan(_ id: Int, offset: CGFloat?, spaceAbove: CGFloat = 0) {
        if tracker.plan(id, offset: offset, spaceAbove: spaceAbove) { schedule() }
    }

    func header(_ marker: String, offset: CGFloat?) {
        if tracker.header(marker, offset: offset) { schedule() }
    }

    /// The list is moved so that what is on screen stays, not by the person.
    @ObservationIgnored private var isKeepingPlace = false

    private func keepPlace(_ scrollView: NSScrollView, at y: CGFloat) {
        isKeepingPlace = true
        defer { isKeepingPlace = false }
        let clip = scrollView.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    func scrolled(to offset: CGFloat) {
        // A step of a scroll between a change of width and the pass that puts the list back in its place moves the place.
        if isScrolling, !isKeepingPlace, let anchor = reflowAnchor {
            reflowAnchor = (anchor.id, anchor.top + tracker.scrollOffset - offset)
        }
        if tracker.scrolled(to: offset) { schedule() }
        updatePinned()
        trimEndRoom()
    }

    /// Empty room after the list's end, kept so a topic folded from the head can bring its header
    /// to rest under the head when too little is left below to scroll there. It goes as the person scrolls back up,
    /// only ever the part below the window's bottom edge, so nothing on screen moves.
    private(set) var endRoom: CGFloat = 0
    /// Where the list's own content ends, before the room.
    @ObservationIgnored private var contentEnd: CGFloat = 0

    /// A fold is on its way: over the plans still there, the room for it looks like more than the list needs.
    @ObservationIgnored private var awaitsFold = false

    /// Room for a whole window below anything, before a fold that may leave the list too short.
    func keepRoomBelow() {
        endRoom = max(endRoom, tracker.height)
        awaitsFold = true
    }

    func listEnds(at offset: CGFloat) {
        contentEnd = offset
        awaitsFold = false
        trimEndRoom()
    }

    private func trimEndRoom() {
        guard endRoom > 0, !awaitsFold else { return }
        let needed = max(tracker.scrollOffset + tracker.height - contentEnd, 0)
        if needed < endRoom - 0.5 { endRoom = needed < 0.5 ? 0 : needed }
    }

    func layoutChanged(_ outline: NewCoursePlansTracker.Outline) {
        if outline.isSearching, let place = tracker.placeForSearch { beforeSearch = place }
        if tracker.layoutChanged(outline) {
            letGoOfPlace()
            if !outline.isSearching {
                let ids = Set(outline.undated + outline.sections.flatMap(\.planIDs))
                slots = slots.filter { ids.contains($0.key) }
                active.formIntersection(ids)
            }
            schedule()
        }
    }

    func viewportChanged(height: CGFloat) {
        if tracker.viewportChanged(height: height) { schedule() }
    }

    func personScrolled() {
        awaitsFold = false
        (scrollView as? NewCoursePlansScrollView)?.stopGliding()
        letGoOfPlace()
        glide = nil
        tracker.personScrolled()
    }

    /// The plan being read waits to be put back where it was, once the rows have moved.
    var keepsPlace: Bool { reflowAnchor != nil || placeHeld != nil }

    private func letGoOfPlace() {
        reflowAnchor = nil
        placeHeld = nil
    }

    func endJump() {
        glide = nil
        tracker.endJump()
    }

    /// Where the rows below the pinned group start in the content, last time it was laid out.
    @ObservationIgnored private var belowPinned: CGFloat?

    /// The pinned group grew or shrank above the rows: the list moves by the same amount in the same layout
    /// pass, so nothing on screen moves, at the top of the list too (owner, 9 Dec 2026: pinning made the list
    /// jump up and down and flicker while the correction waited a pass). A group growing at the very top goes
    /// up out of sight; one shrinking there stops at the top.
    func pinnedGroupEnds(at offset: CGFloat) {
        defer { belowPinned = offset }
        guard let old = belowPinned, offset != old, let scrollView else { return }
        keepPlace(scrollView, at: max(scrollView.contentView.bounds.minY + offset - old, 0))
    }

    /// What a search finds starts at its first match, wherever the list was.
    func showFirstMatch() {
        personScrolled()
        if let scrollView { keepPlace(scrollView, at: 0) }
    }

    func shouldLand() -> Bool { tracker.shouldLand() }

    func mark(_ id: Int?) {
        if let changed = tracker.mark(id) { publish(changed) }
    }

    /// `plan`: the plan jumped to, which stays the one in view while it stands where the jump leaves it.
    /// `glide`: the jump's first scroll glides there (a pointer click, owner 8 Dec 2026); any correction after it cuts.
    func jump(to marker: String, line: CGFloat? = nil, isRow: Bool, plan: Int? = nil, glide: Animation? = nil) {
        jumpFollowsLines = line == nil
        placeHeld = nil
        let line = line ?? (marker.hasPrefix("plan-") ? planLine : headerLine)
        self.glide = glide
        if let scroll = tracker.startJump(marker: marker, line: line, isRow: isRow, plan: plan) {
            run(scroll)
            if active.isEmpty { updateWindow() }
        }
        // Look again once the list has moved, or at once when it had nothing to move: the jump ends there.
        if tracker.jump != nil { schedule() }
    }

    /// Once the rows now being laid out have all reported.
    private func schedule() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    #if DEBUG
    /// Runs before each pass, so a spec can play a main thread too busy to keep up.
    static var willSettle: (() -> Void)?
    #endif

    private func settle() {
        isScheduled = false
        #if DEBUG
        Self.willSettle?()
        #endif
        var edges = NewCoursePlansTracker.Edges()
        if let scrollView, let document = scrollView.documentView {
            // On a busy Mac this can run before the rows a refresh changed are laid out, and the place kept through it
            // would be used up on where they were.
            if reflowAnchor != nil, tracker.jump == nil { (scrollView as? NewCoursePlansScrollView)?.layOutNews() }
            if let anchor = reflowAnchor, tracker.jump == nil, let offset = tracker.planOffsets[anchor.id] {
                let clip = scrollView.contentView
                // On a busy Mac the rows can say where they are now before the scroll view has grown to hold them, and
                // the list would stop at its old end.
                if offset - anchor.top > document.frame.height - clip.bounds.height {
                    (scrollView.window?.contentView ?? scrollView.superview)?.layoutSubtreeIfNeeded()
                }
                let y = max(0, min(offset - anchor.top, document.frame.height - clip.bounds.height))
                keepPlace(scrollView, at: y)
                tracker.scrolled(to: clip.bounds.minY)
            }
            reflowAnchor = nil
            let bounds = scrollView.contentView.bounds
            edges.atStart = bounds.minY <= 0.5
            edges.atEnd = bounds.maxY >= document.frame.height - 0.5
        }
        NewCourseRenders.note(.settle)
        let (changed, scroll) = tracker.settle(edges: edges)
        updatePinned()
        letGoOfAbsentPlans()
        updateWindow()
        if let changed { publish(changed) }
        if let current, let top = top(of: current) { lastReading = (current, top, tracker.scrollOffset) }
        else { lastReading = nil }
        if let scroll {
            run(scroll)
            if active.isEmpty { updateWindow() }
        }
    }

    /// The jump's first scroll glides when it asked to, with no re-aiming until it ends; every other scroll cuts.
    private func run(_ scroll: NewCoursePlansTracker.Scroll) {
        guard let glide else {
            perform(scroll, nil) {}
            return
        }
        self.glide = nil
        tracker.glide(true)
        glideCount += 1
        let count = glideCount
        perform(scroll, glide) { [weak self] in
            guard let self, count == glideCount, tracker.isGliding else { return }
            tracker.glide(false)
            schedule()
        }
    }

    private func publish(_ state: NewCoursePlansTracker.Published) {
        if current != state.current { current = state.current }
    }
}

/// Tells the list when the person scrolls it: the scroller dragged or flicked, the wheel or trackpad over it,
/// or a key that scrolls. A jump still being aimed stops at any of them, so it never pulls the list back.
private struct NewCoursePlansScrollWatch: NSViewRepresentable {
    let positions: NewCoursePlanPositions

    func makeNSView(context: Context) -> WatchView { WatchView(positions: positions) }
    func updateNSView(_ view: WatchView, context: Context) { view.positions = positions }

    final class WatchView: NSView {
        weak var positions: NewCoursePlanPositions?
        private var observers: [NSObjectProtocol] = []
        private var monitor: Any?
        /// Page Up, Page Down, Home, End, the up and down arrows and Space.
        private static let scrollKeys: Set<UInt16> = [116, 121, 115, 119, 125, 126, 49]

        init(positions: NewCoursePlanPositions) {
            self.positions = positions
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            positions?.isOnScreen(window != nil)
            guard let window, let scroll = enclosingScrollView else { return }
            positions?.scrollView = scroll
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positions?.liveResize(true) }
            })
            observers.append(center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positions?.liveResize(false) }
            })
            for (name, resizes) in [(Notification.Name.readerResizeWillStart, true), (.readerResizeDidEnd, false)] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.positions?.liveResize(resizes) }
                })
            }
            observers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NewCourseScrolling.begin(self)
                    self.positions?.liveScroll(true)
                    self.positions?.personScrolled()
                }
            })
            observers.append(center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NewCourseScrolling.end(self)
                    self.positions?.liveScroll(false)
                }
            })
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            guard let window, event.window === window, let scroll = enclosingScrollView else { return }
            guard positions?.pendingJump != nil || event.type == .scrollWheel else { return }
            switch event.type {
            case .scrollWheel:
                let point = scroll.convert(event.locationInWindow, from: nil)
                guard scroll.bounds.contains(point) else { return }
                // Another scroller can be in front, as another tab of the course, and its wheel is not the list's. Hit-testing
                // the window costs a walk of every row, too much for each wheel step, so it is asked only while a jump or a
                // place would be lost; otherwise such a wheel only keeps the list's rows from the pointer a moment longer.
                if positions?.pendingJump != nil || positions?.keepsPlace == true,
                   let hit = window.contentView?.hitTest(window.contentView?.convert(event.locationInWindow, from: nil) ?? .zero),
                   let other = hit.enclosingScrollView, other !== scroll { return }
                positions?.wheelTurned()
                if positions?.pendingJump != nil { positions?.personScrolled() }
            case .keyDown where Self.scrollKeys.contains(event.keyCode):
                positions?.personScrolled()
            default:
                break
            }
        }

        /// Also ends a live scroll this list never heard the end of, as when it leaves the screen mid-scroll.
        private func stop() {
            NewCourseScrolling.end(self)
            positions?.liveScroll(false)
            positions?.liveResize(false)
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// The room kept after the list's end; only this reads it, so it changing redraws nothing else.
private struct NewCourseEndRoom: View {
    let positions: NewCoursePlanPositions

    var body: some View {
        Color.clear.frame(height: positions.endRoom).accessibilityHidden(true)
    }
}

/// Whether the person is scrolling a course list live, so hover on rows passing under the pointer skips work.
/// Each list counts on its own, so one window's list ending or leaving never ends another's scroll.
@MainActor enum NewCourseScrolling {
    private static var lists: Set<ObjectIdentifier> = []
    static var isLive: Bool { !lists.isEmpty }

    static func begin(_ list: AnyObject) { lists.insert(ObjectIdentifier(list)) }
    static func end(_ list: AnyObject) { lists.remove(ObjectIdentifier(list)) }
}

/// The Plans tab. It reads only this course's plans, topics and loading state and hands them on, so another
/// course loading redraws this view and not the list.
struct NewCoursePlansView: View {
    @Environment(AppModel.self) private var model

    let course: Course
    let query: String
    let width: CGFloat
    let height: CGFloat
    let todayRequests: Int
    var overviewOpen = true
    var showDescriptions = false
    var headLayout: NewCourseHeadLayout?
    var endSearch: () -> Void = {}

    var body: some View {
        NewCoursePlansList(
            course: course, account: model.accountKey, plans: model.plans[course.courseId] ?? [], topics: model.topics[course.courseId] ?? [],
            state: model.plansState[course.courseId] ?? CollectionState(), query: query, width: width, height: height,
            todayRequests: todayRequests, overviewOpen: overviewOpen, showDescriptions: showDescriptions,
            headLayout: headLayout, endSearch: endSearch
        )
    }
}

/// Every minute on the minute; a spec may play shorter minutes.
struct NewCoursePlansClock: TimelineSchedule {
    let minute: TimeInterval

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if minute == 60 {
            var minutes = EveryMinuteTimelineSchedule().entries(from: start, mode: mode).makeIterator()
            return AnyIterator { minutes.next() }
        }
        var ticks = PeriodicTimelineSchedule(from: start, by: minute).entries(from: start, mode: mode).makeIterator()
        return AnyIterator { ticks.next() }
    }
}

/// Opens a plan asked for from elsewhere (Home, search, a link). Only this reads which plan was opened, so
/// opening one, in any course, redraws this and not the list.
private struct NewCoursePlanRequestWatch: View {
    @Environment(Navigation.self) private var navigation
    let courseId: Int
    let open: (Int) -> Void

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: navigation.planRequest(in: courseId)) { _, request in
                if let planID = request?.planId { open(planID) }
            }
            .accessibilityHidden(true)
    }
}

struct NewCoursePlansList: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.courseTabActive) private var isTabActive
    /// Empty until the person picks one.
    @AppStorage("coursePlansOverviewOrder") private var overviewOrder = ""
    @AppStorage private var pinnedStored: String
    @AppStorage private var collapsedStored: String
    @State private var memo = Memo<LayoutKey, NewCoursePlansLayout>()
    @State private var positions: NewCoursePlanPositions
    @AppStorage private var overviewOpen: Bool
    let showDescriptions: Bool
    /// How the next fold or unfold plays: set by a pointer click, nil for the keyboard and a jump.
    @State private var foldAnimation: Animation?
    @FocusState private var focusedRow: String?
    /// A row reached by keyboard comes to rest where a jump puts a plan.
    @State private var cursor = NewCourseListCursor(topInset: NewCoursePlanPositions.landingLine)

    let course: Course
    let plans: [PlanPreview]
    let topics: [LaerCore.Topic]
    let state: CollectionState
    let query: String
    let paneWidth: CGFloat
    let paneHeight: CGFloat
    private var hasIndex: Bool { overviewOpen && fitsOverview && !plans.isEmpty && (NewCourseText.words(query).isEmpty || hasSearchIndex) }
    @State private var hasSearchIndex = false
    /// Room for the overview beside a narrow plan column, including its hanging topic chevron. Without it there is no
    /// overview at all, only the tick rail (owner, 23 Dec 2026).
    private var fitsOverview: Bool { paneWidth >= NewCourseOverview.panelWidth + NewCourseMetrics.half - 2 * NewCourseMetrics.railClearance }
    private var indexWidth: CGFloat { hasIndex ? NewCourseOverview.panelWidth : 0 }
    private var order: NewCourseOverviewOrder { .effective(stored: overviewOrder, plans: plans) }
    private var width: CGFloat { paneWidth - indexWidth }
    /// The list's height below the head's lower edge, its content's top line. The scroller itself reaches the canvas's
    /// top (see `NewCoursePlansChrome`).
    private var height: CGFloat { max(paneHeight - NewCourseHead.band, 0) }
    let todayRequests: Int
    let headLayout: NewCourseHeadLayout?
    let endSearch: () -> Void

    init(
        course: Course, account: String?, plans: [PlanPreview], topics: [LaerCore.Topic], state: CollectionState, query: String,
        width: CGFloat, height: CGFloat, todayRequests: Int, overviewOpen: Bool, showDescriptions: Bool = false,
        headLayout: NewCourseHeadLayout? = nil, endSearch: @escaping () -> Void = {}
    ) {
        self.headLayout = headLayout
        self.endSearch = endSearch
        _overviewOpen = AppStorage(wrappedValue: overviewOpen, Self.overviewOpenKey)
        self.showDescriptions = showDescriptions
        _positions = State(initialValue: NewCoursePlanPositions(showDescriptions: showDescriptions))
        self.course = course
        self.plans = plans
        self.topics = topics
        self.state = state
        self.query = query
        paneWidth = width
        paneHeight = height
        self.todayRequests = todayRequests
        _pinnedStored = AppStorage(wrappedValue: "", CoursePreference.pinnedPlans.key(courseId: course.courseId, account: account))
        _collapsedStored = AppStorage(wrappedValue: "", CoursePreference.foldedTopics.key(courseId: course.courseId, account: account))
    }

    private struct LayoutKey: Equatable {
        var plans: [PlanPreview]
        var topics: [LaerCore.Topic]
        var minute: Date
        var pinned: String
        var query: String
        var zones: NewCoursePlanZones
        var locale: Locale
        var site: URL?
        var lastOpened: [String]
    }

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
    private var zones: NewCoursePlanZones { .init(mac: timeZone, school: model.profileTimeZone) }
    private var showsSpine: Bool { width >= NewCourseMetrics.wide }
    private var column: NewCoursePlansColumn {
        NewCoursePlansColumn(
            showsSpine: showsSpine, width: width,
            railless: !NewCourseText.words(query).isEmpty && !hasSearchIndex
        )
    }

    private func layout(now: Date) -> NewCoursePlansLayout {
        let opened = model.recentFiles.filter { $0.resource.courseId == course.courseId }.map(\.resource.id)
        let key = LayoutKey(
            plans: plans, topics: topics, minute: now, pinned: pinnedStored,
            query: query, zones: zones, locale: locale, site: model.site?.baseURL, lastOpened: opened
        )
        return memo.value(for: key) {
            NewCoursePlansLayout.make(
                plans: key.plans, topics: key.topics, now: now, pinned: NewCoursePins.decode(key.pinned),
                query: key.query, zones: key.zones, locale: locale, site: key.site, lastOpened: key.lastOpened
            )
        }
    }

    var body: some View {
        TimelineView(NewCoursePlansClock(minute: Self.minute)) { context in
            let now = context.date
            let _ = NewCourseRenders.note(.minute)
            content(layout(now: now))
        }
        .task { await load() }
        // Left open since the morning, the list still shows what the teacher has changed by now. Every plan is a read
        // of its own, so only a list on screen asks, and once an hour.
        .onChange(of: model.staleChecks) {
            guard isTabActive, !model.viewerIsFull, !model.readerIsFocused,
                  SnapshotFreshness.isDue(lastSuccess: state.lastSuccess, after: 3600) else { return }
            Task { await load() }
        }
        .courseRefresh { await load(force: true) }
        .accessibilityIdentifier("course.plans")
    }

    private func load(force: Bool = false) async {
        async let plans: Void = model.loadPlans(courseId: course.courseId, force: force)
        async let topics: Void = model.loadTopics(courseId: course.courseId, force: force)
        _ = await (plans, topics)
    }

    // MARK: Content

    private func content(_ layout: NewCoursePlansLayout) -> some View {
        NewCoursePlansScroller(
            positions: positions, chrome: chrome, room: room(chrome), key: listKey(layout), centred: showsSpine && !layout.isEmpty
        ) {
            list(layout)
        } top: {
            NewCoursePlansTopLayer(pinned: positions.pinned, chrome: chrome, tokens: tokens) {
                pinnedHeading($0, in: layout, chrome: self.chrome(layout))
            }
        }
        .modifier(NewCourseFileListKeys(
            cursor: cursor, label: "Plans", items: { Self.files(rows(layout), courseId: course.courseId).map(\.item) },
            start: { firstFile(in: $0, layout: layout) },
            approach: { item in
                // Once the person has scrolled far away, the row's plan comes back first, as in Finder.
                guard let planID = item.planID, !positions.isDrawn(planID) else { return }
                jump(to: planID, layout: layout)
            },
            open: { item, openURL in
                guard let row = Self.files(rows(layout), courseId: course.courseId).first(where: { $0.item == item }) else { return }
                cursor.opened = item.id
                row.file.open(courseId: course.courseId, plan: row.plan, navigation: navigation, openURL: openURL)
            }
        ))
        .onKeyPress(keys: [.pageDown, .pageUp, .space, .home, .end], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]),
                  let scroll = positions.scrollView as? NewCoursePlansScrollView else { return .ignored }
            return scroll.scroll(with: press.key, shift: press.modifiers.contains(.shift)) ? .handled : .ignored
        }
        .onChange(of: height, initial: true) {
            positions.viewportChanged(height: height)
        }
        .onChange(of: chrome(layout), initial: true) { _, chrome in
            positions.setLines(plan: chrome.planLine, header: chrome.headerLine, inset: chrome.inset, topReach: chrome.headingReach - chrome.inset)
            cursor.topInset = chrome.coveredTop
            if headLayout?.titleRoom != chrome.titleRoom { headLayout?.titleRoom = chrome.titleRoom }
        }
        .onDisappear { headLayout?.titleRoom = nil }
        .onChange(of: outline(layout), initial: true) { _, outline in positions.layoutChanged(outline) }
        .onChange(of: layout.landingPlanID, initial: true) { _, _ in
            positions.layoutChanged(outline(layout))
            guard positions.shouldLand() else { return }
            navigation.showsPlans(positions, courseId: course.courseId)
            // Back returns to where the person was, ahead of the plan they first opened there.
            if let place = navigation.takeReturningPlans(courseId: course.courseId), isRow(place.planID, in: layout) {
                positions.jump(to: NewCoursePlansTracker.planMarker(place.planID), line: place.top, isRow: true)
                return
            }
            // A plan opened from elsewhere before this list existed is where it lands.
            if let planID = navigation.openedPlanId(in: course.courseId), layout.section(containing: planID) != nil
                || layout.undated.contains(where: { $0.id == planID }) {
                jump(to: planID, layout: layout)
            } else {
                land(layout)
            }
        }
        .onChange(of: layout.isSearching && layout.entriesInOrder.count > 5, initial: true) { _, many in
            hasSearchIndex = many
        }
        .onChange(of: layout.isSearching) { _, searching in
            positions.layoutChanged(outline(layout))
            if searching {
                cursor.opened = nil
            } else {
                leaveSearch(layout)
            }
        }
        // Each new search, not each new layout: a refresh leaves the person where they are in the results.
        .onChange(of: NewCourseText.words(query)) {
            guard layout.isSearching else { return }
            // Takes note of where the list was first.
            positions.layoutChanged(outline(layout))
            positions.showFirstMatch()
        }
        // A refresh, or the reading lists of a course read for the first time, can make the plans above taller.
        .onChange(of: plans) { positions.keepReadingPlace() }
        .onChange(of: showDescriptions) { _, shown in
            positions.setDescriptions(shown)
        }
        .onChange(of: todayRequests) { land(layout, glide: pointerGlide) }
        .background(NewCoursePlanRequestWatch(courseId: course.courseId) { jump(to: $0, layout: layout) })
        .padding(.leading, indexWidth)
        .overlay(alignment: .topLeading) {
            if !layout.isEmpty && (!layout.isSearching || hasSearchIndex) {
                overview(layout)
                .frame(width: hasIndex ? indexWidth : nil)
                .padding(.top, NewCourseHead.band)
            }
        }
    }

    /// All the overview is built from. Its width is its own, so while the list's changes it is not looked at.
    private struct OverviewKey: Equatable {
        var layout: NewCoursePlansLayout
        var tokens: NewUITokens
        var isOpen: Bool?
        var order: NewCourseOverviewOrder
        var height: CGFloat
        /// What a click on a plan in it goes by.
        var folded: String
        var reducesMotion: Bool
    }

    /// Left as it is for as long as its key is the same. SwiftUI holds the view: kept by the list, it would keep the list.
    private struct KeptOverview: View, Equatable {
        nonisolated let key: OverviewKey
        let overview: NewCourseOverview

        nonisolated static func == (one: Self, other: Self) -> Bool { one.key == other.key }

        var body: some View { overview }
    }

    private func overview(_ layout: NewCoursePlansLayout) -> some View {
        let height = hasIndex ? height : max(height - Space.s24, 120)
        let key = OverviewKey(layout: layout, tokens: tokens, isOpen: fitsOverview ? overviewOpen : nil, order: order, height: height,
                              folded: collapsedStored, reducesMotion: reduceMotion)
        return KeptOverview(key: key, overview: NewCourseOverview(
            courseId: course.courseId, layout: layout, positions: positions,
            hue: tokens.courseColors(for: course.courseId), isOpen: fitsOverview ? $overviewOpen : nil,
            order: Binding(get: { order },
                           set: { overviewOrder = $0.rawValue }),
            availableHeight: height,
            select: { jump(to: $0, layout: layout, glide: pointerGlide) }
        )).equatable()
    }

    #if DEBUG
    /// How often the list looks at the clock: every minute, or quicker while a spec plays minutes passing.
    static var minute: TimeInterval = 60
    #else
    static let minute: TimeInterval = 60
    #endif

    static let overviewOpenKey = "coursePlansOverviewOpen"
    /// The list's own content: rows report where they sit in it, which changes only when the layout does.
    nonisolated static let contentSpace = "course-plans-content"

    /// What the position logic needs to know of the layout.
    private func outline(_ layout: NewCoursePlansLayout) -> NewCoursePlansTracker.Outline {
        NewCoursePlansTracker.Outline(
            undated: layout.undated.map(\.id),
            sections: layout.sections.map {
                .init(id: $0.id, name: $0.name,
                      planIDs: $0.entries.map(\.id))
            },
            isSearching: layout.isSearching, firstPlanRow: firstPlanRow(layout), landingPlanID: layout.landingPlanID
        )
    }

    /// Where the plans' text starts across the course pane, where a pinned topic's text starts too.
    private var topicLeading: CGFloat { indexWidth + column.textLeading }

    /// How the list's top meets the head, and where its topics pin.
    private var chrome: NewCoursePlansChrome {
        NewCoursePlansChrome.make(leading: topicLeading, controlsMinX: headLayout?.controlsRoom.map { paneWidth - $0 },
                                  searchRoom: headLayout?.searchRoom ?? 0, indexWidth: indexWidth)
    }

    /// The widths the list's rows have now.
    private func room(_ chrome: NewCoursePlansChrome) -> NewCoursePlansRoom {
        NewCoursePlansRoom(list: width, text: column.textWidth, heading: .init(column: column, line: chrome.headingRoom))
    }

    /// All that the list's content depends on. Its width is not in it: that goes to the rows (`NewCoursePlansRoom`), and the
    /// rest of the list is not even looked at when only the width changes.
    private func listKey(_ layout: NewCoursePlansLayout) -> NewCoursePlansListKey {
        NewCoursePlansListKey(
            layout: layout, course: course, state: state, query: query, folded: collapsedStored, foldAnimation: foldAnimation,
            tokens: tokens, inset: chrome.inset, showsSpine: showsSpine, leading: column.leading,
            bleed: NewCourseMetrics.cardBleed(for: width), fileLines: fileLines, reducesMotion: reduceMotion,
            hasReadPlans: layout.isEmpty && hasReadPlans
        )
    }

    private var fileLines: Int { width < NewCourseOverview.panelWidth ? 4 : 2 }

    /// With no heading that pins (no named topic and nothing undated), the name has nothing to make room for.
    private func chrome(_ layout: NewCoursePlansLayout) -> NewCoursePlansChrome {
        var chrome = chrome
        if layout.undated.isEmpty, !layout.sections.contains(where: { $0.name != nil }) {
            chrome.titleRoom = indexWidth > 0 ? indexWidth - Space.s12 - Space.pageEdge : nil
        }
        return chrome
    }

    /// A jump made by a pointer click glides there (owner, 8 Dec 2026); the keyboard and Reduce Motion cut.
    private var pointerGlide: Animation? {
        NewHomeInput.pointerAnimation(Motion.reveal, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
    }

    private func land(_ layout: NewCoursePlansLayout, glide: Animation? = nil) {
        guard let id = layout.landingPlanID else { return }
        // The list opens on the plan before the next one, but the next is the one the course is at.
        let mark = layout.nextPlanID ?? id
        positions.mark(mark)
        reveal(id, layout: layout, holding: mark, glide: glide)
    }

    /// A cleared search leaves the list where it was, or at the plan whose file was opened from the results.
    private func leaveSearch(_ layout: NewCoursePlansLayout) {
        let place = positions.takePlaceBeforeSearch()
        if let plan = cursor.opened.flatMap({ Int($0.prefix { $0 != "/" }) }) {
            jump(to: plan, layout: layout)
        } else if let place {
            positions.jump(to: place.marker, line: place.top, isRow: outline(layout).holds(place.marker))
        }
    }

    private func jump(to planID: Int, layout: NewCoursePlansLayout, glide: Animation? = nil) {
        positions.mark(planID)
        reveal(planID, layout: layout, holding: planID, glide: glide)
    }

    /// Scrolls to a plan. A folded topic that holds it opens first, and the scroll waits for its plans to be laid out.
    /// `holding`: the plan that stays the one in view while it stands where the scroll leaves it.
    private func reveal(
        _ planID: Int, layout: NewCoursePlansLayout, holding: Int?, glide: Animation? = nil
    ) {
        if let key = Self.foldKey(of: planID, in: layout), folded(layout).contains(key) {
            foldAnimation = nil
            NewHomeInput.animate(nil) {
                collapsedStored = NewCourseCollapsedTopics.expanding(key, in: collapsedStored)
            }
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                scroll(toPlan: planID, layout: layout, holding: holding, glide: glide)
            }
        } else {
            scroll(toPlan: planID, layout: layout, holding: holding, glide: glide)
        }
    }

    /// A plan's start goes right under the head. The first plan of a topic brings its header with it.
    private func scroll(toPlan id: Int, layout: NewCoursePlansLayout, holding: Int?, glide: Animation?) {
        let marker = NewCoursePlanPositions.landing(on: id, in: layout)
        // A laid-out row is reached by its marker, which lands exactly; one not laid out yet only by its row.
        positions.jump(to: marker, isRow: isRow(id, in: layout), plan: holding, glide: glide)
    }

    /// Whether the list holds the plan as a row: it is there, and not in a folded topic.
    private func isRow(_ id: Int, in layout: NewCoursePlansLayout) -> Bool {
        Self.foldKey(of: id, in: layout).map { !folded(layout).contains($0) } ?? (layout.section(containing: id) != nil)
    }

    private func toggleFold(_ foldKey: String, marker: String?) {
        positions.endJump()
        // A header scrolled up out of sight (folded from the head, which names its topic) comes to rest right
        // under the head as its plans fold away, at once: otherwise they fold away leaving the list wherever
        // the next topic happens to land.
        if let marker, let top = positions.headerTops[marker], top < positions.headerLine - 0.5,
           !NewCourseCollapsedTopics.decode(collapsedStored).contains(foldKey) {
            foldAnimation = nil
            NewHomeInput.animate(nil) {
                positions.keepRoomBelow()
                collapsedStored = NewCourseCollapsedTopics.toggling(foldKey, in: collapsedStored)
            }
            positions.jump(to: marker, isRow: true)
            return
        }
        // The stored value reaches the view after this transaction, so the list animates on it.
        foldAnimation = NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)
        collapsedStored = NewCourseCollapsedTopics.toggling(foldKey, in: collapsedStored)
    }

    private func list(_ layout: NewCoursePlansLayout) -> some View {
        let _ = NewCourseRenders.track(positions)
        let chrome = chrome(layout)
        // Keep the markers and measured heights in document coordinates, even when a plan's
        // controls are out of range. Never ask a lazy stack to estimate variable-height rows.
        // Make the stack the scroll view's direct content, so scrollTo uses the same coordinates as the rows.
        // The content starts below the head's band: what the list reads is measured from there.
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: chrome.inset).accessibilityHidden(true)
            listRows(layout)
        }
    }

    /// Each row has its width from its slot or `positions.room`, and none from the list.
    private func listRows(_ layout: NewCoursePlansLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows(layout)) { row in
                Group {
                    switch row {
                    case .empty:
                        // Under the head's fade, as the other tabs' top margin puts theirs.
                        NewCoursePlansWideRow(positions: positions, fillsList: true) { width in
                            // Centred across the list tabs' full-width column, so "No results" sits mid-pane as in Resources.
                            emptyState(state: state).padding(.top, NewCourseHead.fade).newCourseListColumn(width: width)
                        }
                    case .pinned:
                        NewCoursePlansWideRow(positions: positions) { _ in pinnedGroup(layout) }
                    case .belowPinned:
                        // Where the rows below the pinned group start: it moves only as the group comes and goes.
                        Color.clear.frame(height: 0)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: {
                                positions.pinnedGroupEnds(at: $0)
                            }
                    case .heading(_, let title, let range, let past, let topSpace, let fold, let marker, let contents):
                        let slot = positions.heading(marker ?? row.id)
                        VStack(alignment: .leading, spacing: 0) {
                            if let marker { scrollMarker(marker) }
                            NewCoursePlansOwnRow(
                                slot: slot, positions: positions, height: NewCourseMetrics.topicHeaderHeight,
                                key: .init(tokens: tokens, title: title, range: range, past: past, isOpen: fold?.isOpen,
                                           foldKey: fold?.foldKey, contents: contents),
                                act: { toggleFold($0, marker: marker) }
                            ) { [weak slot] room in
                                heading(title, range: range, past: past, fold: fold, contents: contents, room: room) {
                                    slot?.act($0)
                                }
                            }
                        }
                        .padding(.top, topSpace)
                        .modifier(HeaderTop(marker: marker, topSpace: topSpace) { marker, top in
                            positions.header(marker, offset: top)
                        })
                    case .now(let id, let spaceAbove):
                        NewCoursePlansOwnRow(
                            slot: positions.heading(id), positions: positions, height: Self.nowHeight, key: .init(tokens: tokens)
                        ) { _ in nowLine }
                        .padding(.top, spaceAbove)
                    case .plan(let entry, let spaceAbove):
                        plan(entry, spaceAbove: spaceAbove)
                            .transition(.opacity)
                    }
                }
                .padding(.leading, row.isEmptyState ? 0 : column.leading)
            }
            Color.clear.frame(height: 80)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).maxY } action: {
                    positions.listEnds(at: $0)
                }
            NewCourseEndRoom(positions: positions)
        }
        .coordinateSpace(name: Self.contentSpace)
        .background(NewCoursePlansScrollWatch(positions: positions))
        .reportsMotion(to: positions.motion)
        .animation(foldAnimation, value: collapsedStored)
    }

    /// One row of the list. Its id is what a jump scrolls to before the row has reported where it sits; after
    /// that the row's zero-height marker is, which lands exactly.
    enum Row: Identifiable {
        case empty
        case pinned
        case belowPinned
        /// `contents` is set while the topic is folded.
        case heading(id: String, title: String, range: String?, past: Bool, topSpace: CGFloat,
                     fold: (isOpen: Bool, foldKey: String)?, marker: String?, contents: NewCourseTopicContents?)
        case now(id: String, spaceAbove: CGFloat)
        case plan(NewCoursePlanEntry, spaceAbove: CGFloat)

        var isEmptyState: Bool {
            if case .empty = self { true } else { false }
        }

        /// The scroll marker of a heading that pins.
        var marker: String? {
            if case .heading(_, _, _, _, _, _, let marker, _) = self { marker } else { nil }
        }

        var id: String {
            switch self {
            case .empty: "empty"
            case .pinned: "pinned"
            case .belowPinned: "below-pinned"
            case .heading(let id, _, _, _, _, _, _, _): id
            case .now(let id, _): id
            case .plan(let entry, _): NewCoursePlansTracker.rowID(NewCoursePlansTracker.planMarker(entry.id))
            }
        }
    }

    /// The topics folded away, none while searching.
    private func folded(_ layout: NewCoursePlansLayout) -> Set<String> {
        layout.isSearching ? [] : NewCourseCollapsedTopics.decode(collapsedStored)
    }

    private func isFolded(_ section: NewCoursePlansLayout.Section, in folded: Set<String>) -> Bool {
        Self.isFolded(section, in: folded)
    }

    private static func isFolded(_ section: NewCoursePlansLayout.Section, in folded: Set<String>) -> Bool {
        section.name != nil && folded.contains(section.foldKey)
    }

    /// The key a plan folds under: its section's, or Undated's. Nil for a plan in a section without a header.
    private static func foldKey(of planID: Int, in layout: NewCoursePlansLayout) -> String? {
        if layout.undated.contains(where: { $0.id == planID }) { return NewCourseCollapsedTopics.undatedKey }
        return layout.section(containing: planID).flatMap { $0.name != nil ? $0.foldKey : nil }
    }

    private func rows(_ layout: NewCoursePlansLayout) -> [Row] {
        Self.rows(layout, folded: folded(layout), cardBleed: NewCourseMetrics.cardBleed(for: width))
    }

    /// The rows in reading order. A folded topic's plans are not rows.
    static func rows(_ layout: NewCoursePlansLayout, folded: Set<String>, cardBleed: CGFloat) -> [Row] {
        var rows: [Row] = []
        if !layout.pinned.isEmpty { rows.append(.pinned) }
        rows.append(.belowPinned)
        // Below the anchor, so the state growing from a spinner to a failure is not read as the pinned group
        // resizing (an empty list has nothing pinned).
        if layout.isEmpty { rows.append(.empty) }
        if !layout.undated.isEmpty {
            // Undated folds as a topic does (owner, 8 Dec 2026).
            let key = NewCourseCollapsedTopics.undatedKey
            let isFolded = !layout.isSearching && folded.contains(key)
            rows.append(.heading(id: "undated", title: String(localized: "Undated"), range: nil, past: false,
                                 topSpace: layout.pinned.isEmpty ? 0 : 38,
                                 fold: layout.isSearching ? nil : (isOpen: !isFolded, foldKey: key),
                                 marker: NewCoursePlansTracker.undatedMarker,
                                 contents: isFolded ? NewCourseTopicContents(layout.undated) : nil))
            if !isFolded { rows += layout.undated.map { .plan($0, spaceAbove: 20) } }
        }
        for section in layout.sections {
            let nowFirst = layout.now == .beforeSection(section.id)
            if nowFirst { rows.append(.now(id: "now", spaceAbove: 32)) }
            let isFolded = isFolded(section, in: folded)
            if let name = section.name {
                let marker = "section-\(section.id)"
                // One open plan says its own date; folded, the header is the only place left for it.
                let range = section.entries.count == 1 && !isFolded ? nil : section.range
                // After the now line a header gets the same clear space the line has above it.
                rows.append(.heading(id: NewCoursePlansTracker.rowID(marker), title: name, range: range, past: section.isPast,
                                     topSpace: nowFirst ? 32 : 38,
                                     fold: layout.isSearching ? nil : (isOpen: !isFolded, foldKey: section.foldKey),
                                     marker: marker, contents: isFolded ? NewCourseTopicContents(section.entries) : nil))
            }
            if isFolded {
                // The line stays in view when the plans it sat among are folded away.
                if case .beforeEntry(let id, _) = layout.now, id == section.id { rows.append(.now(id: "now", spaceAbove: 14)) }
                continue
            }
            for (position, entry) in section.entries.enumerated() {
                if layout.now == .beforeEntry(sectionID: section.id, index: position) {
                    rows.append(.now(id: "now", spaceAbove: 32))
                }
                rows.append(.plan(entry, spaceAbove: spaceAbove(entry, position: position, in: section, cardBleed: cardBleed)))
            }
        }
        return rows
    }

    /// The files of the plans drawn in the list, in reading order, for the arrow keys. A pinned plan's files are
    /// at its place in the list.
    static func files(
        _ rows: [Row], courseId: Int
    ) -> [(item: NewCourseListItem, file: NewCourseFile, plan: PlanPreview?)] {
        rows.flatMap { row in
            guard case .plan(let entry, _) = row else { return [(item: NewCourseListItem, file: NewCourseFile, plan: PlanPreview?)]() }
            return entry.files(courseId: courseId).map {
                (NewCourseListItem(id: $0.id, planID: entry.id), $0.file, $0.file.element == nil ? nil : entry.plan)
            }
        }
    }

    /// Where the arrow keys begin: the first file at or after the plan in view.
    private func firstFile(in items: [NewCourseListItem], layout: NewCoursePlansLayout) -> String? {
        let order = layout.undated.map(\.id) + layout.sections.flatMap { $0.entries.map(\.id) }
        guard let current = positions.current ?? layout.landingPlanID, let from = order.firstIndex(of: current) else {
            return items.first?.id
        }
        let ahead = Set(order[from...])
        return (items.first { $0.planID.map(ahead.contains) ?? false } ?? items.last)?.id
    }

    /// The space above a plan. Right under a topic header it is 20 pt to the plan's text, or to the raised
    /// card's edge, which reaches `cardBleed` past the text.
    private static func spaceAbove(
        _ entry: NewCoursePlanEntry, position: Int, in section: NewCoursePlansLayout.Section, cardBleed: CGFloat
    ) -> CGFloat {
        guard position == 0, section.name != nil else { return 34 }
        return entry.phase == .next ? 20 + cardBleed : 20
    }

    private var hasReadPlans: Bool { model.plans[course.courseId]?.contains { $0.columns != nil } == true }

    @ViewBuilder private func emptyState(state: CollectionState) -> some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        // Only a list that was read, or a saved one shown offline, can have no results; before that, its load
        // (or its failure) shows instead, as in Resources. Plans whose reading lists are unread are not that yet.
        let isRead = hasReadPlans
        if !text.isEmpty, state.lastSuccess != nil || isRead {
            NewCourseTabState(icon: Symbol.search, content: .message("No results for “\(text)”"))
        } else {
            NewCourseTabState(
                icon: Symbol.plans,
                content: .collection(state, empty: "No plans", failed: "Plans couldn’t be loaded")
            ) { await load(force: true) }
        }
    }

    // MARK: Pieces

    /// A heading. A topic's carries a leading chevron hung in the margin, so the title keeps the plans' edge,
    /// and folding it hides its plans but not its name or date span.
    /// A heading with a marker pins (see `NewCoursePlansChrome`): `pinnedHeading` takes its place, so it fits the room it
    /// pins into before it gets there and nothing changes as it does.
    @ViewBuilder
    private func heading(
        _ title: String, range: String?, past: Bool, fold: (isOpen: Bool, foldKey: String)? = nil,
        contents: NewCourseTopicContents? = nil, room: NewCoursePlansRoom.Heading, toggle: @escaping (String) -> Void = { _ in }
    ) -> some View {
        NewCourseTopicHeading(tokens: tokens, title: title, range: range, past: past, fold: fold, toggle: toggle,
                              textWidth: room.title, contents: contents)
            .frame(maxWidth: room.line ?? .infinity, alignment: .leading)
    }

    /// The heading of a topic, held under the head over its plans.
    @ViewBuilder private func pinnedHeading(_ marker: String, in layout: NewCoursePlansLayout, chrome: NewCoursePlansChrome) -> some View {
        ForEach(rows(layout).filter { $0.marker == marker }) { row in
            if case .heading(_, let title, let range, let past, _, let fold, _, let contents) = row {
                heading(title, range: range, past: past, fold: fold, contents: contents,
                        room: .init(column: column, line: chrome.headingRoom)) { toggleFold($0, marker: marker) }
                    // Across the whole line it may take, so a plan's longer lines never show beside its words.
                    .frame(maxWidth: chrome.headingRoom ?? .infinity, alignment: .leading)
                    .background(alignment: .leading) {
                        NewCourseTitleBacking(tokens: tokens)
                            .padding(.leading, fold == nil ? 0 : -NewCourseTopicHeading.chevronWidth)
                            .padding(.top, -chrome.backingAbove)
                    }
                    .modifier(column)
            }
        }
    }

    /// Follows where a topic header's scroll marker sits in the content while the list holds the header.
    private struct HeaderTop: ViewModifier {
        let marker: String?
        let topSpace: CGFloat
        let moved: (String, CGFloat?) -> Void

        func body(content: Content) -> some View {
            if let marker {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(NewCoursePlansList.contentSpace)).minY } action: {
                        moved(marker, $0 + topSpace)
                    }
                    .onDisappear { moved(marker, nil) }
            } else {
                content
            }
        }
    }

    /// A zero-height spot to scroll to. Scrolling aligns a fraction of the target with the same fraction of
    /// the viewport, so a tall target lands off by that fraction of its height; a spot with none lands where asked.
    private func scrollMarker(_ id: String) -> some View {
        Color.clear.frame(height: 0).id(id)
    }

    private static let nowHeight: CGFloat = 7

    private var nowLine: some View {
        HStack(spacing: 0) {
            Circle().fill(tokens.now).frame(width: 7, height: 7)
            Rectangle().fill(tokens.now).frame(height: 1)
        }
        .frame(height: Self.nowHeight)
        .accessibilityElement()
        .accessibilityLabel("Now")
    }

    private func plan(_ entry: NewCoursePlanEntry, spaceAbove: CGFloat) -> some View {
        let slot = positions.slot(for: entry.id)
        return VStack(alignment: .leading, spacing: 0) {
            scrollMarker(NewCoursePlansTracker.planMarker(entry.id))
            NewCourseMeasuredPlan(
                slot: slot,
                block: NewCoursePlanBlock(
                    entry: entry, course: course,
                    showsSpine: showsSpine, bleed: NewCourseMetrics.cardBleed(for: width),
                    positions: positions, slot: slot,
                    fileLines: fileLines, cursor: cursor,
                    showInCourse: NewCourseText.words(query).isEmpty ? nil : {
                        cursor.opened = "\(entry.id)/"
                        endSearch()
                    }
                )
            )
        }
        .padding(.top, spaceAbove)
        // Where the plan sits in the content: reported when the layout moves it, never while scrolling. It only
        // records; the position logic settles once for all plans that moved.
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { top in
            NewCourseRenders.note(.planPosition, item: String(entry.id))
            positions.plan(entry.id, offset: top, spaceAbove: spaceAbove)
        }
        // A plan folded or searched away is not followed, so where it sat never outlives it.
        .onDisappear { positions.plan(entry.id, offset: nil) }
    }

    private func firstPlanRow(_ layout: NewCoursePlansLayout) -> Int? {
        let folded = folded(layout)
        if let first = layout.undated.first, !folded.contains(NewCourseCollapsedTopics.undatedKey) { return first.id }
        return layout.sections.first { !isFolded($0, in: folded) && !$0.entries.isEmpty }?.entries.first?.id
    }

    private func pinnedGroup(_ layout: NewCoursePlansLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(String(localized: "Pinned"), range: nil, past: false, room: positions.room.heading)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(layout.pinned) { entry in
                    NewCoursePinnedRow(
                        entry: entry, courseId: course.courseId,
                        go: { jump(to: entry.id, layout: layout, glide: pointerGlide) },
                        unpin: { pinnedStored = NewCoursePins.toggling(entry.id, in: pinnedStored) },
                        rowID: "pinned-\(entry.id)", focusedRow: $focusedRow
                    )
                }
            }
            .padding(.horizontal, -Space.rowInset)
            .padding(.top, Space.s12)
        }
    }
}

/// One plan: its title as written (the most prominent text), time and date, note and files. The next plan
/// is the one raised card; past plans step back; a pin button shows on hover or when pinned.
struct NewCoursePlanBlock: View {
    let entry: NewCoursePlanEntry
    let course: Course
    let showsSpine: Bool
    let bleed: CGFloat
    /// The list the plan sits in, which makes its text selectable once the pointer reaches it.
    var positions: NewCoursePlanPositions?
    var slot: NewCoursePlanSlot?
    var fileLines = 2
    /// The width of the plan's text where the column is narrower than the full layout, which steps the title's
    /// type down for a word that would not fit; nil keeps the full scale.
    var textWidth: CGFloat?
    /// The keyboard's place in the list's files.
    var cursor: NewCourseListCursor?
    /// In search results: leaves the search for the plan's own place in the course.
    var showInCourse: (() -> Void)?

    var body: some View { Interactive(block: self) }

    var isTitleStrong: Bool { !entry.title.isEmpty && !entry.isCancelled }
    var titleButtons: Int { showInCourse == nil ? 2 : 3 }
    /// A narrow column takes the pin tight against the title, and steps the title down just far enough that
    /// its longest word stays whole beside the buttons' place. Their room is kept when they are hidden, so
    /// the title never moves when the pointer arrives.
    var titleGap: CGFloat { isNarrow ? 0 : Space.s4 }
    var isNarrow: Bool { textWidth.map { $0 < NewCoursePlanType.narrow } ?? false }

    var titleSize: CGFloat {
        let role: NewCoursePlanType.Role = entry.phase == .next ? .next : .plan
        guard let textWidth else { return NewCoursePlanType.steps(role)[0] }
        return NewCoursePlanType.size(
            role, title: entry.displayTitle, weight: isTitleStrong ? .semibold : .medium,
            room: textWidth - (Size.controlSmall + titleGap) * CGFloat(titleButtons)
        )
    }

    /// The room of the title's buttons in a plan that is only measured.
    struct ButtonRoom: View {
        let count: Int
        let gap: CGFloat

        var body: some View {
            Image(systemName: Symbol.planPin)
                .font(.system(size: GlyphSize.row))
                .hidden()
                .frame(width: Size.controlSmall * CGFloat(count) + gap * CGFloat(count - 1), height: Size.controlSmall)
        }
    }

    /// The same layout and height without buttons, focus responders, hover tracking, menus or accessibility nodes,
    /// for measuring an offscreen plan.
    var measuringOnly: some View { Measuring(block: self, shape: shape).equatable().accessibilityHidden(true) }

    /// What the list decides about a plan's drawing.
    struct Shape: Equatable {
        var entry: NewCoursePlanEntry
        var courseId: Int
        var showsSpine: Bool
        var bleed: CGFloat
        var fileLines: Int
        /// All that the width decides besides where the lines break.
        var titleSize: CGFloat
        var isNarrow: Bool
        var isResult: Bool
    }

    var shape: Shape {
        Shape(entry: entry, courseId: course.courseId, showsSpine: showsSpine, bleed: bleed, fileLines: fileLines,
              titleSize: titleSize, isNarrow: isNarrow, isResult: showInCourse != nil)
    }

    /// The list redraws a few times while a course opens; a plan that is still the same is not measured again.
    private struct Measuring: View, Equatable {
        let block: NewCoursePlanBlock
        nonisolated let shape: Shape

        nonisolated static func == (one: Self, other: Self) -> Bool { one.shape == other.shape }

        var body: some View { Content(block: block, hover: nil) }
    }

    private struct Interactive: View {
        /// Written on hover and read only by the pin, so the pointer passing over a plan redraws the pin alone.
        @StateObject private var hover = NewHoverHolder()
        let block: NewCoursePlanBlock

        var body: some View {
            Content(block: block, hover: hover.flag)
                // The whole plan, gaps and empty width included, is the pin's hover area: hover over text alone dropped
                // in the gap between the title and the pin, which hid the pin before the pointer reached it (owner, 8 Dec 2026).
                .contentShape(Rectangle())
                .onHover { over in
                    hover.flag.isOn = over
                    if over { block.positions?.holdText(hover.flag) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("course.plan.\(block.entry.id)")
        }
    }

    private struct Content: View {
        @Environment(AppModel.self) private var model
        @Environment(\.colorScheme) private var scheme

        let block: NewCoursePlanBlock
        let hover: NewHoverFlag?

        private var entry: NewCoursePlanEntry { block.entry }
        private var course: Course { block.course }
        private var showsSpine: Bool { block.showsSpine }
        private var bleed: CGFloat { block.bleed }
        private var slot: NewCoursePlanSlot? { block.slot }
        private var fileLines: Int { block.fileLines }
        private var cursor: NewCourseListCursor? { block.cursor }
        private var showInCourse: (() -> Void)? { block.showInCourse }

        private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
        private var isNext: Bool { entry.phase == .next }
        private var isPast: Bool { entry.phase == .past }

        private var titleInk: Color {
            if entry.title.isEmpty || entry.isCancelled { return tokens.coursePastMuted }
            return isPast ? tokens.coursePastTitle : tokens.text
        }

        private var mutedInk: Color {
            isNext ? tokens.courseCardMuted : isPast ? tokens.coursePastMuted : tokens.muted
        }

        private var titleWeight: Font.Weight { block.isTitleStrong ? .semibold : .medium }
        private var titleGap: CGFloat { block.titleGap }
        private var titleSize: CGFloat { block.titleSize }
        private var isNarrow: Bool { block.isNarrow }

        var body: some View {
            let _ = NewCourseRenders.note(hover == nil ? .planMeasure : .plan, item: String(entry.id))
            let time = entry.when
            let card = isNext
            let core = VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: titleGap) {
                    Text(entry.displayTitle)
                        .font(.system(size: titleSize, weight: titleWeight))
                        .foregroundStyle(titleInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(NewCourseSelectableOnceHovered(hover: hover))
                        .accessibilityAddTraits(.isHeader)
                    if let hover {
                        if let showInCourse {
                            NewCoursePlanTitleButton(
                                planID: entry.id, symbol: Symbol.showInCourse, label: "Show in course", ink: tokens.muted, hover: hover, action: showInCourse
                            )
                            .accessibilityIdentifier("course.showInCourse.\(entry.id)")
                        }
                        NewCoursePlanMark(
                            .done, planID: entry.id, key: CoursePreference.donePlans.key(courseId: course.courseId, account: model.accountKey),
                            ink: .success, muted: tokens.muted, hover: hover
                        )
                        NewCoursePlanMark(
                            .pin, planID: entry.id, key: CoursePreference.pinnedPlans.key(courseId: course.courseId, account: model.accountKey),
                            ink: tokens.courseColors(for: course.courseId).hue, muted: tokens.muted, hover: hover
                        )
                    } else {
                        ButtonRoom(count: block.titleButtons, gap: titleGap)
                    }
                }
                if !time.line.isEmpty {
                    // The date sits in the margin at full width and inline everywhere else.
                    timeText(time)
                        .font(NewUITokens.font(.caption))
                        .monospacedDigit()
                        .foregroundStyle(isNext ? tokens.courseCardTime : mutedInk)
                        .padding(.top, Space.s4)
                        .opacity(showsSpine && time.time == nil ? 0 : 1)
                        .frame(height: showsSpine && time.time == nil ? 0 : nil)
                }
                if !entry.descriptionText.isEmpty {
                    NewCourseDescription(
                        planID: entry.id, text: entry.descriptionText, ink: mutedInk, strongInk: tokens.text,
                        isOpen: showsDescriptionText, hover: hover,
                        toggle: entry.revealsDescription ? nil : slot.map { slot in { slot.showsDescription.toggle() } }
                    )
                    // The row's fill lines up with the files' below.
                    .padding(.horizontal, -Space.rowInset)
                    .padding(.top, Space.s4)
                }
                materials
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hover != nil {
                core
                    .padding(card ? bleed : 0)
                    .background { if card { tokens.cardBackground(radius: Radius.card, compact: true) } }
                    .padding(card ? -bleed : 0)
                    .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) { if showsSpine { spine(time) } }
            } else {
                core
            }
        }

        private var showsDescriptionText: Bool {
            !entry.descriptionText.isEmpty && (entry.revealsDescription || slot?.showsDescription == true)
        }

        /// The time and date: in the margin spine only the time. In a narrow column a pair that does not fit one line
        /// takes one line each, so the separator never dangles at a line's end.
        @ViewBuilder private func timeText(_ time: NewCoursePlanTime) -> some View {
            if showsSpine {
                if hover != nil {
                    Text(time.time ?? "").accessibilityLabel(time.line)
                } else {
                    Text(time.time ?? "")
                }
            } else if isNarrow, let clock = time.time, let date = time.date {
                ViewThatFits(in: .horizontal) {
                    Text(time.line).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(clock)
                        Text(date)
                    }
                }
            } else {
                Text(time.line)
            }
        }

        private func spine(_ time: NewCoursePlanTime) -> some View {
            Text(time.date ?? "")
                .font(NewUITokens.font(.content, isNext ? .medium : .regular))
                .monospacedDigit()
                .foregroundStyle(isNext ? tokens.text : mutedInk)
                .multilineTextAlignment(.trailing)
                .frame(width: NewCourseMetrics.spineWidth, alignment: .trailing)
                // On the title's first baseline, so the date and the title read as one line at either size.
                .offset(x: -(NewCourseMetrics.spineWidth + NewCourseMetrics.spineGap))
                // The time under the title says the date too; only a day with no time needs this one read.
                .accessibilityHidden(time.time != nil)
        }

        @ViewBuilder private var materials: some View {
            let rows = entry.elements
            if rows.isEmpty, entry.noteLink == nil, entry.readings.isEmpty {
                if entry.showsEmptyLine {
                    Text("No materials posted.")
                        .font(NewUITokens.font(.body))
                        .foregroundStyle(mutedInk)
                        .padding(.top, Space.s8)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if let link = entry.noteLink {
                        webRow(NewCoursePlanEntry.webFile(String(localized: "Open link"), link: link), id: entry.noteLinkRowID)
                    }
                    ForEach(Array(entry.readings.enumerated()), id: \.offset) { index, reading in
                        // A citation keeps every word, whatever the width: its page range sits at its end.
                        if let link = reading.link {
                            webRow(NewCoursePlanEntry.webFile(reading.title, link: link), id: entry.readingRowID(index), whole: true)
                        } else if reading.isLabel {
                            // No icon and the quieter ink, on the title's edge: a label heads its list, a reading is in it.
                            Text(verbatim: reading.title)
                                .font(NewUITokens.font(.body))
                                .foregroundStyle(mutedInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .modifier(NewCourseSelectableOnceHovered(hover: hover))
                                .padding(.horizontal, Space.rowInset)
                                .padding(.top, index == 0 ? 0 : Space.s8)
                                .padding(.bottom, Space.s2)
                        } else {
                            let label = NewCourseMaterialLabel(title: reading.title, symbol: Symbol.course, tint: mutedInk, titleLines: nil)
                            if let hover {
                                label
                                    .modifier(NewCourseSelectableOnceHovered(hover: hover))
                                    .help(reading.title)
                            } else {
                                label
                            }
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, element in
                        let file = NewCourseFile(
                            resource: Resource(planElement: element, courseId: course.courseId), element: element
                        )
                        if hover != nil {
                            NewCourseFileRow(
                                file: file, courseId: course.courseId, plan: entry.plan, isPast: isPast, titleLines: fileLines,
                                keys: cursor.map { ($0, entry.fileRowID(index)) }
                            )
                        } else {
                            NewCourseFileRow.Measure(
                                file: file, courseId: course.courseId, isPast: isPast, titleLines: fileLines
                            )
                        }
                    }
                }
                .padding(.horizontal, -Space.rowInset)
                .padding(.top, Space.s8)
            }
        }

        @ViewBuilder private func webRow(_ file: NewCourseFile, id: String, whole: Bool = false) -> some View {
            if hover != nil {
                NewCourseFileRow(
                    file: file, courseId: course.courseId, isPast: isPast, titleLines: whole ? nil : fileLines,
                    keys: cursor.map { ($0, id) }
                )
            } else {
                NewCourseFileRow.Measure(
                    file: file, courseId: course.courseId, isPast: isPast, titleLines: whole ? nil : fileLines
                )
            }
        }
    }
}

extension NewCoursePlanEntry {
    var noteLinkRowID: String { "\(id)/link" }
    func readingRowID(_ index: Int) -> String { "\(id)/reading-\(index)" }
    func fileRowID(_ index: Int) -> String { "\(id)/file-\(index)" }

    static func webFile(_ title: String, link: URL) -> NewCourseFile {
        NewCourseFile(resource: Resource(elementId: 0, elementType: "WebLink", title: title), web: link)
    }

    /// The plan's rows that open something, in the order it draws them.
    func files(courseId: Int) -> [(id: String, file: NewCourseFile)] {
        var files: [(id: String, file: NewCourseFile)] = []
        if let noteLink { files.append((noteLinkRowID, Self.webFile(String(localized: "Open link"), link: noteLink))) }
        for (index, reading) in readings.enumerated() {
            if let link = reading.link { files.append((readingRowID(index), Self.webFile(reading.title, link: link))) }
        }
        for (index, element) in elements.enumerated() {
            let resource = Resource(planElement: element, courseId: courseId)
            files.append((fileRowID(index), NewCourseFile(resource: resource, element: element)))
        }
        return files
    }
}

/// Whether the pointer is over a row. A row writes it and only the small view that shows on hover reads it,
/// so hovering redraws that view and not the row.
@MainActor @Observable final class NewHoverFlag {
    var isOn = false
    /// A plan's text is selectable; see `NewCourseSelectableOnceHovered`.
    var holdsText = false

    init() {
        #if DEBUG
        Self.made?(self)
        #endif
    }

    #if DEBUG
    /// Called with each flag as it is made, while a spec listens, so it can play the pointer over rows.
    static var made: ((NewHoverFlag) -> Void)?
    #endif
}

/// Makes a plan's title and note selectable once the pointer has been over the plan, until the person next
/// scrolls. Selectable text is an AppKit text field that the list adds and removes as its row scrolls in and
/// out of sight, the largest cost of a fast scroll, so only plans the pointer reached carry one. A plan stays
/// selectable after the pointer leaves, so text selected in it can still be copied.
struct NewCourseSelectableOnceHovered: ViewModifier {
    /// Nil while measuring an offscreen plan.
    let hover: NewHoverFlag?

    func body(content: Content) -> some View {
        if hover?.holdsText == true {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

/// Holds a row's hover flag. `@StateObject` makes it once per row, where `@State` would make a new flag each
/// time the row's parent redraws. It publishes nothing, so the row that holds it never redraws on hover, and
/// its publisher is an empty one rather than one built per row.
@MainActor final class NewHoverHolder: ObservableObject {
    let flag = NewHoverFlag()
    nonisolated var objectWillChange: Empty<Void, Never> { Empty(completeImmediately: false) }
}

/// A plan's pin or done button: shown on hover of its plan, and always once set. It writes the course's set through
/// the same app storage the list reads, so the pinned group and the pin agree.
private struct NewCoursePlanMark: View {
    enum Kind: String {
        case pin
        /// The person's own tick that they are through with a plan (decision 0031): it says nothing Laer worked out
        /// by itself, stays on this Mac and shows only here.
        case done
    }

    let kind: Kind
    let planID: Int
    let ink: Color
    let muted: Color
    let hover: NewHoverFlag
    @AppStorage private var marked: String

    init(_ kind: Kind, planID: Int, key: String, ink: Color, muted: Color, hover: NewHoverFlag) {
        self.kind = kind
        self.planID = planID
        self.ink = ink
        self.muted = muted
        self.hover = hover
        _marked = AppStorage(wrappedValue: "", key)
    }

    var body: some View {
        let isOn = NewCoursePins.decode(marked).contains(planID)
        let (symbol, label): (String, LocalizedStringKey) = switch kind {
        case .pin: isOn ? (Symbol.planPinned, "Unpin") : (Symbol.planPin, "Pin")
        case .done: isOn ? (Symbol.planDone, "Mark as not done") : (Symbol.planNotDone, "Mark as done")
        }
        NewCoursePlanTitleButton(
            planID: planID, symbol: symbol, label: label, ink: isOn ? ink : muted, staysShown: isOn, hover: hover
        ) { marked = NewCoursePins.toggling(planID, in: marked) }
        .accessibilityIdentifier("course.\(kind.rawValue).\(planID)")
    }
}

/// A round button beside a plan's title, shown while the pointer is anywhere on its plan, while it has keyboard
/// focus and always with VoiceOver, which has no pointer to find it with. Its room is kept when it is hidden.
private struct NewCoursePlanTitleButton: View {
    let planID: Int
    let symbol: String
    let label: LocalizedStringKey
    let ink: Color
    var staysShown = false
    let hover: NewHoverFlag
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isOver = false
    @State private var focused = false

    var body: some View {
        let _ = NewCourseRenders.note(.pin, item: String(planID))
        let tokens = NewUITokens(scheme: scheme)
        Button(action: action) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: GlyphSize.row))
                .foregroundStyle(ink)
                .frame(width: Size.controlSmall, height: Size.controlSmall)
                .background { Circle().fill(focused ? tokens.focus : isOver ? tokens.hover : .clear) }
                .background { KeyboardFocusWatch(isFocused: $focused) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .highlightOnHover { isOver = $0 }
        .opacity(staysShown || hover.isOn || focused || voiceOver ? 1 : 0)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A pinned plan in the pinned group: a pin, its title on one line and its date. It jumps to the plan.
private struct NewCoursePinnedRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    let entry: NewCoursePlanEntry
    let courseId: Int
    let go: () -> Void
    let unpin: () -> Void
    let rowID: String
    let focusedRow: FocusState<String?>.Binding

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    var body: some View {
        let date = entry.when.date
        NewHomeButton(radius: Radius.m, itemFocus: (focusedRow, rowID), action: go) {
            HStack(spacing: Space.s8) {
                Image(systemName: Symbol.planPinned)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: GlyphSize.row))
                    .foregroundStyle(tokens.courseColors(for: courseId).hue)
                    .frame(width: 18, height: 20)
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    Text(entry.oneLineTitle)
                        .font(NewUITokens.font(.body))
                        .foregroundStyle(tokens.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let date {
                        Text(date).font(NewUITokens.font(.caption)).monospacedDigit().foregroundStyle(tokens.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, Space.rowInset)
            .padding(.trailing, 36)
            .padding(.vertical, Space.s2)
            .frame(minHeight: Size.listRowCompact)
        }
        .overlay(alignment: .trailing) {
            NewHomeButton(radius: Radius.small, action: unpin) {
                Image(systemName: Symbol.unpin)
                    .font(.system(size: GlyphSize.micro, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .frame(width: Size.controlSmall, height: Size.controlSmall)
            }
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .padding(.trailing, Space.s4)
            .accessibilityLabel("Unpin")
            .help("Unpin")
        }
        .onHover { hovered = $0 }
        .accessibilityLabel("Go to \(entry.oneLineTitle)")
    }
}

/// The widths of the list's rows at one width of the list.
struct NewCoursePlansRoom: Equatable {
    struct Heading: Equatable {
        /// The row's width.
        var row: CGFloat = 0
        /// The width the title should fit; nil for its full size.
        var title: CGFloat?
        /// The widest the heading's line may be; nil for the row's.
        var line: CGFloat?
        /// The centred column has room beside it for a scroll bar; the others give up theirs to it.
        var isCentred = false
    }

    var list: CGFloat = 0
    /// The width of the plans' text.
    var text: CGFloat = 0
    var heading = Heading()
}

extension NewCoursePlansRoom.Heading {
    init(column: NewCoursePlansColumn, line: CGFloat?) {
        row = column.textWidth
        isCentred = column.showsSpine
        // In the centred column a line that ends beyond it is no limit, however wide the list.
        self.line = column.showsSpine ? line.flatMap { $0 < row ? $0 : nil } : line
        title = [column.showsSpine ? nil : row, self.line].compactMap { $0 }.min()
    }
}

/// The width of a row that is drawn in a view of its own: a topic's heading or the line at now. While the list's width
/// changes, those near the window are drawn at the new one, and their rows take it when it has stopped changing.
@MainActor @Observable final class NewCourseHeadingSlot {
    /// The width of the row in the list.
    private(set) var row: CGFloat
    /// The same, read without being watched; see `NewCoursePlanSlot`.
    @ObservationIgnored private var takenRow: CGFloat
    /// What it is drawn at.
    @ObservationIgnored private(set) var room: NewCoursePlansRoom.Heading
    @ObservationIgnored var next: NewCoursePlansRoom.Heading?
    var rowWaits: Bool { next != nil || takenRow != room.row }
    /// Whether it is drawn, rather than only its height kept.
    @ObservationIgnored var nearby = false { didSet { if nearby != oldValue { update() } } }
    /// What a click on it does, as the list has it now. The view holds it: here it would keep the list from going.
    func act(_ key: String) { views.allObjects.last?.act(key) }
    @ObservationIgnored fileprivate let views = NSHashTable<NewCoursePlansOwnRowView>.weakObjects()

    init(room: NewCoursePlansRoom.Heading) { (self.room, row, takenRow) = (room, room.row, room.row) }

    func take() {
        guard let next else { return }
        self.next = nil
        guard next != room else { return }
        room = next
        update()
    }

    func takeRow() {
        take()
        if takenRow != room.row { (row, takenRow) = (room.row, room.row) }
    }

    private func update() { views.allObjects.forEach { $0.update() } }
    func catchUp() { views.allObjects.forEach { $0.catchUp() } }
}

/// A row whose height is known, drawn in a view of its own as a plan is, so that another width is nothing to the list.
private struct NewCoursePlansOwnRow<Content: View>: View {
    @Environment(\.plansScrollerInset) private var scrollerInset
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let slot: NewCourseHeadingSlot
    let positions: NewCoursePlanPositions
    let height: CGFloat
    let key: NewCoursePlansOwnRowView.Key
    var act: (String) -> Void = { _ in }
    let content: (NewCoursePlansRoom.Heading) -> Content

    var body: some View {
        let inset = slot.room.isCentred ? 0 : scrollerInset
        Color.clear
            .frame(width: max(slot.row - inset, 0), height: height)
            .accessibilityHidden(true)
            .overlay {
                Host(slot: slot, positions: positions, key: key, inset: inset, staysDrawn: voiceOver, act: act) { AnyView(content($0)) }
                    .padding(.horizontal, -NewCoursePlansOwnRowView.sideReach)
                    .padding(.vertical, -NewCoursePlansOwnRowView.bleed)
            }
    }

    private struct Host: NSViewRepresentable {
        let slot: NewCourseHeadingSlot
        let positions: NewCoursePlanPositions
        let key: NewCoursePlansOwnRowView.Key
        let inset: CGFloat
        let staysDrawn: Bool
        let act: (String) -> Void
        let content: (NewCoursePlansRoom.Heading) -> AnyView

        func makeNSView(context: Context) -> NewCoursePlansOwnRowView { NewCoursePlansOwnRowView() }

        func updateNSView(_ view: NewCoursePlansOwnRowView, context: Context) {
            view.act = act
            slot.views.add(view)
            withTransaction(context.transaction) {
                view.show(content, key: key, inset: inset, staysDrawn: staysDrawn, slot: slot, positions: positions, in: context.environment)
            }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NewCoursePlansOwnRowView, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions()
        }
    }
}

final class NewCoursePlansOwnRowView: NSView {
    /// How far a heading draws past its row: its chevron hangs in the margin, its hover fill goes round it.
    static let sideReach = NewCourseTopicHeading.chevronWidth + Space.s8
    static let bleed = Space.s8

    struct Key: Equatable {
        var tokens: NewUITokens
        var title = ""
        var range: String?
        var past = false
        var isOpen: Bool?
        var foldKey: String?
        var contents: NewCourseTopicContents?
    }

    fileprivate struct Root: View {
        let content: AnyView
        let environment: EnvironmentValues
        let motion: NewCoursePlansMotion
        @Environment(\.accessibilityEnabled) private var isAccessible

        var body: some View {
            content
                .padding(.horizontal, NewCoursePlansOwnRowView.sideReach)
                .padding(.vertical, NewCoursePlansOwnRowView.bleed)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.accessibilityEnabled, isAccessible)
                .environment(\.self, environment)
                .reportsMotion(to: motion)
        }
    }

    /// Stands as it is while the list scrolls, as a plan does.
    fileprivate final class Host: NewCoursePlansHostingView<Root> {
        weak var positions: NewCoursePlanPositions?
        var hasNews = true
        private var drawnSize: CGSize?
        private(set) var isBehind = false

        override func layout() {
            if !hasNews, drawnSize == bounds.size, positions?.holdsStill == true, motion?.isPlaying != true {
                isBehind = true
                return
            }
            (hasNews, isBehind, drawnSize) = (false, false, bounds.size)
            super.layout()
        }
    }

    private struct Drawn: Equatable {
        var key: Key
        var room: NewCoursePlansRoom.Heading
        var surroundings: NewCoursePlansSurroundingsKey
    }

    fileprivate var act: (String) -> Void = { _ in }
    private weak var slot: NewCourseHeadingSlot?
    private weak var positions: NewCoursePlanPositions?
    private var content: ((NewCoursePlansRoom.Heading) -> AnyView)?
    private var key: Key?
    private var environment = EnvironmentValues()
    private var surroundings: NewCoursePlansSurroundingsKey?
    private var inset: CGFloat = 0
    private var staysDrawn = false
    private var drawn: Drawn?
    private let motion = NewCoursePlansMotion()
    private var host: Host?

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeHost()
    }

    fileprivate func catchUp() { if let host, host.isBehind { host.needsLayout = true } }

    fileprivate func show(
        _ content: @escaping (NewCoursePlansRoom.Heading) -> AnyView, key: Key, inset: CGFloat, staysDrawn: Bool,
        slot: NewCourseHeadingSlot, positions: NewCoursePlanPositions, in environment: EnvironmentValues
    ) {
        (self.content, self.key, self.inset, self.staysDrawn) = (content, key, inset, staysDrawn)
        (self.slot, self.positions, self.environment, surroundings) = (slot, positions, environment, .init(environment))
        update()
    }

    fileprivate func update() {
        guard let slot, let content, let key, let surroundings, host != nil || staysDrawn || slot.nearby else { return }
        let now = Drawn(key: key, room: slot.room, surroundings: surroundings)
        if now != drawn {
            drawn = now
            let root = Root(content: content(slot.room), environment: environment, motion: motion)
            if let host {
                host.hasNews = true
                host.rootView = root
            } else {
                let host = Host(rootView: root)
                host.positions = positions
                host.motion = motion
                host.sizingOptions = []
                host.safeAreaRegions = []
                self.host = host
                placeHost()
                addSubview(host)
            }
        }
        placeHost()
    }

    /// As wide as the list has room for now, which its row may not know yet.
    private func placeHost() {
        guard let host, let slot else { return }
        let frame = CGRect(x: 0, y: 0, width: max(slot.room.row - inset, 0) + 2 * Self.sideReach, height: bounds.height)
        if host.frame != frame { host.frame = frame }
    }
}

/// A row that always has the list's width, or its plans'.
private struct NewCoursePlansWideRow<Content: View>: View {
    @Environment(\.plansScrollerInset) private var scrollerInset
    let positions: NewCoursePlanPositions
    var fillsList = false
    @ViewBuilder let content: (_ width: CGFloat) -> Content

    var body: some View {
        let room = positions.room
        let width = max((fillsList ? room.list : room.text) - (room.heading.isCentred && !fillsList ? 0 : scrollerInset), 0)
        content(width).frame(width: width, alignment: .leading)
    }
}

struct NewCoursePlansListKey: Equatable {
    var layout: NewCoursePlansLayout
    var course: Course
    var state: CollectionState
    var query: String
    var folded: String
    var foldAnimation: Animation?
    var tokens: NewUITokens
    var inset: CGFloat
    var showsSpine: Bool
    var leading: CGFloat
    var bleed: CGFloat
    var fileLines: Int
    var reducesMotion: Bool
    /// Looked at only with nothing to list.
    var hasReadPlans: Bool
}

/// The plans' column: centred at full width, where the dates hang in a margin spine, and elsewhere clear of
/// the rail at the pane's leading edge. Every row of the list shares it.
struct NewCoursePlansColumn: ViewModifier {
    let showsSpine: Bool
    let width: CGFloat
    /// Searching with no overview rail: no rail and no topic chevrons to keep clear of.
    var railless = false
    var leading: CGFloat {
        showsSpine ? 0 : NewCourseMetrics.plansLeading(for: width, railless: railless)
    }

    private var trailing: CGFloat {
        showsSpine ? 0 : NewCourseMetrics.plansTrailing(for: width)
    }

    /// In whole points: each plan is drawn in a view of its own, which AppKit puts on whole pixels. Measured a hair narrower
    /// than it is drawn, a plan kept room for a line it did not need.
    var textWidth: CGFloat { showsSpine ? NewCourseMetrics.planColumn : (width - leading - trailing).rounded() }
    /// Where the text starts across the list: in the centred column at full width, else after the leading inset.
    var textLeading: CGFloat { showsSpine ? max(width - NewCourseMetrics.planColumn, 0) / 2 : leading }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: showsSpine ? NewCourseMetrics.planColumn : .infinity, alignment: .leading)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(maxWidth: .infinity, alignment: showsSpine ? .center : .leading)
    }
}

/// A topic's heading: the title with its date span, and for a topic that folds a chevron hung in the margin
/// to the left of the plans' edge.
struct NewCourseTopicHeading: View {
    let tokens: NewUITokens
    let title: String
    let range: String?
    let past: Bool
    let fold: (isOpen: Bool, foldKey: String)?
    let toggle: (String) -> Void
    /// The width of the plans' text where the column is narrower than the full layout: a title that would not
    /// fit it on one line steps down in size before it is cut. nil keeps the full size.
    var textWidth: CGFloat?
    /// What the topic holds, while it is folded.
    var contents: NewCourseTopicContents?

    /// Guides, left to right: the chevron's column hangs in the margin, 24 pt wide, so its centre sits 12 pt
    /// left of the text edge (the plans' edge, the title's first letter); the raised card's edge is 18 pt left
    /// of it. Vertically the chevron's centre sits on the title's cap-height centre, not on its line box.
    nonisolated static let chevronWidth: CGFloat = 24
    /// Half the cap height of the title: how far above the baseline the chevron's centre sits.
    nonisolated private static func capCentre(_ size: CGFloat) -> CGFloat {
        NSFont.systemFont(ofSize: size, weight: .semibold).capHeight / 2
    }

    /// The title's size: the full 20 pt, or the largest step down at which the whole name fits the line.
    private var size: CGFloat {
        guard let textWidth else { return TypeScale.heading }
        return NewCoursePlanType.size(
            .topic, title: title, weight: .semibold, tracking: Self.tracking, room: textWidth - (fold == nil ? 0 : Space.s6)
        )
    }

    nonisolated private static let tracking: CGFloat = -0.3

    /// A smaller title keeps the header's height and its baseline where the full size sits, so the header is
    /// the same height whatever its size, and the plans measured below it stay where they are.
    private func holdingLine<Content: View>(_ size: CGFloat, _ content: Content) -> some View {
        let drop = NSFont.systemFont(ofSize: TypeScale.heading, weight: .semibold).ascender
            - NSFont.systemFont(ofSize: size, weight: .semibold).ascender
        return content
            .padding(.top, size < TypeScale.heading ? max(drop, 0) : 0)
            .frame(height: size < TypeScale.heading ? NewCourseMetrics.topicHeaderHeight : nil, alignment: .top)
    }

    private func label(_ size: CGFloat) -> some View { holdingLine(size, row(size)) }

    private func row(_ size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // One line, so a header keeps the height the list and the head measure it by; the whole
            // name is in its tooltip.
            Text(verbatim: title)
                .font(.system(size: size, weight: .semibold))
                .tracking(Self.tracking)
                // Past or not, a topic's name is in the text ink: pinned, it names where the reader is.
                .foregroundStyle(tokens.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            if let range {
                // The span shows whole or not at all: a cut date ("Nov 19 – Dec…") reads as a wrong one.
                // A narrow pane keeps the title and leaves the span to the tooltip.
                ViewThatFits(in: .horizontal) {
                    Text(range)
                        .font(NewUITokens.font(.caption))
                        .monospacedDigit()
                        .foregroundStyle(past ? tokens.coursePastMuted : tokens.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, Space.s8)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            if let contents {
                // Whole or not at all, as the span: it goes first in a narrow pane and stays in the tooltip.
                ViewThatFits(in: .horizontal) {
                    NewCourseTopicContentsLabel(contents: contents, tokens: tokens, past: past)
                        .fixedSize()
                        .padding(.leading, Space.s12)
                    Color.clear.frame(width: 0, height: 0)
                }
                .transition(.opacity.animation(.easeOut(duration: 0.12)))
            }
        }
        .help(([title] + [range, contents?.spokenText].compactMap { $0 }).joined(separator: ", "))
    }

    var body: some View {
        let _ = NewCourseRenders.note(.heading, item: title)
        let size = size
        if let fold {
            // The hover fill reaches a little past the chevron and the date span, so it never touches the text.
            NewHomeButton(radius: Radius.m, chromeInset: -Space.s4, action: { toggle(fold.foldKey) }) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Image(systemName: Symbol.disclosure)
                        .font(.system(size: GlyphSize.micro, weight: .semibold))
                        .foregroundStyle(tokens.muted)
                        .rotationEffect(.degrees(fold.isOpen ? 90 : 0))
                        .frame(width: Self.chevronWidth, height: 20)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capCentre(size) }
                        .accessibilityHidden(true)
                    label(size)
                }
                .padding(.trailing, Space.s6)
                .contentShape(Rectangle())
            }
            .padding(.leading, -Self.chevronWidth)
            .accessibilityLabel(title)
            .accessibilityValue(fold.isOpen ? Text("Expanded")
                : contents.map { Text("Collapsed, \($0.spokenText)") } ?? Text("Collapsed"))
            .accessibilityIdentifier("course.topic." + fold.foldKey)
        } else {
            label(size)
        }
    }
}
