import Combine
import LaerCore
import SwiftUI

/// The Plans list's position logic (`NewCoursePlansTracker`) wired to the screen. Rows only record where they
/// sit; the tracker settles once a run-loop pass, after every row that moved in it has reported, and only a
/// real change to the plan in view is published. Only the ticks read `current` and `onScreen`, so neither redraws the list.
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
        if jumpFollowsLines, tracker.moveJumpLine(plan: plan + jumpRaise, header: header) { schedule() }
    }

    /// The current jump aims at the default lines, not a place of its own (Back returning to where the list was).
    @ObservationIgnored private var jumpFollowsLines = false
    /// How much lower than another plan the raised one stops, so its card's upper edge is clear of the heading too.
    nonisolated static let cardReach = NewCoursePlanLook.bleed - 1
    @ObservationIgnored private var jumpRaise: CGFloat = 0
    /// The animations of the list itself, as a fold's.
    @ObservationIgnored let motion = NewCoursePlansMotion()
    @ObservationIgnored let pinned = NewCoursePinnedTopic()
    /// The content's top line below the scroller's top.
    @ObservationIgnored private(set) var inset: CGFloat = 0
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
    /// Where a marker sits in the content, once the list has said.
    func offset(ofMarker marker: String) -> CGFloat? { tracker.offset(ofMarker: marker) }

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

    /// Where the list was when a search took it over, and whether it stood there by the room after its end.
    @ObservationIgnored private var beforeSearch: (marker: String, top: CGFloat, hadRoom: Bool)?

    func takePlaceBeforeSearch() -> (marker: String, top: CGFloat)? {
        guard let place = beforeSearch else { return nil }
        beforeSearch = nil
        if place.hadRoom { keepRoomBelow() }
        return (place.marker, place.top)
    }

    /// Where each topic was being read when it was folded from the head, until it is opened again.
    @ObservationIgnored private var foldedPlaces: [String: (marker: String, top: CGFloat)] = [:]

    func keepPlace(inFold key: String) { foldedPlaces[key] = tracker.placeForSearch }

    func takePlace(inFold key: String) -> (marker: String, top: CGFloat)? { foldedPlaces.removeValue(forKey: key) }

    @ObservationIgnored private var showDescriptions: Bool
    @ObservationIgnored private var lastReading: (id: Int, top: CGFloat, offset: CGFloat)?
    @ObservationIgnored private var reflowAnchor: Place?

    /// A plan and where it stood in the window; or one of its rows, whose place in the plan changes with the lines above it.
    private struct Place {
        var id: Int
        var top: CGFloat
        var row: (id: String, start: CGFloat)?
    }

    /// Where a place has its plan now: a row that has moved down in its plan takes the plan up, and ends in the window.
    private func top(for place: Place) -> CGFloat {
        guard let row = place.row, let now = slots[place.id]?.rows[row.id] else { return place.top }
        return min(place.top + row.start - now.lowerBound, tracker.height - now.upperBound)
    }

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
    private var readingNow: Place? {
        guard let lastReading else { return nil }
        if !tracker.geometryChanged, lastReading.offset != tracker.scrollOffset, let id = tracker.planInView(), let top = top(of: id) {
            return Place(id: id, top: top)
        }
        return Place(id: lastReading.id, top: lastReading.top + lastReading.offset - tracker.scrollOffset)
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

    /// The divider beside the list, the window's edge or the sidebar gives the list another width. The rows
    /// near the window take it at once, the others when it has stopped changing.
    /// - Parameter redrawsRows: The width takes the list over to another arrangement, which redraws every plan that is drawn.
    func resize(to room: NewCoursePlansRoom, redrawsRows: Bool) {
        guard room != latest else { return }
        let old = latest
        latest = room
        // Until the list has landed every row counts, for where it lands.
        let isLanded = !active.isEmpty
        self.room = room
        if room.text != old.text {
            let near = isLanded ? tracker.plans(within: tracker.height / 4) : []
            let turned = readerTurned()
            if isLanded { holdPlace(readerTurned: turned) }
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

    /// Where the plan in view was before the width began to change. Every step goes back to it: from step to step, each
    /// rounded to the screen's pixels, the list crept away.
    @ObservationIgnored private var placeHeld: Place?

    /// Whether a file is open beside the list, and the row last opened in it.
    @ObservationIgnored var reader: (() -> (isOpen: Bool, row: String?))? { didSet { hadReader = reader?().isOpen ?? false } }
    @ObservationIgnored private var hadReader = false

    private func readerTurned() -> Bool {
        let had = hadReader
        hadReader = reader?().isOpen ?? false
        return had != hadReader
    }

    /// The row last opened, while it is in view.
    private var openedRow: Place? {
        guard let row = reader?().row, let (id, slot) = slots.first(where: { $0.value.rows[row] != nil }),
              let place = slot.rows[row], let top = top(of: id), top + place.upperBound > 0, top + place.lowerBound < tracker.height else { return nil }
        return Place(id: id, top: top, row: (row, place.lowerBound))
    }

    /// A row of a plan stands elsewhere in it.
    func rowMoved(_ row: String) {
        guard let placeHeld, placeHeld.row?.id == row, tracker.jump == nil else { return }
        reflowAnchor = placeHeld
        schedule()
    }

    /// - Parameter readerTurned: The width changes because a file was opened or closed. The line that was clicked stays, not
    ///   the plan above it: further down, it went out of the window.
    private func holdPlace(readerTurned: Bool = false) {
        guard tracker.jump == nil, !tracker.awaitsLanding, !tracker.outline.isSearching else { return }
        // A scroll that goes on meanwhile takes the place along.
        if isScrolling { placeHeld = nil } else if readerTurned, placeHeld?.row == nil, let openedRow {
            placeHeld = openedRow
        } else if placeHeld == nil { placeHeld = readingNow }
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
        let anchor = tracker.jump == nil ? placeHeld ?? current.flatMap { id in top(of: id).map { Place(id: id, top: $0) } } : nil
        for id in ids { slot(for: id).takeWidth() }
        guard let scrollView = scrollView as? NewCoursePlansScrollView else { return }
        scrollView.layOutChange()
        guard let anchor else { return }
        let top = top(for: anchor)
        guard let now = self.top(of: anchor.id), abs(now - top) > 0.01 else { return }
        let clip = scrollView.contentView
        let end = max((scrollView.documentView?.frame.height ?? 0) - clip.bounds.height, 0)
        keepPlace(scrollView, at: min(max(clip.bounds.minY + now - top, 0), end))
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

    /// The drawn plan farthest from the window, more than a window away.
    private var farthestDrawn: Int? {
        let middle = tracker.scrollOffset + tracker.height / 2
        return active.subtracting(tracker.plans(within: tracker.height))
            .max { abs((tracker.planOffsets[$0] ?? 0) - middle) < abs((tracker.planOffsets[$1] ?? 0) - middle) }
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
              active.count != min(tracker.planOffsets.count, Self.mostDrawn) || headings.values.contains(where: { !$0.nearby }) else { return }
        rest = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled, let self, !holdsStill, headings.values.contains(where: { !$0.nearby }) {
                headings.values.lazy.filter { !$0.nearby }.prefix(4).forEach { $0.nearby = true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            while !Task.isCancelled, let self, !holdsStill, active.count > Self.mostDrawn, let farthest = farthestDrawn {
                draw(farthest, false)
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
    private(set) var onScreen = Set<Int>()
    /// The person is scrolling the list. Its rows take no pointer meanwhile: rows sliding under a still pointer
    /// otherwise make SwiftUI test every hover area of the list on every frame, the scroll's largest cost
    /// (owner, 9 Dec 2026: "scrolling really aint smooth").
    private(set) var isScrolling = false
    @ObservationIgnored let pointer = NewCoursePlansPointer()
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
            (scrollView as? NewCoursePlansScrollView)?.findPointer()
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
    /// Where the list is, or was before the search it shows.
    var place: PlansPlace? {
        tracker.place ?? beforeSearch.flatMap { before in
            NewCoursePlansTracker.planID(before.marker).map { PlansPlace(planID: $0, top: before.top) }
        }
    }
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
        if isScrolling, !isKeepingPlace { reflowAnchor?.top += tracker.scrollOffset - offset }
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

    /// The course is near its end: without room under the last plan the list could not scroll far enough for the plan it
    /// opens at to stand under the head, and opened in the middle of another. What the jump leaves over goes with its end.
    private func makeRoomToLand() {
        guard tracker.height > endRoom else { return }
        endRoom = tracker.height
        (scrollView as? NewCoursePlansScrollView)?.layOutChange()
    }
    @ObservationIgnored private var isLanding = false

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
        // A jump that waits for its row may need the room to get there.
        guard endRoom > 0, !awaitsFold, tracker.jump == nil else { return }
        let needed = max(tracker.scrollOffset + tracker.height - contentEnd, 0)
        if needed < endRoom - 0.5 { endRoom = needed < 0.5 ? 0 : needed }
    }

    func layoutChanged(_ outline: NewCoursePlansTracker.Outline) {
        if outline.isSearching, let place = tracker.placeForSearch { beforeSearch = (place.marker, place.top, endRoom > 0) }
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
        if isLanding, tracker.jump != nil { makeRoomToLand() }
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

    func letGoOfPlace() {
        reflowAnchor = nil
        placeHeld = nil
    }

    func endJump() {
        glide = nil
        tracker.endJump()
    }

    /// What a search finds starts at its first match, wherever the list was.
    func showFirstMatch() {
        personScrolled()
        if let scrollView { keepPlace(scrollView, at: 0) }
    }

    func shouldLand() -> Bool { tracker.shouldLand() }

    func mark(_ id: Int?) {
        tracker.mark(id)
        publish()
    }

    /// `plan`: the plan jumped to, which stays the one in view while it stands where the jump leaves it.
    /// `glide`: the jump's first scroll glides there (a pointer click, owner 8 Dec 2026); any correction after it cuts.
    func jump(to marker: String, line: CGFloat? = nil, isRow: Bool, isRaised: Bool = false, lands: Bool = false, plan: Int? = nil, glide: Animation? = nil) {
        isLanding = lands
        if lands { makeRoomToLand() }
        jumpFollowsLines = line == nil
        jumpRaise = isRaised ? Self.cardReach : 0
        placeHeld = nil
        let line = line ?? (NewCoursePlansTracker.planID(marker) != nil ? planLine + jumpRaise : headerLine)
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
                let clip = scrollView.contentView, top = top(for: anchor)
                // On a busy Mac the rows can say where they are now before the scroll view has grown to hold them, and
                // the list would stop at its old end.
                if offset - top > document.frame.height - clip.bounds.height {
                    (scrollView.window?.contentView ?? scrollView.superview)?.layoutSubtreeIfNeeded()
                }
                let y = max(0, min(offset - top, document.frame.height - clip.bounds.height))
                keepPlace(scrollView, at: y)
                tracker.scrolled(to: clip.bounds.minY)
            }
            reflowAnchor = nil
            let bounds = scrollView.contentView.bounds
            edges.atStart = bounds.minY <= 0.5
            edges.atEnd = bounds.maxY >= document.frame.height - 0.5
        }
        NewCourseRenders.note(.settle)
        let scroll = tracker.settle(edges: edges)
        updatePinned()
        trimEndRoom()
        letGoOfAbsentPlans()
        updateWindow()
        publish()
        let shown = tracker.awaitsLanding ? [] : tracker.plansOnScreen(below: planLine)
        if onScreen != shown { onScreen = shown }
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

    private func publish() {
        if current != tracker.current { current = tracker.current }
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
    var showDescriptions = false
    var headLayout: NewCourseHeadLayout?
    var endSearch: () -> Void = {}
    var search: ((String) -> Void)?

    var body: some View {
        NewCoursePlansList(
            course: course, account: model.accountKey, plans: model.account?.content.plans[course.courseId] ?? [], topics: model.account?.content.topics[course.courseId] ?? [],
            state: model.account?.content.plansState[course.courseId] ?? CollectionState(), query: query, width: width, height: height,
            todayRequests: todayRequests, showDescriptions: showDescriptions,
            headLayout: headLayout, endSearch: endSearch, search: search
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

/// Opens a plan asked for from elsewhere (Home, search, a link), or the place Back returns to. Only this reads which
/// plan was opened, so opening one, in any course, redraws this and not the list.
private struct NewCoursePlanRequestWatch: View {
    @Environment(Navigation.self) private var navigation
    let courseId: Int
    let open: (Int) -> Void
    let goBack: (PlansPlace) -> Void

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: navigation.planOpenCount) {
                if let place = navigation.takePlansReturn(courseId: courseId) {
                    goBack(place)
                } else if let planID = navigation.openedPlanId(in: courseId) {
                    open(planID)
                }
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
    @AppStorage private var pinnedStored: String
    @AppStorage private var collapsedStored: String
    @State private var memo = Memo<LayoutKey, NewCoursePlansLayout>()
    @State private var rowsMemo = Memo<RowsKey, [Row]>()
    @State private var guidesMemo = Memo<LayoutKey, NewCoursePlanGuides>()
    @State private var positions: NewCoursePlanPositions
    let showDescriptions: Bool
    /// How the next fold or unfold plays: set by a pointer click, nil for the keyboard and a jump.
    @State private var foldAnimation: Animation?
    /// A row reached by keyboard comes to rest where a jump puts a plan.
    @State private var cursor = NewCourseListCursor(topInset: NewCoursePlanPositions.landingLine)

    let course: Course
    let plans: [PlanPreview]
    let topics: [LaerCore.Topic]
    let state: CollectionState
    let query: String
    let width: CGFloat
    let paneHeight: CGFloat
    /// The list's height below the head's lower edge, its content's top line. The scroller itself reaches the canvas's
    /// top (see `NewCoursePlansChrome`).
    private var height: CGFloat { max(paneHeight - NewCourseHead.band, 0) }
    let todayRequests: Int
    let headLayout: NewCourseHeadLayout?
    let endSearch: () -> Void
    /// Fills the search field.
    let search: ((String) -> Void)?

    init(
        course: Course, account: String?, plans: [PlanPreview], topics: [LaerCore.Topic], state: CollectionState, query: String,
        width: CGFloat, height: CGFloat, todayRequests: Int, showDescriptions: Bool = false,
        headLayout: NewCourseHeadLayout? = nil, endSearch: @escaping () -> Void = {},
        search: ((String) -> Void)? = nil
    ) {
        self.headLayout = headLayout
        self.endSearch = endSearch
        self.search = search
        self.showDescriptions = showDescriptions
        _positions = State(initialValue: NewCoursePlanPositions(showDescriptions: showDescriptions))
        self.course = course
        self.plans = plans
        self.topics = topics
        self.state = state
        self.query = query
        self.width = width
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

    /// What lines up through the course, found from every plan in it, so a search moves none of it.
    private var guides: NewCoursePlanGuides {
        let key = LayoutKey(plans: plans, topics: [], minute: .distantPast, pinned: "", query: "", zones: zones, locale: locale,
                            site: model.site?.baseURL, lastOpened: [])
        return guidesMemo.value(for: key) {
            NewCoursePlanGuides.make(NewCoursePlansLayout.make(plans: key.plans, now: Date(), zones: key.zones, locale: key.locale, site: key.site).entriesInOrder)
        }
    }
    private var column: NewCoursePlansColumn { NewCoursePlansColumn(width: width, margin: guides.margin) }

    private func layout(now: Date) -> NewCoursePlansLayout {
        let opened = (model.account?.files.recent ?? []).filter { $0.resource.courseId == course.courseId }.map(\.resource.id)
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
            guard isTabActive, !model.reader.isFull, !model.reader.isFocused,
                  SnapshotFreshness.isDue(lastSuccess: state.lastSuccess, after: 3600) else { return }
            Task { await load() }
        }
        .courseRefresh { await load(force: true) }
        .accessibilityIdentifier("course.plans")
    }

    private func load(force: Bool = false) async {
        async let plans: Void? = model.account?.content.loadPlans(courseId: course.courseId, force: force)
        async let topics: Void? = model.account?.content.loadTopics(courseId: course.courseId, force: force)
        _ = await (plans, topics)
    }

    // MARK: Content

    private func content(_ layout: NewCoursePlansLayout) -> some View {
        NewCoursePlansScroller(
            positions: positions, chrome: chrome, room: room(chrome), key: listKey(layout), hasColumn: !layout.isEmpty
        ) {
            list(layout)
        } top: {
            NewCoursePlansTopLayer(pinned: positions.pinned, chrome: chrome, tokens: tokens) {
                pinnedHeading($0, in: layout, chrome: self.chrome(layout))
            }
        }
        .newCourseFootFade(tokens)
        .modifier(NewCourseFileListKeys(
            cursor: cursor, label: "Plans", items: { Self.files(rows(layout), courseId: course.courseId).map(\.item) },
            start: { firstFile(in: $0, layout: layout) },
            isOpening: { positions.awaitsLanding || positions.pendingJump != nil },
            approach: { item in
                // The row may scroll the list into view, which a place kept for a refresh must not take back.
                positions.letGoOfPlace()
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
        // A search keeps the pins it does not find. Its end is a change too: the last pin may have gone meanwhile.
        .onChange(of: layout.isSearching ? nil : layout.pinned.map(NewCourseHeadLayout.Pin.init), initial: true) { _, pins in
            if let pins, headLayout?.pins != pins { headLayout?.pins = pins }
        }
        .onChange(of: headLayout?.pinRequests) {
            if let id = headLayout?.requestedPin { jump(to: id, layout: layout, glide: pointerGlide) }
        }
        .onAppear { positions.reader = { [reader = model.reader, cursor] in (reader.item != nil, cursor.opened) } }
        .onDisappear { headLayout?.titleRoom = nil }
        .onChange(of: outline(layout), initial: true) { _, outline in positions.layoutChanged(outline) }
        .onChange(of: landingPlanID(layout), initial: true) { _, _ in
            positions.layoutChanged(outline(layout))
            guard positions.shouldLand() else { return }
            navigation.showsPlans(positions, courseId: course.courseId)
            // Back returns to where the person was, ahead of the plan they first opened there.
            if let place = navigation.takeReturningPlans(courseId: course.courseId), isRow(place.planID, in: layout) {
                positions.jump(to: NewCoursePlansTracker.planMarker(place.planID), line: place.top, isRow: true)
                return
            }
            // A plan opened from elsewhere before this list existed is where it lands.
            if let planID = openedPlanID(in: layout) {
                jump(to: planID, layout: layout)
            } else {
                land(layout)
            }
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
        // A lecture that ends loses its "Next", and may be a line shorter.
        .onChange(of: layout.nextPlanID) { positions.keepReadingPlace() }
        .onChange(of: showDescriptions) { _, shown in
            positions.setDescriptions(shown)
        }
        .onChange(of: todayRequests) { land(layout, glide: pointerGlide) }
        .background(NewCoursePlanRequestWatch(courseId: course.courseId) {
            jump(to: $0, layout: layout)
        } goBack: { place in
            guard isRow(place.planID, in: layout) else { return }
            positions.jump(to: NewCoursePlansTracker.planMarker(place.planID), line: place.top, isRow: true)
        })
        .overlay(alignment: .topLeading) {
            if column.hasRailRoom, !layout.isEmpty, !layout.isSearching { rail(layout).padding(.top, NewCourseHead.band) }
        }
    }

    /// All the ticks are built from but the plans in view.
    private struct RailKey: Equatable {
        var layout: NewCoursePlansLayout
        var tokens: NewUITokens
        var height: CGFloat
        var folded: String
        var reducesMotion: Bool
    }

    /// Left as it is for as long as its key is the same. SwiftUI holds the view: kept by the list, it would keep the list.
    private struct KeptRail: View, Equatable {
        nonisolated let key: RailKey
        let rail: NewCourseRail

        nonisolated static func == (one: Self, other: Self) -> Bool { one.key == other.key }

        var body: some View { rail }
    }

    private func rail(_ layout: NewCoursePlansLayout) -> some View {
        let height = max(height - Space.s24, 120)
        let key = RailKey(layout: layout, tokens: tokens, height: height, folded: collapsedStored, reducesMotion: reduceMotion)
        return KeptRail(key: key, rail: NewCourseRail(
            layout: layout, marks: layout.railMarks(folded: folded(layout)), positions: positions,
            hue: tokens.courseColors(for: course.courseId), availableHeight: height,
            select: { jump(to: $0, layout: layout, glide: pointerGlide) }
        )).equatable().padding(.top, Space.s12)
    }

    #if DEBUG
    /// How often the list looks at the clock: every minute, or quicker while a spec plays minutes passing.
    static var minute: TimeInterval = 60
    #else
    static let minute: TimeInterval = 60
    #endif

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
            isSearching: layout.isSearching, firstPlanRow: firstPlanRow(layout), landingPlanID: landingPlanID(layout)
        )
    }

    /// The plan the list opens at. A course with none of its own, as one without dates, still opens at a plan opened from elsewhere.
    private func landingPlanID(_ layout: NewCoursePlansLayout) -> Int? {
        layout.landingPlanID ?? openedPlanID(in: layout)
    }

    private func openedPlanID(in layout: NewCoursePlansLayout) -> Int? {
        navigation.openedPlanId(in: course.courseId).flatMap { id in
            layout.section(containing: id) != nil || layout.undated.contains { $0.id == id } ? id : nil
        }
    }

    /// How the list's top meets the head, and where its topics pin.
    private var chrome: NewCoursePlansChrome {
        NewCoursePlansChrome.make(leading: column.contentLeading, controlsMinX: headLayout?.controlsRoom.map { width - $0 },
                                  searchRoom: headLayout?.searchRoom ?? 0, nameWidth: NewCourseHead.nameWidth(course.shortTitle))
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
            tokens: tokens, inset: chrome.inset, isCentred: column.isCentred, margin: column.margin, hasRailRoom: column.hasRailRoom, guides: guides,
            reducesMotion: reduceMotion,
            hasReadPlans: layout.isEmpty && hasReadPlans
        )
    }

    private var isSearching: Bool { !NewCourseText.words(query).isEmpty }

    /// With no heading that pins (no named topic and nothing undated), the name has nothing to make room for.
    private func chrome(_ layout: NewCoursePlansLayout) -> NewCoursePlansChrome {
        var chrome = chrome
        if layout.undated.isEmpty, !layout.sections.contains(where: { $0.name != nil }) {
            chrome.titleRoom = nil
        }
        return chrome
    }

    /// A jump made by a pointer click glides there (owner, 8 Dec 2026); the keyboard and Reduce Motion cut.
    private var pointerGlide: Animation? {
        NewHomeInput.pointerAnimation(Motion.glide, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
    }

    private func land(_ layout: NewCoursePlansLayout, glide: Animation? = nil) {
        guard let id = layout.landingPlanID else { return }
        // The list opens on the plan before the next one, but the next is the one the course is at.
        let mark = layout.nextPlanID ?? id
        positions.mark(mark)
        // A course that is over opens at its first lecture, but not a topic the student folded.
        if layout.nextPlanID == nil, id == layout.sections.first(where: { !$0.entries.isEmpty })?.entries.first?.id,
           let key = Self.foldKey(of: id, in: layout), folded(layout).contains(key) { return }
        reveal(id, layout: layout, holding: mark, glide: glide)
    }

    /// A cleared search leaves the list where it was, or at the plan whose file was opened from the results.
    private func leaveSearch(_ layout: NewCoursePlansLayout) {
        let place = positions.takePlaceBeforeSearch()
        if let plan = cursor.opened.flatMap({ Int($0.prefix { $0 != "/" }) }) {
            jump(to: plan, layout: layout)
        } else if let place, let heading = foldedHeading(over: place.marker, in: layout) {
            positions.jump(to: heading, isRow: true)
        } else if let place {
            positions.jump(to: place.marker, line: place.top, isRow: outline(layout).holds(place.marker))
        }
    }

    /// The heading of the folded topic that holds a plan's marker.
    private func foldedHeading(over marker: String, in layout: NewCoursePlansLayout) -> String? {
        guard let id = NewCoursePlansTracker.planID(marker), let key = Self.foldKey(of: id, in: layout), folded(layout).contains(key) else { return nil }
        return layout.section(containing: id).map { NewCoursePlansTracker.headerMarker(sectionID: $0.id) } ?? NewCoursePlansTracker.undatedMarker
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
        positions.jump(to: marker, isRow: isRow(id, in: layout), isRaised: id == layout.nextPlanID, lands: id == layout.landingPlanID && layout.nextPlanID != nil, plan: holding, glide: glide)
    }

    /// Whether the list holds the plan as a row: it is there, and not in a folded topic.
    private func isRow(_ id: Int, in layout: NewCoursePlansLayout) -> Bool {
        Self.foldKey(of: id, in: layout).map { !folded(layout).contains($0) } ?? (layout.section(containing: id) != nil)
    }

    private func toggleFold(_ foldKey: String, marker: String) {
        positions.endJump()
        // A header scrolled up out of sight (folded from the head, which names its topic) comes to rest right
        // under the head as its plans fold away, at once: otherwise they fold away leaving the list wherever
        // the next topic happens to land.
        let isFolded = NewCourseCollapsedTopics.decode(collapsedStored).contains(foldKey)
        if let top = positions.headerTops[marker], top < positions.headerLine - 0.5, !isFolded {
            positions.keepPlace(inFold: foldKey)
            foldAnimation = nil
            NewHomeInput.animate(nil) {
                positions.keepRoomBelow()
                collapsedStored = NewCourseCollapsedTopics.toggling(foldKey, in: collapsedStored)
            }
            positions.jump(to: marker, isRow: true)
            return
        }
        // Open again, it goes back to where it was read, at once as it was folded (owner, 29 Dec 2026).
        if let place = positions.takePlace(inFold: foldKey), isFolded {
            foldAnimation = nil
            NewHomeInput.animate(nil) { collapsedStored = NewCourseCollapsedTopics.expanding(foldKey, in: collapsedStored) }
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                guard positions.tracker.outline.holds(place.marker) else { return }
                positions.jump(to: place.marker, line: place.top, isRow: true)
            }
            return
        }
        // The stored value reaches the view after this transaction, so the list animates on it.
        foldAnimation = NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)
        collapsedStored = NewCourseCollapsedTopics.toggling(foldKey, in: collapsedStored)
    }

    private func list(_ layout: NewCoursePlansLayout) -> some View {
        let _ = NewCourseRenders.track(positions)
        let chrome = chrome(layout)
        // Every row is laid out, drawn or not: a lazy stack would guess the heights a jump goes by.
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
                        // Centred across the list tabs' full-width column, so "No results" sits mid-pane as in Resources.
                        NewCoursePlansWideRow(positions: positions) {
                            emptyState(state: state).padding(.top, NewCourseHead.fade).newCourseListColumn()
                        }
                    case .heading(let marker, let title, let range, let past, let topSpace, let fold, let contents):
                        let slot = positions.heading(marker)
                        NewCoursePlansOwnRow(
                            slot: slot, positions: positions, height: NewCourseMetrics.topicHeaderHeight,
                            key: .init(tokens: tokens, title: title, range: range, past: past, isOpen: fold?.isOpen,
                                       foldKey: fold?.foldKey, contents: contents, found: found(in: title)),
                            act: { toggleFold($0, marker: marker) }
                        ) { [weak slot] room in
                            heading(title, range: range, past: past, fold: fold, contents: contents, room: room) {
                                slot?.act($0)
                            }
                        }
                        .padding(.top, topSpace)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: {
                            positions.header(marker, offset: $0 + topSpace)
                        }
                        .onDisappear { positions.header(marker, offset: nil) }
                    case .plan(let entry, let spaceAbove, let isTight, let isDivided):
                        plan(entry, spaceAbove: spaceAbove, isTight: isTight, isDivided: isDivided)
                            .padding(.leading, column.margin)
                            .transition(.opacity)
                    }
                }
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

    /// One row of the list. A plan's and a heading's id is the marker jumps aim at.
    enum Row: Identifiable {
        case empty
        /// `contents` is set while the topic is folded.
        case heading(marker: String, title: String, range: String?, past: Bool, topSpace: CGFloat,
                     fold: (isOpen: Bool, foldKey: String)?, contents: NewCourseTopicContents?)
        case plan(NewCoursePlanEntry, spaceAbove: CGFloat, isTight: Bool, isDivided: Bool)

        var isEmptyState: Bool {
            if case .empty = self { true } else { false }
        }

        var id: String {
            switch self {
            case .empty: "empty"
            case .heading(let marker, _, _, _, _, _, _): marker
            case .plan(let entry, _, _, _): NewCoursePlansTracker.planMarker(entry.id)
            }
        }
    }

    /// The topics folded away, none while searching.
    private func folded(_ layout: NewCoursePlansLayout) -> Set<String> {
        layout.isSearching ? [] : NewCourseCollapsedTopics.decode(collapsedStored)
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
        // Asked for by the list and by each pinned heading, at every step of a resize.
        rowsMemo.value(for: RowsKey(layout: layout, folded: folded(layout))) { Self.rows(layout, folded: folded(layout)) }
    }

    private struct RowsKey: Equatable {
        var layout: NewCoursePlansLayout
        var folded: Set<String>
    }

    /// The rows in reading order. A folded topic's plans are not rows.
    static func rows(_ layout: NewCoursePlansLayout, folded: Set<String>) -> [Row] {
        var rows: [Row] = []
        if layout.isEmpty { rows.append(.empty) }
        /// The plan above parts itself from the next with a thin line, unless either is the raised card.
        var above: NewCoursePlanEntry?
        func add(_ entries: [NewCoursePlanEntry], underHeading: Bool) {
            for entry in entries {
                let isFirst = underHeading && entry.id == entries.first?.id
                let isTight = !isFirst && above?.isBare == true && entry.isBare
                let space = isFirst ? (entry.phase == .next ? NewCourseMetrics.cardUnderHeading : NewCourseMetrics.underHeading) : above == nil ? 0 : isTight ? NewCourseMetrics.betweenTightPlans : NewCourseMetrics.betweenPlans
                rows.append(.plan(entry, spaceAbove: space, isTight: isTight, isDivided: !isFirst && above.map { $0.phase != .next && entry.phase != .next } ?? false))
                above = entry
            }
        }
        if !layout.undated.isEmpty {
            // Undated folds as a topic does (owner, 8 Dec 2026).
            let key = NewCourseCollapsedTopics.undatedKey
            let isFolded = folded.contains(key)
            rows.append(.heading(marker: NewCoursePlansTracker.undatedMarker, title: String(localized: "Undated"), range: String(localized: "Undated"), past: false,
                                 topSpace: 0,
                                 fold: layout.isSearching ? nil : (isOpen: !isFolded, foldKey: key),
                                 contents: isFolded ? NewCourseTopicContents(layout.undated) : nil))
            if !isFolded { add(layout.undated, underHeading: true) }
        }
        for section in layout.sections {
            let isFolded = isFolded(section, in: folded)
            if let name = section.name {
                let marker = NewCoursePlansTracker.headerMarker(sectionID: section.id)
                // One open plan says its own date; folded, the header is the only place left for it.
                // In a search every topic says when, or one with a single result would look unlike the others.
                let range = section.entries.count == 1 && section.range != name && !isFolded && !layout.isSearching ? nil : section.range
                let isUnderFolded = if case .heading = rows.last { true } else { false }
                rows.append(.heading(marker: marker, title: name, range: range, past: section.isPast,
                                     topSpace: rows.isEmpty ? 0 : isUnderFolded ? NewCourseMetrics.belowFoldedTopic : NewCourseMetrics.betweenTopics,
                                     fold: layout.isSearching ? nil : (isOpen: !isFolded, foldKey: section.foldKey),
                                     contents: isFolded ? NewCourseTopicContents(section.entries) : nil))
            }
            if !isFolded { add(section.entries, underHeading: section.name != nil) }
        }
        return rows
    }

    /// The files of the plans drawn in the list, in reading order, for the arrow keys.
    static func files(
        _ rows: [Row], courseId: Int
    ) -> [(item: NewCourseListItem, file: NewCourseFile, plan: PlanPreview?)] {
        rows.flatMap { row in
            guard case .plan(let entry, _, _, _) = row else { return [(item: NewCourseListItem, file: NewCourseFile, plan: PlanPreview?)]() }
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

    private var hasReadPlans: Bool { model.account?.content.plans[course.courseId]?.contains { $0.columns != nil } == true }

    @ViewBuilder private func emptyState(state: CollectionState) -> some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        // Only a list that was read, or a saved one shown offline, can have no results; before that, its load
        // (or its failure) shows instead, as in Resources. Plans whose reading lists are unread are not that yet, nor is a
        // list that stopped early: what is searched for may be in the rest.
        let isRead = hasReadPlans && !state.isIncomplete
        if !text.isEmpty, state.isWhole || isRead {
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
    /// It pins (see `NewCoursePlansChrome`): `pinnedHeading` takes its place, so it fits the room it
    /// pins into before it gets there and nothing changes as it does.
    @ViewBuilder
    private func heading(
        _ title: String, range: String?, past: Bool, fold: (isOpen: Bool, foldKey: String)? = nil,
        contents: NewCourseTopicContents? = nil, room: NewCoursePlansRoom.Heading, toggle: @escaping (String) -> Void = { _ in }
    ) -> some View {
        NewCourseTopicHeading(tokens: tokens, title: title, range: range, past: past, fold: fold, toggle: toggle,
                              textWidth: room.title, hangs: room.hangs, contents: contents,
                              found: found(in: title))
            .frame(maxWidth: room.line ?? .infinity, alignment: .leading)
    }

    /// What a search marks in a topic's name.
    private func found(in title: String) -> [Range<Int>]? {
        NewCourseSearchMarks(words: NewCourseText.words(query), lines: [title])?.places(in: title)
    }

    /// The heading of a topic, held under the head over its plans.
    @ViewBuilder private func pinnedHeading(_ marker: String, in layout: NewCoursePlansLayout, chrome: NewCoursePlansChrome) -> some View {
        ForEach(rows(layout).filter { $0.id == marker }) { row in
            if case .heading(_, let title, let range, let past, _, let fold, let contents) = row {
                heading(title, range: range, past: past, fold: fold, contents: contents,
                        room: .init(column: column, line: chrome.headingRoom)) { toggleFold($0, marker: marker) }
                    // Across the whole line it may take, so a plan's longer lines never show beside its words.
                    .frame(maxWidth: chrome.headingRoom ?? .infinity, alignment: .leading)
                    .background(alignment: .leading) {
                        NewCourseTitleBacking(tokens: tokens)
                            .padding(.leading, fold == nil || !column.hasRailRoom ? 0 : -NewCourseTopicHeading.chevronWidth)
                            .padding(.top, -chrome.backingAbove)
                    }
                    .modifier(column)
            }
        }
    }

    private func plan(_ entry: NewCoursePlanEntry, spaceAbove: CGFloat, isTight: Bool, isDivided: Bool) -> some View {
        let slot = positions.slot(for: entry.id)
        return NewCourseMeasuredPlan(
            slot: slot,
            isCentred: column.isCentred,
            block: NewCoursePlanBlock(
                entry: entry, course: course, guides: guides, datesBeside: column.margin > 0, isSlim: !column.hasRailRoom, textWidth: 0, isDivided: isDivided, isTight: isTight,
                positions: positions, slot: slot, cursor: cursor,
                showInCourse: isSearching ? {
                    cursor.opened = "\(entry.id)/"
                    endSearch()
                } : nil,
                showTopic: search
            )
        )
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
        return layout.sections.first { !Self.isFolded($0, in: folded) && !$0.entries.isEmpty }?.entries.first?.id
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
    var hasMenu = false

    func body(content: Content) -> some View {
        if hover?.holdsText == true {
            content.textSelection(.enabled).overlay { if hasMenu { RightClickPastText() } }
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
/// the same app storage the list reads, so the head's list of pins and the pin agree.
struct NewCoursePlanMark: View {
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
struct NewCoursePlanTitleButton: View {
    let planID: Int
    let symbol: String
    let label: LocalizedStringKey
    let ink: Color
    var staysShown = false
    var size = NewCoursePlanLook.mark
    let hover: NewHoverFlag
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isOver = false
    @State private var focused = false

    var body: some View {
        let _ = NewCourseRenders.note(.pin, item: String(planID))
        let tokens = NewUITokens(scheme: scheme)
        let isShown = staysShown || hover.isOn || focused || voiceOver
        Button(action: action) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: GlyphSize.control))
                .foregroundStyle(ink)
                .frame(width: size.width, height: size.height)
                .background { KeyboardFocusWatch(isFocused: $focused) }
        }
        .buttonStyle(Round(fill: focused ? tokens.focus : isOver ? tokens.hover : .clear, press: tokens.press))
        .focusEffectDisabled()
        .highlightOnHover { isOver = $0 }
        .opacity(isShown ? 1 : 0)
        .fadesOut(isShown)
        .accessibilityLabel(label)
        .help(label)
    }

    private struct Round: ButtonStyle {
        let fill: Color
        let press: Color

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background { Circle().fill(configuration.isPressed ? press : fill) }
                .contentShape(Circle())
        }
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
        /// The chevron stands in the margin beside the column, where there is room for it.
        var hangs = true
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
        row = column.contentWidth
        isCentred = column.isCentred
        hangs = column.hasRailRoom
        // In the centred column a line that ends beyond it is no limit, however wide the list.
        self.line = column.isCentred ? line.flatMap { $0 < row ? $0 : nil } : line
        title = [column.isCentred ? nil : row, self.line].compactMap { $0 }.min()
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
        var found: [Range<Int>]?
    }

    fileprivate struct Root: View {
        let content: AnyView
        let environment: EnvironmentValues
        let motion: NewCoursePlansMotion

        var body: some View {
            content
                .padding(.horizontal, NewCoursePlansOwnRowView.sideReach)
                .padding(.vertical, NewCoursePlansOwnRowView.bleed)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .modifier(NewCoursePlansSurroundings(environment: environment))
                .reportsMotion(to: motion)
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
    private var host: NewCoursePlansHostingView<Root>?

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeHost()
    }

    fileprivate func catchUp() { host?.catchUp() }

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
                let host = NewCoursePlansHostingView(rootView: root)
                host.positions = positions
                host.motion = motion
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

/// A row that always has the list's width.
private struct NewCoursePlansWideRow<Content: View>: View {
    @Environment(\.plansScrollerInset) private var scrollerInset
    let positions: NewCoursePlanPositions
    @ViewBuilder let content: Content

    var body: some View {
        content.frame(width: max(positions.room.list - scrollerInset, 0), alignment: .leading)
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
    var isCentred: Bool
    var margin: CGFloat
    var hasRailRoom: Bool
    var guides: NewCoursePlanGuides
    var reducesMotion: Bool
    /// Looked at only with nothing to list.
    var hasReadPlans: Bool
}

/// The plans' column: the topics' headings and the dates start on its edge, the plans' text after the dates' margin. As
/// wide as the pane leaves it up to its full width, then in the pane's middle. Every row of the list shares it.
struct NewCoursePlansColumn: ViewModifier {
    let width: CGFloat
    /// What the dates take beside the plans, where they have room there.
    let margin: CGFloat

    init(width: CGFloat, margin: CGFloat) {
        self.width = width
        self.margin = width < NewCourseMetrics.datesBeside ? 0 : margin
    }

    private var margins: NewCourseMetrics.Margins { .plans(in: width) }
    var isCentred: Bool { width >= NewCourseMetrics.planColumn + 2 * NewCourseMetrics.Margins.wide.leading }
    /// In whole points: each plan is drawn in a view of its own, which AppKit puts on whole pixels. Measured a hair narrower
    /// than it is drawn, a plan kept room for a line it did not need.
    var contentWidth: CGFloat { max(width - margins.leading - margins.trailing, 0).rounded() }
    var textWidth: CGFloat { max(contentWidth - margin, 0) }
    /// Where the column starts across the pane.
    var contentLeading: CGFloat { margins.leading }
    /// Beside a PDF or at half a screen the ticks shrank to dots against the text, too small to use as a map: there are none
    /// (owner, 28 Dec 2026).
    var hasRailRoom: Bool { contentLeading >= NewCourseMetrics.railRoom }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isCentred ? NewCourseMetrics.planColumn : .infinity, alignment: .leading)
            .padding(.leading, margins.leading)
            // A centred column has room after it for a scroll bar; the others give up theirs to it.
            .padding(.trailing, isCentred ? 0 : margins.trailing)
            .frame(maxWidth: .infinity, alignment: .leading)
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
    /// In a narrow pane the margin is too small for the chevron, which would stand outside the next plan's card, at the
    /// pane's very edge: there it starts on the plans' own edge, as a folder's does in Resources.
    var hangs = true
    /// What the topic holds, while it is folded.
    var contents: NewCourseTopicContents?
    /// Where a search found its words in the title, in UTF-16.
    var found: [Range<Int>]?

    /// The chevron's column hangs in the margin, 18 pt wide, so its centre sits 9 pt left of the title's first letter,
    /// clear of the ticks at the pane's edge. Vertically the chevron's centre sits on the title's cap-height centre, not on its line box.
    nonisolated static let chevronWidth: CGFloat = 18
    /// The empty part of the chevron's column before its ink.
    nonisolated private static let chevronBearing: CGFloat = 4.5
    private var chevronReach: CGFloat { hangs ? Self.chevronWidth : Self.chevronBearing }
    /// Half the cap height of the title: how far above the baseline the chevron's centre sits.
    nonisolated private static func capCentre(_ size: CGFloat) -> CGFloat {
        NSFont.systemFont(ofSize: size, weight: .semibold).capHeight / 2
    }

    /// The title's size: the full size, or the largest step down at which the whole name fits the line.
    private var size: CGFloat {
        if isSpan { return TypeScale.control }
        guard let textWidth else { return NewCourseMetrics.topicSize }
        return NewCoursePlanType.size(title: title, tracking: Self.tracking, room: textWidth - (fold == nil ? 0 : Self.chevronWidth - chevronReach + Space.s6))
    }

    nonisolated private static let tracking: CGFloat = 0
    /// Named by Laer, by its plans' dates or as undated, it is no topic: a quiet label at the plans' size.
    private var isSpan: Bool { range == title }

    /// A smaller title keeps the header's height and its baseline where the full size sits, so the header is
    /// the same height whatever its size, and the plans measured below it stay where they are.
    private func holdingLine<Content: View>(_ size: CGFloat, _ content: Content) -> some View {
        let drop = NSFont.systemFont(ofSize: NewCourseMetrics.topicSize, weight: .semibold).ascender
            - NSFont.systemFont(ofSize: size, weight: .semibold).ascender
        return content
            .padding(.top, size < NewCourseMetrics.topicSize ? max(drop, 0) : 0)
            .frame(height: NewCourseMetrics.topicHeaderHeight, alignment: .top)
    }

    private func row(_ size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // One line, so a header keeps the height the list and the head measure it by; the whole
            // name is in its tooltip.
            Text(tokens.marking(found, in: title))
                .font(.system(size: size, weight: .semibold))
                .tracking(Self.tracking)
                // Past or not, a topic's name is in the text ink: pinned, it names where the reader is.
                .foregroundStyle(isSpan ? tokens.muted : tokens.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            if let range, !isSpan {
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
                // In step with the chevron, and at once for the keyboard: a curve of its own would play for that too.
                .transition(.opacity)
            }
        }
        .help(([title] + [isSpan ? nil : range, contents?.spokenText].compactMap { $0 }).joined(separator: ", "))
    }

    var body: some View {
        let _ = NewCourseRenders.note(.heading, item: title)
        let size = size
        // The header is taller than its line. Outside the button, that room leaves the fill even above and below the words.
        holdingLine(size, line(size))
    }

    @ViewBuilder private func line(_ size: CGFloat) -> some View {
        if let fold {
            // The hover fill reaches a little past the chevron and the date span, so it never touches the text.
            NewHomeButton(radius: Radius.m, chromeInset: -Space.s4, action: { toggle(fold.foldKey) }) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Image(systemName: Symbol.disclosure)
                        .font(.system(size: GlyphSize.micro, weight: .medium))
                        .foregroundStyle(tokens.muted)
                        .rotationEffect(.degrees(fold.isOpen ? 90 : 0))
                        // No taller, or it would stand out above the title's line.
                        .frame(width: Self.chevronWidth, height: 14)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capCentre(size) }
                        .accessibilityHidden(true)
                    row(size)
                }
                .padding(.trailing, Space.s6)
                .contentShape(Rectangle())
            }
            .padding(.leading, -chevronReach)
            .accessibilityLabel(title)
            .accessibilityValue(fold.isOpen ? Text("Expanded")
                : contents.map { Text("Collapsed, \($0.spokenText)") } ?? Text("Collapsed"))
            .accessibilityIdentifier("course.topic." + fold.foldKey)
        } else {
            row(size)
        }
    }
}
