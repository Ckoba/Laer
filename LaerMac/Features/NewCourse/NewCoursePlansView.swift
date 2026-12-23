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
    func setLines(plan: CGFloat, header: CGFloat) {
        planLine = plan
        headerLine = header
        if jumpFollowsLines, tracker.moveJumpLine(plan: plan, header: header) { schedule() }
    }

    /// The current jump aims at the default lines, not a place of its own (Back returning to where the list was).
    @ObservationIgnored private var jumpFollowsLines = false
    /// Each pinning heading's distance to the next section, which only that heading reads.
    @ObservationIgnored private var stickySlots: [String: NewCourseStickySlot] = [:]

    func stickySlot(for marker: String) -> NewCourseStickySlot {
        if let slot = stickySlots[marker] { return slot }
        let slot = NewCourseStickySlot()
        slot.distance = tracker.pushDistances[marker]
        stickySlots[marker] = slot
        return slot
    }
    /// Performs a scroll the tracker asks for: at once, or gliding with `animation` and calling `done` when it ends.
    @ObservationIgnored var perform: (NewCoursePlansTracker.Scroll, _ animation: Animation?, _ done: @escaping () -> Void) -> Void
        = { _, _, done in done() }
    /// The glide the current jump's first scroll takes; nil for one that cuts (keyboard, landing, Reduce Motion).
    @ObservationIgnored private var glide: Animation?
    /// Counts glides, so only the latest one's end lets the jump re-aim: an earlier glide ending mid-way through
    /// a later one must not cut it short.
    @ObservationIgnored private var glideCount = 0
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
    @ObservationIgnored private var beforeSearch: PlansPlace?

    func takePlaceBeforeSearch() -> PlansPlace? {
        defer { beforeSearch = nil }
        return beforeSearch
    }

    @ObservationIgnored private var showDescriptions: Bool
    @ObservationIgnored private var lastReading: (id: Int, top: CGFloat)?
    @ObservationIgnored private var reflowAnchor: (id: Int, top: CGFloat)?

    init(showDescriptions: Bool = false) {
        self.showDescriptions = showDescriptions
    }

    /// Keep the same lecture at the same distance from the reading line when lines rewrap or
    /// the descriptions above it change height. A gesture or explicit jump always takes priority.
    func keepReadingPlace() {
        guard tracker.jump == nil, !tracker.awaitsLanding, !tracker.outline.isSearching else { return }
        reflowAnchor = lastReading
    }

    private(set) var isResizing = false

    func liveResize(_ resizing: Bool) {
        guard isResizing != resizing else { return }
        // On release the distant rows remeasure too, moving the content above the reading line.
        if !resizing { keepReadingPlace() }
        isResizing = resizing
    }

    func setDescriptions(_ shown: Bool) {
        guard shown != showDescriptions else { return }
        keepReadingPlace()
        showDescriptions = shown
        for slot in slots.values { slot.showsDescription = shown }
    }

    /// Whether a plan's controls are drawn, rather than only its height kept.
    func isDrawn(_ id: Int) -> Bool { slots[id]?.nearby ?? false }

    func slot(for id: Int) -> NewCoursePlanSlot {
        if let slot = slots[id] { return slot }
        let slot = NewCoursePlanSlot()
        slot.showsDescription = showDescriptions
        slots[id] = slot
        return slot
    }

    private func updateWindow() {
        guard tracker.height > 0, !tracker.awaitsLanding else { return }
        // Measure all rows without interactive controls through the initial landing jump,
        // then attach controls only to the rows around where the list came to rest.
        if tracker.jump != nil && active.isEmpty { return }
        let nearby = tracker.nearbyPlans
        guard nearby != active else { return }
        for id in active.subtracting(nearby) { slots[id]?.nearby = false }
        for id in nearby.subtracting(active) { slots[id]?.nearby = true }
        active = nearby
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
        if on { releaseText() } else if let lastHeld, lastHeld.isOn { holdText(lastHeld) }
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

    func scrolled(to offset: CGFloat) {
        if tracker.scrolled(to: offset) { schedule() }
        trimEndRoom()
    }

    /// Empty room after the list's end, kept so a topic folded from the head can bring its header
    /// to rest under the head when too little is left below to scroll there. It goes as the person scrolls back up,
    /// only ever the part below the window's bottom edge, so nothing on screen moves.
    private(set) var endRoom: CGFloat = 0
    /// Where the list's own content ends, before the room.
    @ObservationIgnored private var contentEnd: CGFloat = 0

    /// Room for a whole window below anything, before a fold that may leave the list too short.
    func keepRoomBelow() {
        endRoom = max(endRoom, tracker.height)
    }

    func listEnds(at offset: CGFloat) {
        contentEnd = offset
        trimEndRoom()
    }

    private func trimEndRoom() {
        guard endRoom > 0 else { return }
        let needed = max(tracker.scrollOffset + tracker.height - contentEnd, 0)
        if needed < endRoom - 0.5 { endRoom = needed < 0.5 ? 0 : needed }
    }

    func layoutChanged(_ outline: NewCoursePlansTracker.Outline) {
        if outline.isSearching, let place = tracker.place { beforeSearch = place }
        if tracker.layoutChanged(outline) {
            reflowAnchor = nil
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
        reflowAnchor = nil
        glide = nil
        tracker.personScrolled()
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
        let clip = scrollView.contentView
        let y = max(clip.bounds.minY + offset - old, 0)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    func shouldLand() -> Bool { tracker.shouldLand() }

    func mark(_ id: Int?) {
        if let changed = tracker.mark(id) { publish(changed) }
    }

    /// `plan`: the plan jumped to, which stays the one in view while it stands where the jump leaves it.
    /// `glide`: the jump's first scroll glides there (a pointer click, owner 8 Dec 2026); any correction after it cuts.
    func jump(to marker: String, line: CGFloat? = nil, isRow: Bool, plan: Int? = nil, glide: Animation? = nil) {
        jumpFollowsLines = line == nil
        let line = line ?? (marker.hasPrefix("plan-") ? planLine : headerLine)
        self.glide = glide
        if let scroll = tracker.startJump(marker: marker, line: line, isRow: isRow, plan: plan) { run(scroll) }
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
            if let anchor = reflowAnchor, tracker.jump == nil, let offset = tracker.planOffsets[anchor.id] {
                let clip = scrollView.contentView
                // On a busy Mac the rows can say where they are now before the scroll view has grown to hold them, and
                // the list would stop at its old end.
                if offset - anchor.top > document.frame.height - clip.bounds.height {
                    (scrollView.window?.contentView ?? scrollView.superview)?.layoutSubtreeIfNeeded()
                }
                let y = max(0, min(offset - anchor.top, document.frame.height - clip.bounds.height))
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
                scrollView.reflectScrolledClipView(clip)
                tracker.scrolled(to: clip.bounds.minY)
            }
            reflowAnchor = nil
            let bounds = scrollView.contentView.bounds
            edges.atStart = bounds.minY <= 0.5
            edges.atEnd = bounds.maxY >= document.frame.height - 0.5
        }
        NewCourseRenders.note(.settle)
        let layoutChanged = tracker.geometryChanged
        let (changed, scroll) = tracker.settle(edges: edges)
        if layoutChanged {
            for (marker, slot) in stickySlots where slot.distance != tracker.pushDistances[marker] {
                slot.distance = tracker.pushDistances[marker]
            }
        }
        updateWindow()
        if let changed { publish(changed) }
        if let current, let top = top(of: current) { lastReading = (current, top) }
        else { lastReading = nil }
        if let scroll { run(scroll) }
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
            guard let window, let scroll = enclosingScrollView else { return }
            positions?.scrollView = scroll
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positions?.liveResize(true) }
            })
            observers.append(center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positions?.liveResize(false) }
            })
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
                let taken = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return taken ? nil : event
            }
        }

        /// True when the list took the event, so it goes no further.
        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, let scroll = enclosingScrollView else { return false }
            guard positions?.pendingJump != nil || event.type == .scrollWheel else { return false }
            switch event.type {
            case .scrollWheel:
                let point = scroll.convert(event.locationInWindow, from: nil)
                guard scroll.bounds.contains(point) else { return false }
                // Hit-testing the window costs a walk of every row, too much for each wheel step; a wheel over a
                // panel floating above the list only keeps the list's rows from the pointer a moment longer.
                positions?.wheelTurned()
                guard positions?.pendingJump != nil else { return false }
                // Not when the wheel is over another scroller floating above the list, as the overview panel.
                if let hit = window.contentView?.hitTest(window.contentView?.convert(event.locationInWindow, from: nil) ?? .zero),
                   let other = hit.enclosingScrollView, other !== scroll { return false }
                positions?.personScrolled()
            case .keyDown where Self.scrollKeys.contains(event.keyCode):
                positions?.personScrolled()
            default:
                break
            }
            return false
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

/// Lets the list's rows take the pointer only while the person is not scrolling it. Only this reads the
/// scrolling state, so it changing twice a scroll redraws nothing else.
private struct NewCourseStillWhileScrolling: ViewModifier {
    let positions: NewCoursePlanPositions

    func body(content: Content) -> some View {
        content.allowsHitTesting(!positions.isScrolling)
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
    private var hasIndex: Bool { overviewOpen && !plans.isEmpty && (NewCourseText.words(query).isEmpty || hasSearchIndex) }
    @State private var hasSearchIndex = false
    /// Leave room for the narrow plan column beside the index, including its hanging topic chevron.
    private var stacked: Bool { paneWidth < NewCourseOverview.panelWidth + NewCourseMetrics.half - 2 * NewCourseMetrics.railClearance }
    private var indexWidth: CGFloat { hasIndex && !stacked ? NewCourseOverview.panelWidth : 0 }
    private var indexHeight: CGFloat {
        guard hasIndex, stacked else { return 0 }
        let rows: CGFloat = paneHeight >= NewCourseMetrics.half ? 3 : 2
        return NewCourseOverview.toolbarHeight + rows * NewCourseOverview.stackedRowHeight(order: order)
    }
    private var order: NewCourseOverviewOrder { .effective(stored: overviewOrder, plans: plans) }
    private var width: CGFloat { paneWidth - indexWidth }
    /// The list's height below the head's lower edge, its content's top line, and any index stacked above it.
    /// The scroller itself reaches the canvas's top (see `NewCoursePlansChrome`), unless an index is stacked above.
    private var height: CGFloat { max(paneHeight - NewCourseHead.band - indexHeight, 0) }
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
            showsSpine: showsSpine, width: width, stackedIndex: hasIndex && stacked,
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
        ScrollViewReader { proxy in
            ScrollView {
                list(layout, proxy: proxy)
            }
            .modifier(NewCourseFileListKeys(
                cursor: cursor, label: "Plans", items: { Self.files(rows(layout), courseId: course.courseId).map(\.item) },
                start: { firstFile(in: $0, layout: layout) },
                approach: { item in
                    // Once the person has scrolled far away, the row's plan comes back first, as in Finder.
                    guard let planID = item.planID, !positions.isDrawn(planID) else { return }
                    jump(to: planID, layout: layout, proxy: proxy)
                },
                open: { item, openURL in
                    guard let row = Self.files(rows(layout), courseId: course.courseId).first(where: { $0.item == item }) else { return }
                    cursor.opened = item.id
                    row.file.open(courseId: course.courseId, plan: row.plan, navigation: navigation, openURL: openURL)
                }
            ))
            // Only the scroll indicator stays clear of the head.
            .contentMargins(.top, chrome.inset, for: .scrollIndicators)
            .coordinateSpace(name: Self.scrollSpace)
            .onChange(of: height, initial: true) {
                positions.viewportChanged(height: height)
                bind(proxy)
            }
            .onChange(of: chrome(layout), initial: true) { _, chrome in
                positions.setLines(plan: chrome.planLine, header: chrome.headerLine)
                cursor.topInset = chrome.coveredTop
                bind(proxy)
                if headLayout?.titleRoom != chrome.titleRoom { headLayout?.titleRoom = chrome.titleRoom }
            }
            .onDisappear { headLayout?.titleRoom = nil }
            .onChange(of: outline(layout), initial: true) { _, outline in positions.layoutChanged(outline) }
            .onChange(of: layout.landingPlanID, initial: true) { _, _ in
                bind(proxy)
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
                    jump(to: planID, layout: layout, proxy: proxy)
                } else {
                    land(layout, proxy: proxy)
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
                    leaveSearch(layout, proxy: proxy)
                }
            }
            .onChange(of: column.textWidth) { positions.keepReadingPlace() }
            // A refresh, or the reading lists of a course read for the first time, can make the plans above taller.
            .onChange(of: plans) { positions.keepReadingPlace() }
            .onChange(of: showDescriptions) { _, shown in
                positions.setDescriptions(shown)
            }
            .onChange(of: todayRequests) { land(layout, proxy: proxy, glide: pointerGlide) }
            .background(NewCoursePlanRequestWatch(courseId: course.courseId) { jump(to: $0, layout: layout, proxy: proxy) })
            .padding(.leading, indexWidth)
            // Only an index stacked above keeps the list below it: the index is a panel of its own across the pane.
            .padding(.top, chrome(layout).place == .belowIndex ? NewCourseHead.band + indexHeight : 0)
            .overlay(alignment: .topLeading) {
                if !layout.isEmpty && (!layout.isSearching || hasSearchIndex) {
                    NewCourseOverview(
                        courseId: course.courseId, layout: layout, positions: positions,
                        hue: tokens.courseColors(for: course.courseId), isOpen: $overviewOpen,
                        order: Binding(get: { order },
                                       set: { overviewOrder = $0.rawValue }),
                        availableHeight: hasIndex ? (stacked ? indexHeight : max(paneHeight - NewCourseHead.band, 0))
                            : max(height - Space.s24, 120),
                        stacked: stacked,
                        select: { jump(to: $0, layout: layout, proxy: proxy, glide: pointerGlide) }
                    )
                    .frame(width: hasIndex ? (stacked ? paneWidth : indexWidth) : nil)
                    .padding(.top, NewCourseHead.band)
                }
            }
        }
    }

    #if DEBUG
    /// How often the list looks at the clock: every minute, or quicker while a spec plays minutes passing.
    static var minute: TimeInterval = 60
    #else
    static let minute: TimeInterval = 60
    #endif

    static let overviewOpenKey = "coursePlansOverviewOpen"
    nonisolated static let scrollSpace = "course-plans-scroll"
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
        NewCoursePlansChrome.make(leading: topicLeading, controlsMinX: headLayout?.controlsMinX,
                                  searchRoom: headLayout?.searchRoom ?? 0, indexWidth: indexWidth,
                                  stackedIndex: hasIndex && stacked)
    }

    /// With no heading that pins (no named topic and nothing undated), the name has nothing to make room for.
    private func chrome(_ layout: NewCoursePlansLayout) -> NewCoursePlansChrome {
        var chrome = chrome
        if layout.undated.isEmpty, !layout.sections.contains(where: { $0.name != nil }) {
            chrome.titleRoom = indexWidth > 0 ? indexWidth - Space.s12 - Space.pageEdge : nil
        }
        return chrome
    }

    /// Scrolls the position logic asks for go through this list's proxy, anchored for its height. A line is
    /// below the content's top line, which is `inset` below the scroller's own top.
    private func bind(_ proxy: ScrollViewProxy) {
        positions.perform = { [height, inset = chrome.inset] scroll, animation, done in
            let anchor = UnitPoint(x: 0, y: (inset + scroll.line) / max(height + inset, 1))
            if let animation {
                withAnimation(animation) { proxy.scrollTo(scroll.target, anchor: anchor) }
                // An animated scroll's completion comes at once, before the list has moved: the glide ends when
                // the list reports its marker on its line, or at the latest once the glide's time is up.
                DispatchQueue.main.asyncAfter(deadline: .now() + Motion.revealSeconds) { done() }
            } else {
                NewHomeInput.animate(nil) { proxy.scrollTo(scroll.target, anchor: anchor) }
                done()
            }
        }
    }

    /// A jump made by a pointer click glides there (owner, 8 Dec 2026); the keyboard and Reduce Motion cut.
    private var pointerGlide: Animation? {
        NewHomeInput.pointerAnimation(Motion.reveal, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
    }

    private func land(_ layout: NewCoursePlansLayout, proxy: ScrollViewProxy, glide: Animation? = nil) {
        guard let id = layout.landingPlanID else { return }
        // The list opens on the plan before the next one, but the next is the one the course is at.
        let mark = layout.nextPlanID ?? id
        positions.mark(mark)
        reveal(id, layout: layout, proxy: proxy, holding: mark, glide: glide)
    }

    /// A cleared search leaves the list where it was, or at the plan whose file was opened from the results.
    private func leaveSearch(_ layout: NewCoursePlansLayout, proxy: ScrollViewProxy) {
        let place = positions.takePlaceBeforeSearch()
        if let plan = cursor.opened.flatMap({ Int($0.prefix { $0 != "/" }) }) {
            jump(to: plan, layout: layout, proxy: proxy)
        } else if let place, isRow(place.planID, in: layout) {
            bind(proxy)
            positions.jump(to: NewCoursePlansTracker.planMarker(place.planID), line: place.top, isRow: true)
        }
    }

    private func jump(to planID: Int, layout: NewCoursePlansLayout, proxy: ScrollViewProxy, glide: Animation? = nil) {
        positions.mark(planID)
        reveal(planID, layout: layout, proxy: proxy, holding: planID, glide: glide)
    }

    /// Scrolls to a plan. A folded topic that holds it opens first, and the scroll waits for its plans to be laid out.
    /// `holding`: the plan that stays the one in view while it stands where the scroll leaves it.
    private func reveal(
        _ planID: Int, layout: NewCoursePlansLayout, proxy: ScrollViewProxy, holding: Int?, glide: Animation? = nil
    ) {
        if let key = Self.foldKey(of: planID, in: layout), folded(layout).contains(key) {
            foldAnimation = nil
            NewHomeInput.animate(nil) {
                collapsedStored = NewCourseCollapsedTopics.expanding(key, in: collapsedStored)
            }
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                scroll(toPlan: planID, layout: layout, proxy: proxy, holding: holding, glide: glide)
            }
        } else {
            scroll(toPlan: planID, layout: layout, proxy: proxy, holding: holding, glide: glide)
        }
    }

    /// A plan's start goes right under the head. The first plan of a topic brings its header with it.
    private func scroll(toPlan id: Int, layout: NewCoursePlansLayout, proxy: ScrollViewProxy, holding: Int?, glide: Animation?) {
        let marker = NewCoursePlanPositions.landing(on: id, in: layout)
        // A laid-out row is reached by its marker, which lands exactly; one not laid out yet only by its row.
        aim(at: marker, isRow: isRow(id, in: layout), plan: holding, proxy: proxy, glide: glide)
    }

    /// Whether the list holds the plan as a row: it is there, and not in a folded topic.
    private func isRow(_ id: Int, in layout: NewCoursePlansLayout) -> Bool {
        Self.foldKey(of: id, in: layout).map { !folded(layout).contains($0) } ?? (layout.section(containing: id) != nil)
    }

    /// Scrolls so a marker sits at the landing line, below the scroller's top edge.
    private func aim(at marker: String, isRow: Bool, plan: Int? = nil, proxy: ScrollViewProxy, glide: Animation? = nil) {
        bind(proxy)
        positions.jump(to: marker, isRow: isRow, plan: plan, glide: glide)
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

    private func list(_ layout: NewCoursePlansLayout, proxy: ScrollViewProxy) -> some View {
        let _ = NewCourseRenders.track(positions)
        let chrome = chrome(layout)
        // Keep the markers and measured heights in document coordinates, even when a plan's
        // controls are out of range. Never ask a lazy stack to estimate variable-height rows.
        // Make the stack the scroll view's direct content, so scrollTo uses the same coordinates as the rows.
        // The content starts below the head's band: what the list reads is measured from there.
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: chrome.inset).accessibilityHidden(true)
            listRows(layout, proxy: proxy, chrome: chrome)
        }
    }

    private func listRows(_ layout: NewCoursePlansLayout, proxy: ScrollViewProxy, chrome: NewCoursePlansChrome) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.scrollSpace)).minY } action: { [inset = chrome.inset] top in
                    positions.scrolled(to: inset - top)
                }
                .overlay(alignment: .top) {
                    // Under an index stacked above, the scroller starts below the head: only the gap above the
                    // pinned heading is left to cover.
                    NewCourseHeadCover(tokens: tokens, height: chrome.place == .belowIndex ? chrome.pinTop : chrome.inset,
                                       space: Self.scrollSpace)
                }
                // Over the plans, under the pinned heading, which shares the head's row where there is room.
                .zIndex(0.5)
            ForEach(rows(layout)) { row in
                Group {
                    switch row {
                    case .empty:
                        // Under the head's fade, as the other tabs' top margin puts theirs.
                        emptyState(state: state).padding(.top, NewCourseHead.fade)
                    case .pinned:
                        pinnedGroup(layout, proxy: proxy)
                    case .belowPinned:
                        // Where the rows below the pinned group start: it moves only as the group comes and goes.
                        Color.clear.frame(height: 0)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: {
                                positions.pinnedGroupEnds(at: $0)
                            }
                    case .heading(_, let title, let range, let past, let topSpace, let fold, let marker, let contents):
                        heading(title, range: range, past: past, topSpace: topSpace, fold: fold, marker: marker,
                                contents: contents, chrome: chrome)
                    case .now(_, let spaceAbove):
                        nowLine(spaceAbove: spaceAbove)
                    case .plan(let entry, let spaceAbove):
                        plan(entry, spaceAbove: spaceAbove)
                            .transition(.opacity)
                    }
                }
                .modifier(row.isEmptyState ? column.forState : column)
                // A pinned heading passes over the plans scrolling under it.
                .zIndex(row.isHeading ? 1 : 0)
            }
            Color.clear.frame(height: 80)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).maxY } action: {
                    positions.listEnds(at: $0)
                }
            NewCourseEndRoom(positions: positions)
        }
        .coordinateSpace(name: Self.contentSpace)
        .background(NewCoursePlansScrollWatch(positions: positions))
        .modifier(NewCourseStillWhileScrolling(positions: positions))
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

        var isHeading: Bool {
            if case .heading = self { true } else { false }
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

    @ViewBuilder private func emptyState(state: CollectionState) -> some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        // Only a list that was read, or a saved one shown offline, can have no results; before that, its load
        // (or its failure) shows instead, as in Resources. Plans whose reading lists are unread are not that yet.
        let isRead = model.plans[course.courseId]?.contains { $0.columns != nil } == true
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
    /// A heading with a marker pins (see `NewCoursePlansChrome`): it is the one heading of its section, in the list
    /// and pinned alike, so it fits the room it pins into before it moves and never changes on pinning.
    @ViewBuilder
    private func heading(
        _ title: String, range: String?, past: Bool, topSpace: CGFloat, fold: (isOpen: Bool, foldKey: String)? = nil,
        marker: String? = nil, contents: NewCourseTopicContents? = nil, chrome: NewCoursePlansChrome? = nil
    ) -> some View {
        let room = marker == nil ? nil : chrome?.headingRoom
        let textWidth = [showsSpine ? nil : column.textWidth, room].compactMap { $0 }.min()
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: topSpace)
            if let marker { scrollMarker(marker) }
            let heading = NewCourseTopicHeading(tokens: tokens, title: title, range: range, past: past, fold: fold,
                                                toggle: { toggleFold($0, marker: marker) },
                                                textWidth: textWidth, contents: contents)
            if let marker, let chrome {
                heading
                    // Across the whole line it may take, so a plan's longer lines never show beside its words.
                    .frame(maxWidth: room ?? .infinity, alignment: .leading)
                    .background(alignment: .leading) {
                        NewCourseTitleBacking(tokens: tokens)
                            .padding(.leading, fold == nil ? 0 : -NewCourseTopicHeading.chevronWidth)
                            .padding(.top, -chrome.backingAbove)
                    }
                    .modifier(NewCourseStickyHeading(slot: positions.stickySlot(for: marker), pin: chrome.pinTop,
                                                     reach: chrome.backingAbove, space: Self.scrollSpace))
            } else {
                heading
            }
        }
        .modifier(HeaderTop(marker: marker, topSpace: topSpace) { marker, top in
            positions.header(marker, offset: top)
        })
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

    private func nowLine(spaceAbove: CGFloat) -> some View {
        HStack(spacing: 0) {
            Circle().fill(tokens.now).frame(width: 7, height: 7)
            Rectangle().fill(tokens.now).frame(height: 1)
        }
        .frame(height: 7)
        .padding(.top, spaceAbove)
        .accessibilityElement()
        .accessibilityLabel("Now")
    }

    private func plan(_ entry: NewCoursePlanEntry, spaceAbove: CGFloat) -> some View {
        let slot = positions.slot(for: entry.id)
        return VStack(alignment: .leading, spacing: 0) {
            scrollMarker(NewCoursePlansTracker.planMarker(entry.id))
            NewCourseMeasuredPlan(
                slot: slot, width: column.textWidth,
                block: NewCoursePlanBlock(
                    entry: entry, course: course,
                    showsSpine: showsSpine, bleed: NewCourseMetrics.cardBleed(for: width),
                    positions: positions, slot: slot,
                    fileLines: width < NewCourseOverview.panelWidth ? 4 : 2,
                    textWidth: showsSpine ? nil : column.textWidth, cursor: cursor,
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

    private func pinnedGroup(_ layout: NewCoursePlansLayout, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(String(localized: "Pinned"), range: nil, past: false, topSpace: 0)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(layout.pinned) { entry in
                    NewCoursePinnedRow(
                        entry: entry, courseId: course.courseId,
                        go: { jump(to: entry.id, layout: layout, proxy: proxy, glide: pointerGlide) },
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

    /// The same layout and height without buttons, focus responders, hover tracking, menus or accessibility nodes,
    /// for measuring an offscreen plan.
    var measuringOnly: some View { Content(block: self, hover: nil).accessibilityHidden(true) }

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
        private var textWidth: CGFloat? { block.textWidth }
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

        private var titleWeight: Font.Weight { entry.title.isEmpty || entry.isCancelled ? .medium : .semibold }

        /// A narrow column takes the pin tight against the title, and steps the title down just far enough that
        /// its longest word stays whole beside the buttons' place. Their room is kept when they are hidden, so
        /// the title never moves when the pointer arrives.
        private var titleGap: CGFloat { isNarrow ? 0 : Space.s4 }
        private var isNarrow: Bool { textWidth.map { $0 < NewCoursePlanType.narrow } ?? false }

        private var titleSize: CGFloat {
            let role: NewCoursePlanType.Role = isNext ? .next : .plan
            guard let textWidth else { return NewCoursePlanType.steps(role)[0] }
            return NewCoursePlanType.size(
                role, title: entry.displayTitle, weight: titleWeight == .semibold ? .semibold : .medium,
                room: textWidth - (Size.controlSmall + titleGap) * (showInCourse == nil ? 2 : 3)
            )
        }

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
                        let count = showInCourse == nil ? 2 : 3
                        Image(systemName: Symbol.planPin)
                            .font(.system(size: GlyphSize.row))
                            .hidden()
                            .frame(
                                width: Size.controlSmall * CGFloat(count) + titleGap * CGFloat(count - 1),
                                height: Size.controlSmall
                            )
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
    @FocusState private var focused: Bool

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
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focused)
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

/// The plans' column: centred at full width, where the dates hang in a margin spine, and elsewhere clear of
/// the rail at the pane's leading edge. Every row of the list shares it.
struct NewCoursePlansColumn: ViewModifier {
    let showsSpine: Bool
    let width: CGFloat
    var stackedIndex = false
    /// Searching with no overview rail: no rail and no topic chevrons to keep clear of.
    var railless = false
    // When the index moves above the list its tick rail is gone. Give that space back to the
    // text, keeping room for the hanging disclosure and the card on both sides.
    private var leading: CGFloat {
        if showsSpine { return 0 }
        return stackedIndex ? NewCourseTopicHeading.chevronWidth + Space.s4
            : NewCourseMetrics.plansLeading(for: width, railless: railless)
    }

    private var trailing: CGFloat {
        if showsSpine { return 0 }
        return stackedIndex ? leading : NewCourseMetrics.plansTrailing(for: width)
    }

    var textWidth: CGFloat { showsSpine ? NewCourseMetrics.planColumn : width - leading - trailing }
    /// Where the text starts across the list: in the centred column at full width, else after the leading inset.
    var textLeading: CGFloat { showsSpine ? max(width - NewCourseMetrics.planColumn, 0) / 2 : leading }

    /// The empty or failed state takes the column every course tab centres its state in, not the plans' own.
    var isState = false

    var forState: NewCoursePlansColumn { NewCoursePlansColumn(showsSpine: showsSpine, width: width, isState: true) }

    @ViewBuilder func body(content: Content) -> some View {
        if isState {
            // Centred across the list tabs' full-width column, so "No results" sits mid-pane as in Resources.
            content.newCourseListColumn(width: width)
        } else {
            plansColumn(content)
        }
    }

    private func plansColumn(_ content: Content) -> some View {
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
