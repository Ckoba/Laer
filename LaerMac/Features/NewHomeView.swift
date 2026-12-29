import AppKit
import Foundation
import LaerCore
import SwiftUI

struct NewHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var weekNavigation = NewHomeScheduleNavigation()
    @State private var selection: ScheduleBlock?
    @State private var scheduleTop: CGFloat?
    /// The day the narrow column lists; nil follows the lecture shown, or today.
    @State private var companionDay: Date?
    @State private var hasLoaded = false
    @State private var showsAllSets = false
    @State private var scrollKeeper = NewHomeScrollKeeper()
    /// The active courses when all of them had last been read. One starred since does not count until it is read too, so
    /// Home keeps what it shows meanwhile.
    @State private var readCourses: Set<Int> = []
    /// What the student had opened when Home came up. Opening a file leaves the desk alone, so the row clicked stays
    /// under the pointer and the next one is where it was; closing the reader brings it up to date.
    @State private var studied: (opens: [RecentFile], positions: [String: StudyLog.Position])?
    @State private var deskMemo = Memo<StudyDesk.Source, StudyDesk>()
    /// The courses whose saved Resources have been read, so the desk comes up whole and doesn't grow a moment later.
    @State private var restored: Set<Int> = []

    let activity: NewHomeActivity
    let showUpdates: () -> Void
    var fixedNow: Date?

    /// Space above Home's columns. The 30 pt the lecture card gave up (440 to 410) went
    /// back here and into the gap below, so a whole teaching day still fits the schedule on a 13-inch
    /// MacBook Air in full screen (owner, December 2026).
    static let verticalInset: CGFloat = 22
    /// Space under Home's columns. Smaller than the top inset so the schedule can sit lower under the
    /// card while a whole teaching day still fits; a small gap stays above the window's bottom edge
    /// (owner, December 2026).
    static let bottomInset: CGFloat = 12
    /// Space between the lecture card and the schedule's weekday row. Matches the side inset so the
    /// schedule header has breathing room while a whole 08–18 day still fits without scrolling.
    static let cardScheduleGap: CGFloat = 24

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let now = fixedNow ?? context.date
            let upcoming = model.account?.content.upcomingLectures(limit: 1, now: now).first
            // A plan weeks away does not pull the schedule there: Home then opens on the days at hand.
            let nearPlan = upcoming?.start.flatMap { $0 <= now.addingTimeInterval(Self.longestTeachingWeek) ? $0 : nil }
            let thisWeek = WeekSchedule.defaultWeek(now: now, calendar: calendar)
            let planWeek = nearPlan.map { ScheduleWeek.start(of: max($0, now), calendar: calendar) } ?? thisWeek
            // The next plan is in a later week, but a lecture without a plan may come first.
            let earlierRequest = planWeek > thisWeek
                ? ScheduleWeeks.Request(weekContaining: thisWeek, model: model, calendar: calendar) : nil
            let earlierWeek = earlierRequest.map { model.scheduleWeeks.week($0, on: .homeLookAhead) }
            let defaultWeek = earlierWeek.map { mayHoldNextLecture($0, now: now) } == true ? thisWeek : planWeek
            let defaultRequest = ScheduleWeeks.Request(weekContaining: defaultWeek, model: model, calendar: calendar)
            let displayedWeek = weekNavigation.displayedWeek ?? defaultWeek
            let browseRequest = displayedWeek == defaultWeek ? nil
                : ScheduleWeeks.Request(weekContaining: displayedWeek, model: model, calendar: calendar)
            let lectureWeek = model.scheduleWeeks.week(defaultRequest, on: .home)
            let week = browseRequest.map { model.scheduleWeeks.week($0, on: .homeBrowse) } ?? lectureWeek
            // With no plan coming and nothing left in the week Home opens on (a Friday evening), the card looks
            // into the following week rather than standing empty until the schedule advances.
            // With the next plan in a later week, the other week to read is this one.
            let lookAheadRequest = earlierRequest ?? Self.lookAheadWeek(
                from: defaultWeek, hasUpcomingPlan: nearPlan != nil, weekLoaded: lectureWeek.hasResult,
                hasLectureLeft: Self.nextLectureBlock(in: lectureWeek.days, now: now, isCourse: isCourseBlock) != nil,
                calendar: calendar
            ).map { ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: calendar) }
            let lookAhead = lookAheadRequest.map { model.scheduleWeeks.week($0, on: .homeLookAhead) }
            let shownWeeks: ShownWeeks = [
                (defaultRequest, .home), (browseRequest, .homeBrowse), (lookAheadRequest, .homeLookAhead),
            ]
            let lecture = featuredLecture(in: lectureWeek, lookAhead: lookAhead?.days, upcoming: upcoming, now: now)
            let weekFailed = [lectureWeek, lookAhead].compactMap { $0 }.contains { week in
                if case .failed = week.state.phase { true } else { false }
            }
            // A plan weeks away says teaching is over even where the calendar cannot be read.
            let weekIsRead = lectureWeek.hasResult && lookAhead?.hasResult != false || lecture != nil && weekFailed
            // A chosen entry shows whatever its day.
            let teachingIsNear = lecture.map { lecture in
                selection != nil || lecture.start.map { $0 <= now.addingTimeInterval(Self.longestTeachingWeek) } ?? true
            } ?? false
            // No plan is coming, but the calendar may still hold a lecture: the column waits for it, and for the saved
            // files, rather than drawing a page that jumps away a moment later.
            let noneComing = !teachingIsNear && model.account?.content.upcomingPlansState(knowing: readCourses).lastSuccess != nil
            // The files first: SwiftUI redraws for a state only if it was read, and the week may come after them.
            let isSettled = (filesAreRestored || (model.account?.courses.active ?? []).contains { readCourses.contains($0.courseId) }) && weekIsRead
            let isWaiting = noneComing && !isSettled && !weekFailed
            // With no teaching ahead, one course's material takes the place of the lecture and the week.
            let desk = noneComing && isSettled ? desk(upcoming: upcoming, now: now) : nil
            // Then a week holding only rooms still booked is an empty week, and an empty week is no page. It is judged
            // by the week Home opens on, so stepping from a week that does hold something never takes the arrows from
            // under the pointer.
            let shownWeek = desk == nil ? week : model.account?.content.withoutLeftovers(week, now: now) ?? week
            let showsWeek = desk == nil || browseRequest != nil || weekFailed || !shownWeek.days.allSatisfy(\.blocks.isEmpty)
            let scale = NewHomeScheduleScale(
                days: desk != nil ? shownWeek.days : lectureWeek.hasResult ? lectureWeek.days : week.days,
                calendar: calendar)
            GeometryReader { geometry in
                let insets = NewUITokens.inset * 2
                let contentWidth = max(geometry.size.width - insets, 1)
                let listWidth = NewHomeNotificationLayout.columnWidth(contentWidth: contentWidth, readerOpen: model.reader.item != nil)
                let wide = listWidth != nil
                let leftWidth = contentWidth - (listWidth.map { $0 + NewHomeNotificationLayout.gap } ?? 0)
                let heights = columnHeights(for: shownWeek, in: geometry.size.height)
                let compact = listWidth == nil && NewHomeCompanion.isCompact(width: leftWidth)
                let retry: () -> Void = {
                    Task {
                        await model.scheduleWeeks.reload(browseRequest ?? defaultRequest, on: browseRequest == nil ? .home : .homeBrowse, using: model)
                        if let lookAheadRequest { await model.scheduleWeeks.reload(lookAheadRequest, on: .homeLookAhead, using: model) }
                    }
                }
                let columnHeight = geometry.size.height - Self.verticalInset - Self.bottomInset
                let sessionEnded = lecture == nil && !week.hasResult && week.state.lastSuccess == nil && model.sessionNotice != nil
                let companionSplit = NewHomeColumnHeights.split(
                    space: columnHeight - NewHomeCompanion.gap, scheduleNeed: NewHomeCompanion.agendaNeed)
                HStack(alignment: .top, spacing: NewHomeNotificationLayout.gap) {
                    if isWaiting && !sessionEnded {
                        Color.clear.frame(width: leftWidth)
                    } else if compact && sessionEnded {
                        // The session has ended and nothing is saved: the banner above is the one cue, and a date
                        // over blank rows would read as an empty day, so the column says what is missing instead.
                        NewHomeCompanionUnsaved().frame(width: leftWidth, height: columnHeight, alignment: .top)
                    } else {
                        // One ScrollView and one VStack for both widths, with the card first in it: narrowing the
                        // column swaps only what lies under the card, so an open Brief, the card's scroll position
                        // and its focus survive opening and closing the reader. The column scrolls only in the
                        // wide layout; the narrow one fits the window, and the card and the day list scroll alone.
                        ScrollViewReader { scroll in
                            ScrollView(compact && desk == nil ? [] : .vertical) {
                                VStack(alignment: .leading, spacing: compact ? NewHomeCompanion.gap : Self.cardScheduleGap) {
                                    if let desk {
                                        NewHomeDesk(content: desk, now: now, width: leftWidth, compact: compact, showsPosts: !wide,
                                                    showsAllSets: $showsAllSets)
                                    } else {
                                        NewHomeLectureCard(
                                            lecture: lecture, now: now, empty: (plansState, "No upcoming lectures"),
                                            height: compact ? companionSplit.card : heights.card, compact: compact
                                        )
                                        .frame(width: leftWidth)
                                    }
                                    if !showsWeek {
                                        EmptyView()
                                    } else if compact {
                                        companionAgenda(
                                            lecture, week: shownWeek, defaultWeek: defaultWeek, now: now,
                                            height: companionSplit.schedule, retry: retry
                                        )
                                    } else {
                                        // With no lecture the card is a placeholder of its own height: measure what is left.
                                        let remaining = scheduleTop.map { columnHeight - $0 } ?? 0
                                        schedule(shownWeek, scale: scale, lecture: lecture, defaultWeek: defaultWeek,
                                                 now: now, width: leftWidth,
                                                 availableHeight: lecture == nil ? remaining : heights.schedule,
                                                 retry: retry) { target in
                                            NewHomeInput.animate(nil) { scroll.scrollTo(target) }
                                        }
                                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("new-home-content")).minY } action: {
                                            scheduleTop = $0
                                        }
                                    }
                                }
                                .frame(width: leftWidth, height: compact && desk == nil ? columnHeight : nil, alignment: .top)
                                .coordinateSpace(name: "new-home-content")
                                .padding(.bottom, compact && desk == nil ? 0 : Self.bottomInset)
                                .background(NewHomeScrollProbe(keeper: scrollKeeper))
                            }
                            .scrollIndicators(.never)
                            .scrollClipDisabled()
                            .modifier(NewHomeDeskFade(isOn: desk != nil))
                        }
                        .frame(width: leftWidth, height: compact ? columnHeight : nil, alignment: .top)
                    }
                    if let listWidth {
                        NewHomeNotifications(activity: activity, now: now, inPopover: false, showUpdates: showUpdates)
                            .frame(width: listWidth)
                            .padding(.bottom, Self.bottomInset)
                    }
                }
                .padding(.top, Self.verticalInset)
                .padding(.horizontal, NewUITokens.inset)
                .onChange(of: sessionEnded && model.reader.item != nil, initial: true) { _, empty in
                    model.homeColumnIsEmpty = empty
                }
                .onChange(of: wide, initial: true) { _, isWide in
                    activity.isWide = isWide
                    if isWide { activity.popoverIsOpen = false }
                }
            }
            .environment(\.newHomeKeyboardFillSuppressed, activity.searchFieldIsEditing)
            .onChange(of: calendar.startOfDay(for: now)) { before, today in
                // Today is no stored date: the week and the day that were today's move on with it.
                if weekNavigation.displayedWeek == ScheduleWeek.start(of: before, calendar: calendar) {
                    weekNavigation.displayedWeek = ScheduleWeek.start(of: today, calendar: calendar)
                }
                if companionDay == before { companionDay = today }
            }
            .task(id: defaultRequest) { await loadSchedule(defaultRequest, on: .home, of: shownWeeks) }
            .task(id: browseRequest) {
                if let browseRequest { await loadSchedule(browseRequest, on: .homeBrowse, of: shownWeeks) }
            }
            .task(id: lookAheadRequest) {
                if let lookAheadRequest { await loadSchedule(lookAheadRequest, on: .homeLookAhead, of: shownWeeks) }
            }
            // Left open overnight, it still showed yesterday's room and time.
            .onChange(of: model.staleChecks) { Task { await readAgainWhatIsOld(shownWeeks) } }
            .refreshAction {
                weekNavigation.displayedWeek = nil
                companionDay = nil
                selection = nil
                async let notifications: Void = activity.load(using: model, refreshing: true)
                await model.account?.content.loadActivePlans()
                await model.scheduleWeeks.reload(defaultRequest, on: .home, using: model)
                if let lookAheadRequest { await model.scheduleWeeks.reload(lookAheadRequest, on: .homeLookAhead, using: model) }
                await notifications
            }
        }
        .background(tokens.canvas)
        .foregroundStyle(tokens.text)
        .tint(tokens.text)
        .navigationTitle("Home")
        .accessibilityIdentifier("home.redesigned")
        .onAppear {
            studied = studyNow
            let place = model.navigation.takeReturningHome()
            showsAllSets = place?.showsAllSets ?? false
            model.navigation.homeOnScreen = place ?? NewHomePlace()
            scrollKeeper.scrolled = { [weak navigation = model.navigation] in navigation?.homeOnScreen?.scrolled = $0 }
            scrollKeeper.returnTo(place?.scrolled ?? 0)
        }
        .onChange(of: showsAllSets) { _, shows in model.navigation.homeOnScreen?.showsAllSets = shows }
        .onChange(of: allAreRead ? (model.account?.courses.active ?? []).map(\.courseId) : nil, initial: true) { _, courses in
            if let courses { readCourses = Set(courses.prefix(CourseContent.activePlanLoadLimit)) }
        }
        .onChange(of: model.account?.key) { studied = studyNow }
        .onChange(of: model.reader.item == nil) { _, closed in
            if closed { studied = studyNow }
        }
        .task(id: (model.account?.courses.active ?? []).map(\.courseId)) {
            await model.account?.content.loadActivePlans()
            hasLoaded = true
        }
        .task(id: (model.account?.courses.active ?? []).map(\.courseId)) {
            var read = restored
            for course in (model.account?.courses.active ?? []) where !read.contains(course.courseId) {
                await model.account?.content.restoreFolder(courseId: course.courseId, folderId: nil)
                guard !Task.isCancelled else { return }
                read.insert(course.courseId)
            }
            restored = read
        }
        .task(id: selection?.event.eventId) {
            if let selection, let courseId = ScheduledEventText(event: selection.event, courses: model.account?.courses.all ?? []).courseId {
                await model.account?.content.loadPlans(courseId: courseId)
            }
        }
    }

    private func showToday(now: Date) {
        PeriodSlide.change(.schedule, reduceMotion: reduceMotion) {
            weekNavigation.showToday(now: now, calendar: calendar)
            // The narrow column lists today too, as the week grid scrolls to it.
            companionDay = calendar.startOfDay(for: now)
        }
    }

    /// Chooses a lecture from the grid or the day list. The narrow column's day follows it, so narrowing
    /// again lists the chosen lecture's day, not a day last browsed with the arrows.
    private func choose(_ block: ScheduleBlock) {
        PeriodSlide.change(.lecture, reduceMotion: reduceMotion) {
            selection = block
            companionDay = calendar.startOfDay(for: block.start)
        }
    }

    private func moveWeek(_ offset: Int, from week: ScheduleWeek, defaultWeek: Date) {
        PeriodSlide.change(.schedule, reduceMotion: reduceMotion) {
            let target = calendar.date(byAdding: .weekOfYear, value: offset, to: week.start)
            weekNavigation.displayedWeek = target == defaultWeek ? nil : target
        }
    }

    private func schedule(
        _ week: ScheduleWeek, scale: NewHomeScheduleScale, lecture: NewHomeLecture?, defaultWeek: Date,
        now: Date, width: CGFloat, availableHeight: CGFloat, retry: @escaping () -> Void,
        revealInHome: @escaping (NewHomeSchedule.RevealTarget) -> Void
    ) -> some View {
        let blocks = week.days.flatMap(\.blocks)
        let focusedEvent = if let selection {
            blocks.first { $0.id == selection.id }
        } else {
            blocks.first { $0.event.eventId == lecture?.event?.eventId }
        }
        return NewHomeSchedule(
            week: week, scale: scale,
            now: now, selected: focusedEvent, width: width, availableHeight: availableHeight,
            todayScroll: weekNavigation.todayScroll, select: choose, revealInHome: revealInHome,
            weekControls: .init(
                previous: { moveWeek(-1, from: week, defaultWeek: defaultWeek) },
                today: { showToday(now: now) },
                next: { moveWeek(1, from: week, defaultWeek: defaultWeek) }
            ),
            retry: retry
        )
    }

    /// The card's and the schedule's height in a Home area `total` tall. The two share the space
    /// the window takes away, so a shorter window shrinks both (owner, 8 Dec 2026).
    private func columnHeights(for week: ScheduleWeek, in total: CGFloat)
        -> NewHomeColumnHeights.Split {
        let days = week.visibleDays(on: .home, calendar: calendar)
        let timed = days.flatMap(\.blocks).contains { !$0.isAllDay }
        let allDayRows = days.map { $0.blocks.count(where: \.isAllDay) }.max() ?? 0
        let need = timed ? NewHomeScheduleLayout.fullDayHeight(allDayRows: allDayRows) : 0
        let space = total - Self.verticalInset - Self.bottomInset - Self.cardScheduleGap
        return NewHomeColumnHeights.split(space: space, scheduleNeed: need)
    }

    private var plansState: CollectionState { HomeContent.displayState(model.account?.content.upcomingPlansState ?? CollectionState(), hasLoaded: hasLoaded) }

    /// A gap this long before the next lecture is no week of teaching: the exams, with one question session in them,
    /// or the holiday between two terms. A reading week is shorter.
    private static let longestTeachingWeek: TimeInterval = 10 * 86_400

    /// One course's material, for when it is known that no teaching is near. A course whose lectures have all yet to
    /// come has nothing to look back on.
    private func desk(upcoming: UpcomingLecture?, now: Date) -> NewHomeDesk.Content? {
        let (opens, positions) = studied ?? studyNow
        let exams = (model.account?.study.examDays ?? [:]).compactMapValues { $0.date(in: calendar) }
        let today = calendar.startOfDay(for: now)
        let courses = StudyDesk.ordered(model.account?.courses.active ?? [], exams: exams, today: today)
        let picked = model.account?.study.coursePick.flatMap { pick in
            // Reading in another course since then says more than an earlier choice, and so does the course's exam.
            let isOver = exams[pick.courseId].map { $0 < today && pick.at < today } ?? false
            let isGone = !courses.contains { $0.courseId == pick.courseId }
            return isGone || isOver || opens.contains { $0.openedAt > pick.at && $0.resource.courseId != pick.courseId } ? nil : pick.courseId
        }
        let plans = Dictionary(courses.map { ($0.courseId, model.account?.content.localPlans(courseId: $0.courseId) ?? []) }) { first, _ in first }
        let filled = courses.filter { course in
            plans[course.courseId]?.contains { plan in
                !plan.deskFiles.isEmpty && (plan.heldAt.map { $0 <= now } ?? true)
            } == true || topLevel(of: course)?.isEmpty == false
        }
        let chosen = picked ?? StudyDesk.likelyCourse(filled, opens: opens, exams: exams, plans: plans, now: now, calendar: calendar)
        guard !filled.isEmpty, let course = courses.first(where: { $0.courseId == chosen }) else { return nil }
        let source = StudyDesk.Source(
            courseId: course.courseId, plans: plans[course.courseId] ?? [], loose: topLevel(of: course) ?? [],
            opens: opens, openedBefore: model.account?.study.openedMaterialOrder ?? [], positions: positions, upcoming: upcoming,
            hour: Int(now.timeIntervalSince1970 / 3600)
        )
        let desk = deskMemo.value(for: source) { .make(source, now: now, calendar: calendar) }
        return .init(courses: courses, course: course, desk: desk, exams: exams, positions: positions, opens: opens)
    }

    /// Coming back to Home, what is in memory needs no second look at the disk.
    private var filesAreRestored: Bool {
        (model.account?.courses.active ?? []).allSatisfy {
            restored.contains($0.courseId) || topLevel(of: $0) != nil
        }
    }

    private var allAreRead: Bool { model.account?.content.upcomingPlansState.lastSuccess != nil && filesAreRestored }

    /// What lies at the top of a course's Resources; nil before it has been read.
    private func topLevel(of course: Course) -> [Resource]? {
        model.account?.content.resources[AppModel.folderKey(courseId: course.courseId, folderId: nil)]
    }

    private var studyNow: (opens: [RecentFile], positions: [String: StudyLog.Position]) {
        (model.account?.study.opens ?? [], model.account?.study.log.positions ?? [:])
    }

    /// The day list under the lecture card in Home's column beside the reader at half screen. The card's files stay
    /// one click from the reader, and the list keeps the week reachable by day. The list is always a day of the
    /// week Home displays, and the card keeps one height for every day.
    private func companionAgenda(
        _ lecture: NewHomeLecture?, week: ScheduleWeek, defaultWeek: Date, now: Date, height: CGFloat,
        retry: @escaping () -> Void
    ) -> some View {
        let shown = NewHomeCompanion.shownDay(
            preferred: companionDay ?? lecture?.start ?? now, weekStart: week.start, now: now, calendar: calendar)
        let day = week.days.first { calendar.isDate($0.date, inSameDayAs: shown) }
        let blocks = (day?.blocks ?? []).sorted { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) }
        let selectedID = selection?.id ?? blocks.first { $0.event.eventId == lecture?.event?.eventId }?.id
        /// Exactly one calendar day: a weekend day in a week not loaded yet is never passed over as if empty.
        func move(by step: Int) {
            let target = calendar.date(byAdding: .day, value: step, to: shown) ?? shown
            PeriodSlide.change(.schedule, reduceMotion: reduceMotion) {
                companionDay = target
                let targetWeek = ScheduleWeek.start(of: target, calendar: calendar)
                weekNavigation.displayedWeek = targetWeek == defaultWeek ? nil : targetWeek
            }
        }
        return NewHomeCompanionAgenda(
            day: shown, blocks: blocks, state: week.state, hasResult: week.hasResult,
            showsControls: week.hasResult || lecture != nil || model.sessionNotice == nil,
            isToday: calendar.isDate(shown, inSameDayAs: now), selectedID: selectedID, now: now,
            select: choose,
            controls: .init(
                previous: { move(by: -1) },
                today: { showToday(now: now) },
                next: { move(by: 1) }
            ),
            retry: retry
        )
        .frame(height: height, alignment: .top)
    }

    private typealias ShownWeeks = [(request: ScheduleWeeks.Request?, surface: ScheduleWeeks.Surface)]

    private func loadSchedule(
        _ request: ScheduleWeeks.Request, on surface: ScheduleWeeks.Surface, of shown: ShownWeeks
    ) async {
        await model.scheduleWeeks.load(request, on: surface, beside: shown, using: model)
    }

    private func readAgainWhatIsOld(_ shown: ShownWeeks) async {
        // Every course's plans are a read of their own, so once an hour, as in Plans.
        if let account = model.account {
            let isDue = account.courses.active.prefix(CourseContent.activePlanLoadLimit).contains { course in
                SnapshotFreshness.isDue(lastSuccess: account.content.plansState[course.courseId]?.lastSuccess, after: 3600)
            }
            if isDue { await account.content.loadActivePlans() }
        }
        for (request, surface) in shown {
            guard let request, SnapshotFreshness.isDue(lastSuccess: model.scheduleWeeks.week(request, on: surface).state.lastSuccess)
            else { continue }
            await model.scheduleWeeks.reload(request, on: surface, using: model)
        }
    }

    /// The week after `week` when the lecture card has nothing to show from it: no plan is coming in any
    /// course and the loaded week has no course lecture left. Nil otherwise, so nothing extra is read.
    static func lookAheadWeek(
        from week: Date, hasUpcomingPlan: Bool, weekLoaded: Bool, hasLectureLeft: Bool, calendar: Calendar
    ) -> Date? {
        guard !hasUpcomingPlan, weekLoaded, !hasLectureLeft else { return nil }
        return calendar.date(byAdding: .weekOfYear, value: 1, to: week)
    }

    /// The first timed course block still to end, soonest first.
    static func nextLectureBlock(in days: [ScheduleDay], now: Date, isCourse: (ScheduleBlock) -> Bool) -> ScheduleBlock? {
        ScheduleWeek.upcomingBlocks(in: days, now: now).first(where: isCourse)
    }

    /// Whether a lecture is left in `week`. One not read yet may have one; one that can't be read says nothing.
    private func mayHoldNextLecture(_ week: ScheduleWeek, now: Date) -> Bool {
        if week.hasResult { return Self.nextLectureBlock(in: week.days, now: now, isCourse: isCourseBlock) != nil }
        if case .failed = week.state.phase { return false }
        return true
    }

    /// A course's own entry, leaving out a room that is only still booked after teaching ended.
    private func isCourseBlock(_ block: ScheduleBlock) -> Bool {
        guard let courseId = ScheduledEventText(event: block.event, courses: model.account?.courses.all ?? []).courseId else { return false }
        return model.account?.content.isPlainBooking(block.event, courseId: courseId) != true
    }

    private func featuredLecture(
        in week: ScheduleWeek, lookAhead: [ScheduleDay]?, upcoming: UpcomingLecture?, now: Date
    ) -> NewHomeLecture? {
        let blocks = week.days.flatMap(\.blocks)
        let next = Self.nextLectureBlock(in: week.days, now: now, isCourse: isCourseBlock)
            ?? lookAhead.flatMap { Self.nextLectureBlock(in: $0, now: now, isCourse: isCourseBlock) }
        if let selection {
            let chosen = lecture(for: blocks.first(where: { $0.id == selection.id }) ?? selection)
            // With no course ahead, an entry with no plan has nothing to show over the lecture last read.
            if chosen.plan != nil || upcoming != nil || next != nil { return chosen }
        }
        if let upcoming {
            let matching = blocks.filter { $0.end > now && !$0.isAllDay }.first { block in
                let text = ScheduledEventText(event: block.event, courses: model.account?.courses.all ?? [])
                return text.courseId == upcoming.course.courseId
                    && model.account?.content.plan(for: block.event, courseId: text.courseId)?.planId == upcoming.plan.planId
            }
            if let matching { return lecture(for: matching) }
            if let next, next.start < (upcoming.start ?? .distantFuture) { return lecture(for: next) }
            return NewHomeLecture(courseTitle: upcoming.course.shortTitle, courseId: upcoming.course.id,
                                  plan: upcoming.plan, event: nil, room: nil)
        }
        return next.map(lecture(for:))
    }

    private func lecture(for block: ScheduleBlock) -> NewHomeLecture {
        let event = block.event
        let text = ScheduledEventText(event: event, courses: model.account?.courses.all ?? [])
        return NewHomeLecture(courseTitle: text.heading, courseId: text.courseId,
                              plan: model.account?.content.plan(for: event, courseId: text.courseId), event: event, room: text.room)
    }
}

/// How Home's left column divides its height between the lecture card and the schedule.
enum NewHomeColumnHeights {
    /// Least height the card keeps: title, course line and about two files stay visible. Below it only the
    /// schedule shrinks, and it scrolls.
    static let cardMinimum: CGFloat = 240

    struct Split: Equatable {
        let card: CGFloat
        let schedule: CGFloat
    }

    /// The card keeps its full height while the card and a whole 08–18 day fit in `space`. Below that the
    /// two give up the shortfall in equal measure, the card never past `cardMinimum`. A card never
    /// resizes for its content, only for the window.
    static func split(space: CGFloat, scheduleNeed: CGFloat) -> Split {
        let full = NewUITokens.lectureHeight
        let shortfall = max(0, full + scheduleNeed - space)
        let card = min(full, max(cardMinimum, full - shortfall / 2))
        return Split(card: card, schedule: max(0, space - card))
    }
}

enum NewHomeNotificationLayout {
    static let gap: CGFloat = 28

    static func columnWidth(contentWidth: CGFloat, readerOpen: Bool) -> CGFloat? {
        let available = contentWidth - gap - 600
        guard !readerOpen, available >= 288 else { return nil }
        return min(328, available)
    }
}

extension AppModel {
    func hasNewHomeMaterial(in plan: PlanPreview?, courseId: Int?) -> Bool {
        newHomeMaterialCount(in: plan, courseId: courseId) > 0
    }

    /// The plan's files not opened on this Mac yet.
    func newHomeMaterialCount(in plan: PlanPreview?, courseId: Int?) -> Int {
        plan?.elements?.count { element in
            guard element.id > 0, element.isResource != false else { return false }
            let resource = navigation.resource(for: element, courseId: courseId)
            let file = FileOpen.Classification(resource)
            return file.opensAsFile && (element.isResource == true || file.showsFileActions)
                && account?.files.states[resource.id] != .websiteOnly && account?.study.openedMaterial.contains(resource.id) != true
        } ?? 0
    }
}

extension AppModel {
    /// Something lies over the page, so its bare keys have nothing to move that can be seen.
    var pageIsCovered: Bool {
        navigation.isPaletteOpen || reader.isFull || reader.isFocused || onboarding.shown?.isModal == true || showsSignInCompletion
    }
}

struct NewHomeTodayShortcut: NSViewRepresentable {
    var isCovered: () -> Bool = { false }
    let action: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.action = action
        view.isCovered = isCovered
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        var action: () -> Void = {}
        var isCovered: () -> Bool = { false }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      event.charactersIgnoringModifiers?.lowercased() == "t",
                      !self.isCovered(),
                      !self.isEditingText(in: window) else { return event }
                self.action()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func isEditingText(in window: NSWindow) -> Bool {
            switch window.firstResponder {
            case let editor as NSText: editor.isEditable
            case let field as NSTextField: field.isEditable
            case is any NSTextInputClient: true
            default: false
            }
        }
    }
}

/// Notes how far Home is scrolled, and after Back returns there once the page has grown long enough again: it is
/// drawn before its files are read. A scroll by the student ends the wait.
@MainActor
final class NewHomeScrollKeeper {
    var scrolled: (CGFloat) -> Void = { _ in }
    private var target: CGFloat?
    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []

    func returnTo(_ offset: CGFloat) {
        target = offset > 0 ? offset : nil
        update()
    }

    func attach(to scrollView: NSScrollView?) {
        guard scrollView !== self.scrollView else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        self.scrollView = scrollView
        guard let scrollView, let document = scrollView.documentView else { return }
        scrollView.contentView.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        observe(NSView.boundsDidChangeNotification, scrollView.contentView) { $0.update() }
        observe(NSView.frameDidChangeNotification, document) { $0.update() }
        observe(NSScrollView.willStartLiveScrollNotification, scrollView) { $0.target = nil }
        update()
    }

    private func observe(_ name: Notification.Name, _ object: AnyObject, _ act: @escaping @MainActor (NewHomeScrollKeeper) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self.map(act) }
        })
    }

    private func update() {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        guard let target else { return scrolled(max(0, clip.bounds.minY)) }
        guard document.frame.height - clip.bounds.height >= target - 1 else { return }
        self.target = nil
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(clip)
        scrolled(target)
    }
}

private struct NewHomeScrollProbe: NSViewRepresentable {
    let keeper: NewHomeScrollKeeper

    func makeNSView(context: Context) -> Probe { Probe(keeper: keeper) }
    func updateNSView(_ view: Probe, context: Context) {}
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.keeper.attach(to: nil) }

    final class Probe: NSView {
        let keeper: NewHomeScrollKeeper

        init(keeper: NewHomeScrollKeeper) {
            self.keeper = keeper
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            keeper.attach(to: window == nil ? nil : enclosingScrollView)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The exam period's list of lectures ends at the window's edge as the notifications beside it do. The week's grid has an
/// edge of its own.
private struct NewHomeDeskFade: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, isOn ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
            }
            // The scroll view is not clipped, so that the card's shadow and the hover fills reach past it.
            .padding(.horizontal, -40)
            .padding(.top, -60)
            .padding(.bottom, isOn ? 0 : -60)
        }
    }
}
