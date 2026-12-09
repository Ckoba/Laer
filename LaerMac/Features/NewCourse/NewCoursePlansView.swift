import Combine
import LaerCore
import SwiftUI

/// The Plans list's position logic (`NewCoursePlansTracker`) wired to the screen. Rows only record where they
/// sit; the tracker settles once a run-loop pass, after every row that moved in it has reported, and only a
/// real change to the plan in view, the headers' rooms or the cover is published. Only the overview reads
/// `current`, only the topic headers `rooms` and only the cover `cover`, so none of them redraws the list.
@MainActor @Observable final class NewCoursePlanPositions {
    /// Where a jump puts its marker, below the scroller's top edge: under the head's band and fade. A topic
    /// header sticks here too, so a topic's first plan lands with its header where the header then stays.
    nonisolated static let landingLine = NewCourseHead.band + NewCourseHead.fade
    /// Where a plan in the middle of a topic lands: below its topic's header, stuck at the landing line, as far
    /// as a topic's first plan sits below its header, so every plan of a topic comes to rest in the same place.
    nonisolated static let planLine = landingLine + NewCourseMetrics.topicHeaderHeight + 20

    @ObservationIgnored private(set) var tracker = NewCoursePlansTracker(
        band: NewCourseHead.band, landingLine: landingLine, headerHeight: NewCourseMetrics.topicHeaderHeight
    )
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

    var current: Int?
    var rooms: [String: CGFloat] = [:]
    var cover: NewCoursePlansTracker.Cover?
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
        heldText.append(flag)
    }

    private func releaseText() {
        heldText.forEach { $0.holdsText = false }
        heldText = []
    }

    private func scrolling(_ on: Bool) {
        guard isScrolling != on else { return }
        isScrolling = on
        if on { releaseText() }
    }

    /// A wheel or trackpad step over the list: scrolling until the wheel rests a moment, or a live scroll ends.
    func wheelTurned() {
        wheelTurns += 1
        let turn = wheelTurns
        scrolling(true)
        wheelRest = Task { [weak self, wheelPause] in
            try? await Task.sleep(for: wheelPause)
            guard let self, turn == wheelTurns, !liveScroll else { return }
            scrolling(false)
        }
    }

    /// Where a jump to a plan aims: its start whole under the head. The first plan of a topic brings its header
    /// with it; any other plan of a topic lands below that topic's header, stuck under the head.
    static func landing(on id: Int, in layout: NewCoursePlansLayout) -> (marker: String, line: CGFloat) {
        // A search's results keep their topic headers, which stick as they do in the whole list.
        guard let section = layout.section(containing: id), section.name != nil else {
            return (NewCoursePlansTracker.planMarker(id), landingLine)
        }
        guard section.entries.first?.id == id else { return (NewCoursePlansTracker.planMarker(id), planLine) }
        return (NewCoursePlansTracker.headerMarker(sectionID: section.id), landingLine)
    }

    /// A plan's top below the scroller's top edge, while the list holds it.
    func top(of planID: Int) -> CGFloat? { tracker.planOffsets[planID].map { $0 - tracker.scrollOffset } }
    var tops: [Int: CGFloat] { tracker.tops }
    var headerTops: [String: CGFloat] { tracker.headerTops }
    var pendingJump: NewCoursePlansTracker.Jump? { tracker.jump }
    var hasLanded: Bool { tracker.hasLanded }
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

    /// Empty room after the list's end, kept so a topic folded under its stuck header can leave the header
    /// where it stands when too little is left below to scroll there. It goes as the person scrolls back up,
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
        if tracker.layoutChanged(outline) { schedule() }
    }

    func viewportChanged(height: CGFloat) {
        if tracker.viewportChanged(height: height) { schedule() }
    }

    func personScrolled() {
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
    func jump(to marker: String, line: CGFloat, isRow: Bool, plan: Int? = nil, glide: Animation? = nil) {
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
            let bounds = scrollView.contentView.bounds
            edges.atStart = bounds.minY <= 0.5
            edges.atEnd = bounds.maxY >= document.frame.height - 0.5
        }
        NewCourseRenders.note(.settle)
        let (changed, scroll) = tracker.settle(edges: edges)
        if let changed { publish(changed) }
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
        if rooms != state.rooms { rooms = state.rooms }
        if cover != state.cover { cover = state.cover }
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
            guard window != nil, let scroll = enclosingScrollView else { return }
            positions?.scrollView = scroll
            let center = NotificationCenter.default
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
    var overviewOpen = false

    var body: some View {
        NewCoursePlansList(
            course: course, plans: model.plans[course.courseId] ?? [], topics: model.topics[course.courseId] ?? [],
            state: model.plansState[course.courseId] ?? CollectionState(), query: query, width: width, height: height,
            todayRequests: todayRequests, overviewOpen: overviewOpen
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("coursePlansOverviewOrder") private var overviewOrder = NewCourseOverviewOrder.topic.rawValue
    @AppStorage private var pinnedStored: String
    @AppStorage private var collapsedStored: String
    @State private var memo = Memo<LayoutKey, NewCoursePlansLayout>()
    @State private var positions = NewCoursePlanPositions()
    @State private var overviewOpen: Bool
    /// How the next fold or unfold plays: set by a pointer click, nil for the keyboard and a jump.
    @State private var foldAnimation: Animation?
    @FocusState private var focusedRow: String?

    let course: Course
    let plans: [PlanPreview]
    let topics: [LaerCore.Topic]
    let state: CollectionState
    let query: String
    let width: CGFloat
    let height: CGFloat
    let todayRequests: Int

    init(
        course: Course, plans: [PlanPreview], topics: [LaerCore.Topic], state: CollectionState, query: String,
        width: CGFloat, height: CGFloat, todayRequests: Int, overviewOpen: Bool
    ) {
        _overviewOpen = State(initialValue: overviewOpen)
        self.course = course
        self.plans = plans
        self.topics = topics
        self.state = state
        self.query = query
        self.width = width
        self.height = height
        self.todayRequests = todayRequests
        _pinnedStored = AppStorage(wrappedValue: "", NewCoursePins.key(courseId: course.courseId))
        _collapsedStored = AppStorage(wrappedValue: "", NewCourseCollapsedTopics.key(courseId: course.courseId))
    }

    private struct LayoutKey: Equatable {
        var plans: [PlanPreview]
        var topics: [LaerCore.Topic]
        var minute: Date
        var pinned: String
        var query: String
        var timeZone: TimeZone
    }

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
    private var timeZone: TimeZone { model.profileTimeZone ?? .current }
    private var showsSpine: Bool { width >= NewCourseMetrics.wide }
    private var column: NewCoursePlansColumn { NewCoursePlansColumn(showsSpine: showsSpine, width: width) }

    private func layout(now: Date) -> NewCoursePlansLayout {
        let key = LayoutKey(
            plans: plans, topics: topics, minute: now, pinned: pinnedStored,
            query: query, timeZone: timeZone
        )
        return memo.value(for: key) {
            NewCoursePlansLayout.make(
                plans: key.plans, topics: key.topics, now: now, pinned: NewCoursePins.decode(key.pinned),
                query: key.query, timeZone: key.timeZone, locale: locale
            )
        }
    }

    var body: some View {
        TimelineView(NewCoursePlansClock(minute: Self.minute)) { context in
            let now = context.date
            let _ = NewCourseRenders.note(.minute)
            content(layout(now: now), now: now)
        }
        .task {
            async let plans: Void = model.loadPlans(courseId: course.courseId)
            async let topics: Void = model.loadTopics(courseId: course.courseId)
            _ = await (plans, topics)
        }
        .courseRefresh { [courseId = course.courseId] in
            async let plans: Void = model.loadPlans(courseId: courseId, force: true)
            async let topics: Void = model.loadTopics(courseId: courseId, force: true)
            _ = await (plans, topics)
        }
        .accessibilityIdentifier("course.plans")
    }

    // MARK: Content

    private func content(_ layout: NewCoursePlansLayout, now: Date) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                list(layout, now: now, proxy: proxy)
            }
            .coordinateSpace(name: Self.scrollSpace)
            .onChange(of: height, initial: true) { positions.viewportChanged(height: height) }
            .onChange(of: outline(layout), initial: true) { _, outline in positions.layoutChanged(outline) }
            .onChange(of: layout.landingPlanID, initial: true) { _, _ in
                bind(proxy)
                positions.layoutChanged(outline(layout))
                guard positions.shouldLand() else { return }
                // A plan opened from elsewhere before this list existed is where it lands.
                if let planID = navigation.openedPlanId(in: course.courseId), layout.section(containing: planID) != nil
                    || layout.undated.contains(where: { $0.id == planID }) {
                    jump(to: planID, layout: layout, proxy: proxy)
                } else {
                    land(layout, proxy: proxy)
                }
            }
            .onChange(of: todayRequests) { land(layout, proxy: proxy, glide: pointerGlide) }
            .background(NewCoursePlanRequestWatch(courseId: course.courseId) { jump(to: $0, layout: layout, proxy: proxy) })
            .overlay(alignment: .top) { NewCoursePlansCover(positions: positions, tokens: tokens) }
            // The rail and the overview it opens sit at the far left of the content (owner, 7 Dec 2026).
            .overlay(alignment: .topLeading) {
                if !layout.isSearching || layout.entriesInOrder.count > 5 {
                    NewCourseOverview(
                        layout: layout, positions: positions, hue: tokens.courseColors(for: course.courseId), isOpen: $overviewOpen,
                        order: Binding(get: { NewCourseOverviewOrder(rawValue: overviewOrder) ?? .topic },
                                       set: { overviewOrder = $0.rawValue }),
                        availableHeight: max(height - NewCourseHead.band - 24, 120),
                        select: { jump(to: $0, layout: layout, proxy: proxy, glide: pointerGlide) }
                    )
                    .padding(.top, NewCourseHead.band + 6)
                    .padding(.leading, NewCourseMetrics.railInset)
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

    nonisolated static let scrollSpace = "course-plans-scroll"
    /// The list's own content: rows report where they sit in it, which changes only when the layout does.
    nonisolated static let contentSpace = "course-plans-content"

    /// What the position logic needs to know of the layout.
    private func outline(_ layout: NewCoursePlansLayout) -> NewCoursePlansTracker.Outline {
        NewCoursePlansTracker.Outline(
            undated: layout.undated.map(\.id),
            sections: layout.sections.map {
                .init(id: $0.id, topicKey: $0.topicKey, name: $0.name, range: $0.range, isPast: $0.isPast,
                      planIDs: $0.entries.map(\.id))
            },
            isSearching: layout.isSearching, firstPlanRow: firstPlanRow(layout), landingPlanID: layout.landingPlanID
        )
    }

    /// Scrolls the position logic asks for go through this list's proxy, anchored for its height.
    private func bind(_ proxy: ScrollViewProxy) {
        positions.perform = { [height] scroll, animation, done in
            let anchor = UnitPoint(x: 0, y: scroll.line / max(height, 1))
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
        positions.mark(layout.nextPlanID)
        reveal(id, layout: layout, proxy: proxy, glide: glide)
    }

    private func jump(to planID: Int, layout: NewCoursePlansLayout, proxy: ScrollViewProxy, glide: Animation? = nil) {
        positions.mark(planID)
        reveal(planID, layout: layout, proxy: proxy, holds: true, glide: glide)
    }

    /// Scrolls to a plan. A folded topic that holds it opens first, and the scroll waits for its plans to be laid out.
    /// `holds`: the plan stays the one in view while it stands where the scroll leaves it.
    private func reveal(
        _ planID: Int, layout: NewCoursePlansLayout, proxy: ScrollViewProxy, holds: Bool = false, glide: Animation? = nil
    ) {
        if let key = Self.foldKey(of: planID, in: layout), folded(layout).contains(key) {
            foldAnimation = nil
            NewHomeInput.animate(nil) {
                collapsedStored = NewCourseCollapsedTopics.expanding(key, in: collapsedStored)
            }
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                scroll(toPlan: planID, layout: layout, proxy: proxy, holds: holds, glide: glide)
            }
        } else {
            scroll(toPlan: planID, layout: layout, proxy: proxy, holds: holds, glide: glide)
        }
    }

    /// A plan's start goes whole under the head. The first plan of a topic brings its header with it.
    private func scroll(toPlan id: Int, layout: NewCoursePlansLayout, proxy: ScrollViewProxy, holds: Bool, glide: Animation?) {
        let (marker, line) = NewCoursePlanPositions.landing(on: id, in: layout)
        // A laid-out row is reached by its marker, which lands exactly; one not laid out yet only by its row.
        let isRow = Self.foldKey(of: id, in: layout).map { !folded(layout).contains($0) }
            ?? (layout.section(containing: id) != nil)
        aim(at: marker, line: line, isRow: isRow, plan: holds ? id : nil, proxy: proxy, glide: glide)
    }

    /// Scrolls so a marker sits `line` below the scroller's top edge. The head's band is part of the anchor:
    /// what comes before sits behind the head.
    private func aim(
        at marker: String, line: CGFloat, isRow: Bool, plan: Int? = nil, proxy: ScrollViewProxy, glide: Animation? = nil
    ) {
        bind(proxy)
        positions.jump(to: marker, line: line, isRow: isRow, plan: plan, glide: glide)
    }

    private func toggleFold(_ foldKey: String, marker: String?) {
        positions.endJump()
        // A header stuck under the head stays where it stands as its plans fold away under it, at once:
        // otherwise they fold away taking the header up out of sight with them.
        if let marker, let top = positions.headerTops[marker], top < NewCoursePlanPositions.landingLine - 0.5,
           !NewCourseCollapsedTopics.decode(collapsedStored).contains(foldKey) {
            foldAnimation = nil
            NewHomeInput.animate(nil) {
                positions.keepRoomBelow()
                collapsedStored = NewCourseCollapsedTopics.toggling(foldKey, in: collapsedStored)
            }
            positions.jump(to: marker, line: NewCoursePlanPositions.landingLine, isRow: true)
            return
        }
        // The stored value reaches the view after this transaction, so the list animates on it.
        foldAnimation = NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)
        collapsedStored = NewCourseCollapsedTopics.toggling(foldKey, in: collapsedStored)
    }

    private func list(_ layout: NewCoursePlansLayout, now: Date, proxy: ScrollViewProxy) -> some View {
        let _ = NewCourseRenders.track(positions)
        // Every plan is built at once (owner, 7 Dec 2026): the lazy list froze while scrolling, placing rows
        // from estimated heights over and over. Rows report where they sit in the content, which changes only
        // when the layout does; scrolling is one read of the stack's top, so a scroll frame costs no row work.
        // Make the stack the scroll view's direct content, and carry the top inset as a row, so scrollTo
        // uses the same coordinates as the rows.
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: NewCourseHead.band)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.scrollSpace)).minY } action: { top in
                    positions.scrolled(to: -top)
                }
            ForEach(rows(layout)) { row in
                Group {
                    switch row {
                    case .empty:
                        emptyState(state: state)
                    case .pinned:
                        pinnedGroup(layout, now: now, proxy: proxy)
                    case .belowPinned:
                        // Where the rows below the pinned group start: it moves only as the group comes and goes.
                        Color.clear.frame(height: 0)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: {
                                positions.pinnedGroupEnds(at: $0)
                            }
                    case .heading(_, let title, let range, let past, let topSpace, let fold, let marker):
                        heading(title, range: range, past: past, topSpace: topSpace, fold: fold, marker: marker)
                    case .now(_, let spaceAbove):
                        nowLine(spaceAbove: spaceAbove)
                    case .plan(let entry, let spaceAbove):
                        plan(entry, now: now, spaceAbove: spaceAbove)
                            .transition(.opacity)
                    }
                }
                .modifier(column)
                // A stuck topic header draws over the plans scrolling under it.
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
        case heading(id: String, title: String, range: String?, past: Bool, topSpace: CGFloat,
                     fold: (isOpen: Bool, foldKey: String)?, marker: String?)
        case now(id: String, spaceAbove: CGFloat)
        case plan(NewCoursePlanEntry, spaceAbove: CGFloat)

        var isHeading: Bool {
            if case .heading = self { true } else { false }
        }

        var id: String {
            switch self {
            case .empty: "empty"
            case .pinned: "pinned"
            case .belowPinned: "below-pinned"
            case .heading(let id, _, _, _, _, _, _): id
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
        if layout.isEmpty { rows.append(.empty) }
        if !layout.pinned.isEmpty { rows.append(.pinned) }
        rows.append(.belowPinned)
        if !layout.undated.isEmpty {
            // Undated folds as a topic does (owner, 8 Dec 2026).
            let key = NewCourseCollapsedTopics.undatedKey
            let isFolded = !layout.isSearching && folded.contains(key)
            rows.append(.heading(id: "undated", title: String(localized: "Undated"), range: nil, past: false,
                                 topSpace: layout.pinned.isEmpty ? 0 : 38,
                                 fold: layout.isSearching ? nil : (isOpen: !isFolded, foldKey: key), marker: nil))
            if !isFolded { rows += layout.undated.map { .plan($0, spaceAbove: 20) } }
        }
        for section in layout.sections {
            let nowFirst = layout.now == .beforeSection(section.id)
            if nowFirst { rows.append(.now(id: "now", spaceAbove: 32)) }
            let isFolded = isFolded(section, in: folded)
            if let name = section.name {
                let marker = "section-\(section.id)"
                // After the now line a header gets the same clear space the line has above it.
                rows.append(.heading(id: NewCoursePlansTracker.rowID(marker), title: name, range: section.range, past: section.isPast,
                                     topSpace: nowFirst ? 32 : 38,
                                     fold: layout.isSearching ? nil : (isOpen: !isFolded, foldKey: section.foldKey),
                                     marker: marker))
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

    /// The space above a plan. Right under a topic header it is 20 pt to the plan's text, or to the raised
    /// card's edge, which reaches `cardBleed` past the text.
    private static func spaceAbove(
        _ entry: NewCoursePlanEntry, position: Int, in section: NewCoursePlansLayout.Section, cardBleed: CGFloat
    ) -> CGFloat {
        guard position == 0, section.name != nil else { return 34 }
        return entry.phase == .next ? 20 + cardBleed : 20
    }

    private func emptyState(state: CollectionState) -> some View {
        Group {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("No results for “\(query.trimmingCharacters(in: .whitespaces))”")
            } else if state.phase == .loading || state.lastSuccess == nil {
                ProgressView().controlSize(.small)
            } else {
                Text("No plans")
            }
        }
        .font(NewUITokens.font(.content))
        .foregroundStyle(tokens.muted)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 80)
    }

    // MARK: Pieces

    /// A heading. A topic's carries a leading chevron hung in the margin, so the title keeps the plans' edge,
    /// and folding it hides its plans but not its name or date span.
    @ViewBuilder
    private func heading(
        _ title: String, range: String?, past: Bool, topSpace: CGFloat, fold: (isOpen: Bool, foldKey: String)? = nil,
        marker: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: topSpace)
            if let marker { scrollMarker(marker) }
            NewCourseTopicHeading(tokens: tokens, title: title, range: range, past: past, fold: fold,
                                  toggle: { toggleFold($0, marker: marker) })
                .modifier(NewCourseStickyHeading(marker: marker, positions: positions, canvas: tokens.canvas, width: width))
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

    private func plan(_ entry: NewCoursePlanEntry, now: Date, spaceAbove: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            scrollMarker(NewCoursePlansTracker.planMarker(entry.id))
            NewCoursePlanBlock(
                entry: entry, course: course, thisYear: thisYear(now), timeZone: timeZone, locale: locale,
                showsSpine: showsSpine, bleed: NewCourseMetrics.cardBleed(for: width),
                isPinned: NewCoursePins.decode(pinnedStored).contains(entry.id), positions: positions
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

    /// The start of the current year, all a plan's dates read of the clock (a date in another year shows its
    /// year), so a plan does not redraw each minute.
    private func thisYear(_ now: Date) -> Date {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        return calendar.dateInterval(of: .year, for: now)?.start ?? now
    }

    private func firstPlanRow(_ layout: NewCoursePlansLayout) -> Int? {
        let folded = folded(layout)
        if let first = layout.undated.first, !folded.contains(NewCourseCollapsedTopics.undatedKey) { return first.id }
        return layout.sections.first { !isFolded($0, in: folded) && !$0.entries.isEmpty }?.entries.first?.id
    }

    private func pinnedGroup(_ layout: NewCoursePlansLayout, now: Date, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(String(localized: "Pinned"), range: nil, past: false, topSpace: 0)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(layout.pinned) { entry in
                    NewCoursePinnedRow(
                        entry: entry, courseId: course.courseId, thisYear: thisYear(now), timeZone: timeZone, locale: locale,
                        go: { jump(to: entry.id, layout: layout, proxy: proxy, glide: pointerGlide) },
                        unpin: { pinnedStored = NewCoursePins.toggling(entry.id, in: pinnedStored) },
                        rowID: "pinned-\(entry.id)", focusedRow: $focusedRow
                    )
                }
            }
            .padding(.horizontal, -10)
            .padding(.top, 14)
        }
    }
}

/// One plan: its title as written (the most prominent text), time and date, note and files. The next plan
/// is the one raised card; past plans step back; a pin button shows on hover or when pinned.
struct NewCoursePlanBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    /// Written on hover and read only by the pin, so the pointer passing over a plan redraws the pin alone.
    @StateObject private var hover = NewHoverHolder()

    let entry: NewCoursePlanEntry
    let course: Course
    /// The start of the current year: a date in another year shows its year.
    let thisYear: Date
    let timeZone: TimeZone
    let locale: Locale
    let showsSpine: Bool
    let bleed: CGFloat
    let isPinned: Bool
    /// The list the plan sits in, which makes its text selectable once the pointer reaches it.
    var positions: NewCoursePlanPositions?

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

    var body: some View {
        let _ = NewCourseRenders.note(.plan, item: String(entry.id))
        // Formatted once a drawing: it builds a calendar and its formatters.
        let time = NewCoursePlanTime(entry.plan, now: thisYear, timeZone: timeZone, locale: locale)
        let card = isNext
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(entry.displayTitle)
                    .font(.system(size: isNext ? 26 : 16, weight: entry.title.isEmpty || entry.isCancelled ? .medium : .semibold))
                    .foregroundStyle(titleInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(NewCourseSelectableOnceHovered(hover: hover.flag))
                    .accessibilityAddTraits(.isHeader)
                NewCoursePlanPin(
                    planID: entry.id, courseId: course.courseId, isPinned: isPinned,
                    hue: tokens.courseColors(for: course.courseId).hue, muted: tokens.muted, hover: hover.flag
                )
            }
            if !time.line.isEmpty {
                // The date sits in the margin at full width and inline everywhere else.
                Text(showsSpine ? (time.time ?? "") : time.line)
                    .font(NewUITokens.font(.secondary))
                    .monospacedDigit()
                    .foregroundStyle(isNext ? tokens.courseCardTime : mutedInk)
                    .padding(.top, 4)
                    .opacity(showsSpine && time.time == nil ? 0 : 1)
                    .frame(height: showsSpine && time.time == nil ? 0 : nil)
            }
            if !entry.note.isEmpty {
                Text(entry.note)
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(mutedInk)
                    .lineSpacing(3)
                    .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(NewCourseSelectableOnceHovered(hover: hover.flag))
                    .padding(.top, 8)
            }
            files
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(card ? bleed : 0)
        .background { if card { tokens.cardBackground(radius: 20, compact: true) } }
        .padding(card ? -bleed : 0)
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) { if showsSpine { spine(time) } }
        // The whole plan, gaps and empty width included, is the pin's hover area: hover over text alone dropped
        // in the gap between the title and the pin, which hid the pin before the pointer reached it (owner, 8 Dec 2026).
        .contentShape(Rectangle())
        .onHover { over in
            hover.flag.isOn = over
            if over { positions?.holdText(hover.flag) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("course.plan.\(entry.id)")
    }

    private func spine(_ time: NewCoursePlanTime) -> some View {
        Text(time.date ?? "")
            .font(NewUITokens.font(.content, isNext ? .medium : .regular))
            .monospacedDigit()
            .foregroundStyle(isNext ? tokens.text : mutedInk)
            .frame(width: NewCourseMetrics.spineWidth, alignment: .trailing)
            // On the title's first baseline, so the date and the title read as one line at either size.
            .offset(x: -(NewCourseMetrics.spineWidth + NewCourseMetrics.spineGap))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var files: some View {
        let rows = entry.elements
        if rows.isEmpty, entry.noteLink == nil {
            if entry.showsEmptyLine {
                Text("No materials posted.")
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(mutedInk)
                    .padding(.top, 10)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let link = entry.noteLink {
                    NewCourseFileRow(
                        file: NewCourseFile(
                            resource: Resource(elementId: 0, elementType: "WebLink", title: link.absoluteString
                                .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")),
                            web: link
                        ),
                        courseId: course.courseId, isPast: isPast
                    )
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { index, element in
                    NewCourseFileRow(
                        file: NewCourseFile(
                            resource: Resource(planElement: element, courseId: course.courseId), element: element
                        ),
                        courseId: course.courseId, plan: entry.plan, isPast: isPast
                    )
                }
            }
            .padding(.horizontal, -10)
            .padding(.top, 10)
        }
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
    let hover: NewHoverFlag

    func body(content: Content) -> some View {
        if hover.holdsText {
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

/// A plan's pin button: shown on hover of its plan, and always on a pinned plan. It writes the course's pins
/// through the same app storage the list reads them from, so the pinned group and the pin agree.
private struct NewCoursePlanPin: View {
    let planID: Int
    let isPinned: Bool
    let hue: Color
    let muted: Color
    let hover: NewHoverFlag
    @AppStorage private var pinned: String
    @Environment(\.colorScheme) private var scheme
    @State private var overPin = false
    @FocusState private var focused: Bool

    init(planID: Int, courseId: Int, isPinned: Bool, hue: Color, muted: Color, hover: NewHoverFlag) {
        self.planID = planID
        self.isPinned = isPinned
        self.hue = hue
        self.muted = muted
        self.hover = hover
        _pinned = AppStorage(wrappedValue: "", NewCoursePins.key(courseId: courseId))
    }

    var body: some View {
        let _ = NewCourseRenders.note(.pin, item: String(planID))
        let tokens = NewUITokens(scheme: scheme)
        Button { pinned = NewCoursePins.toggling(planID, in: pinned) } label: {
            Image(systemName: isPinned ? Symbol.planPinned : Symbol.planPin)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 15))
                .foregroundStyle(isPinned ? hue : muted)
                .frame(width: 24, height: 24)
                .background { Circle().fill(focused ? tokens.focus : overPin ? tokens.hover : .clear) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focused)
        .highlightOnHover { overPin = $0 }
        // Shown while the pointer is anywhere on its plan, and while it has keyboard focus.
        .opacity(isPinned || hover.isOn || focused ? 1 : 0)
        .accessibilityLabel(isPinned ? "Unpin" : "Pin")
        .help(isPinned ? "Unpin" : "Pin")
        .accessibilityIdentifier("course.pin.\(planID)")
    }
}

/// A pinned plan in the pinned group: a pin, its title on one line and its date. It jumps to the plan.
private struct NewCoursePinnedRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    let entry: NewCoursePlanEntry
    let courseId: Int
    /// The start of the current year: a date in another year shows its year.
    let thisYear: Date
    let timeZone: TimeZone
    let locale: Locale
    let go: () -> Void
    let unpin: () -> Void
    let rowID: String
    let focusedRow: FocusState<String?>.Binding

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    var body: some View {
        let date = NewCoursePlanTime(entry.plan, now: thisYear, timeZone: timeZone, locale: locale).date
        NewHomeButton(radius: 8, itemFocus: (focusedRow, rowID), action: go) {
            HStack(spacing: 10) {
                Image(systemName: Symbol.planPinned)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 14))
                    .foregroundStyle(tokens.courseColors(for: courseId).hue)
                    .frame(width: 18, height: 20)
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.oneLineTitle)
                        .font(NewUITokens.font(.content))
                        .foregroundStyle(tokens.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let date {
                        Text(date).font(NewUITokens.font(.secondary)).monospacedDigit().foregroundStyle(tokens.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .padding(.trailing, 36)
            .padding(.vertical, 4)
            .frame(minHeight: 28)
        }
        .overlay(alignment: .trailing) {
            NewHomeButton(radius: 6, action: unpin) {
                Image(systemName: Symbol.unpin)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .frame(width: 24, height: 24)
            }
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .padding(.trailing, 4)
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

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: showsSpine ? NewCourseMetrics.planColumn : .infinity, alignment: .leading)
            .padding(.leading, showsSpine ? 0 : NewCourseMetrics.plansLeading(for: width))
            .padding(.trailing, showsSpine ? 0 : NewCourseMetrics.plansTrailing(for: width))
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
    var identifierPrefix = "course.topic."

    /// Guides, left to right: the chevron's column hangs in the margin, 24 pt wide, so its centre sits 12 pt
    /// left of the text edge (the plans' edge, the title's first letter); the raised card's edge is 18 pt left
    /// of it. Vertically the chevron's centre sits on the title's cap-height centre, not on its line box.
    nonisolated static let chevronWidth: CGFloat = 24
    /// Half the cap height of the 20 pt title: how far above the baseline the chevron's centre sits.
    nonisolated private static let capCentre: CGFloat = NSFont.systemFont(ofSize: 20, weight: .semibold).capHeight / 2

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            // One line, so a header that sticks under the head never grows over the plans below it; the whole
            // name is in its tooltip.
            Text(verbatim: title)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(past ? tokens.coursePastTopic : tokens.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(title)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            if let range {
                Text(range)
                    .font(NewUITokens.font(.secondary))
                    .monospacedDigit()
                    .foregroundStyle(past ? tokens.coursePastMuted : tokens.muted)
                    .lineLimit(1)
            }
        }
    }

    var body: some View {
        if let fold {
            // The hover fill reaches a little past the chevron and the date span, so it never touches the text.
            NewHomeButton(radius: 8, chromeInset: -4, action: { toggle(fold.foldKey) }) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Image(systemName: Symbol.disclosure)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.muted)
                        .rotationEffect(.degrees(fold.isOpen ? 90 : 0))
                        .frame(width: Self.chevronWidth, height: 20)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capCentre }
                        .accessibilityHidden(true)
                    label
                }
                .padding(.trailing, 6)
                .contentShape(Rectangle())
            }
            .padding(.leading, -Self.chevronWidth)
            .accessibilityLabel(title)
            .accessibilityValue(fold.isOpen ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier(identifierPrefix + fold.foldKey)
        } else {
            label
        }
    }
}

/// A topic header sticks right under the head while its plans scroll beneath it, and the next topic's header
/// pushes it up (owner, 9 Dec 2026, replacing the topic title rolling into the head). The header stays the
/// one view it is in the list, slid down by a visual effect read from its own place, so scrolling redraws
/// nothing and there is never a second copy to swap, fade or flicker. While it is slid down it lays canvas
/// behind itself, the full width of the pane, so the plans passing under it do not show through. Headers that
/// do not stick (Pinned, Undated) pass through unchanged.
struct NewCourseStickyHeading: ViewModifier {
    let marker: String?
    let positions: NewCoursePlanPositions
    let canvas: Color
    let width: CGFloat

    /// How far the header slides down when its title's top sits `top` below the scroller's top edge: to the
    /// landing line and no further than `room`, the space its topic leaves before what follows it.
    /// How far below the scroller's top edge a stuck header's canvas reaches: a plan that lands below its
    /// topic's stuck header starts below this.
    nonisolated static let canvasFoot = NewCoursePlanPositions.landingLine + NewCourseMetrics.topicHeaderHeight + canvasBelow
    nonisolated private static let canvasBelow: CGFloat = 10

    nonisolated static func offset(top: CGFloat, room: CGFloat?) -> CGFloat {
        let stuck = max(NewCoursePlanPositions.landingLine - top, 0)
        return room.map { min(stuck, $0) } ?? stuck
    }

    func body(content: Content) -> some View {
        if let marker {
            let room = positions.rooms[marker]
            content
                // Canvas from the head's band down to a little under the header, across the pane. At rest it
                // covers only the clear space around the header, so it shows nothing until the header sticks.
                .background {
                    canvas
                        .padding(.horizontal, -width)
                        .padding(.top, -NewCourseHead.fade)
                        .padding(.bottom, -Self.canvasBelow)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .visualEffect { content, proxy in
                    content.offset(y: Self.offset(top: proxy.frame(in: .named(NewCoursePlansList.scrollSpace)).minY, room: room))
                }
        } else {
            content
        }
    }
}

/// The canvas a landing or a jump lays over the head's band, down to the plan it put there, so nothing of the
/// row above shows through the head at rest (owner, 8 Dec 2026). The head's controls still float on it.
struct NewCoursePlansCover: View {
    let positions: NewCoursePlanPositions
    let tokens: NewUITokens

    var body: some View {
        if let cover = positions.cover {
            tokens.canvas
                .frame(height: cover.height)
                .opacity(cover.opacity)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
