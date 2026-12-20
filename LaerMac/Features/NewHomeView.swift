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
            let upcoming = model.upcomingLectures(limit: 1, now: now).first
            let defaultWeek = upcoming?.start.map { ScheduleWeek.start(of: max($0, now)) }
                ?? WeekSchedule.defaultWeek(now: now)
            let defaultRequest = ScheduleWeeks.Request(weekContaining: defaultWeek, model: model)
            let displayedWeek = weekNavigation.displayedWeek ?? defaultWeek
            let browseRequest = displayedWeek == defaultWeek ? nil
                : ScheduleWeeks.Request(weekContaining: displayedWeek, model: model)
            let lectureWeek = model.scheduleWeeks.week(defaultRequest, on: .home)
            let week = browseRequest.map { model.scheduleWeeks.week($0, on: .homeBrowse) } ?? lectureWeek
            // With no plan coming and nothing left in the week Home opens on (a Friday evening), the card looks
            // into the following week rather than standing empty until the schedule advances.
            let lookAheadRequest = Self.lookAheadWeek(
                from: defaultWeek, hasUpcomingPlan: upcoming != nil, weekLoaded: lectureWeek.hasResult,
                hasLectureLeft: Self.nextLectureBlock(in: lectureWeek.days, now: now, isCourse: isCourseBlock) != nil,
                calendar: calendar
            ).map { ScheduleWeeks.Request(weekContaining: $0, model: model) }
            let lookAhead = lookAheadRequest.map { model.scheduleWeeks.week($0, on: .homeLookAhead) }
            let lecture = featuredLecture(in: lectureWeek, lookAhead: lookAhead?.days, upcoming: upcoming, now: now)
            let weeksAreRead = lectureWeek.hasResult && lookAhead?.hasResult != false
            let scale = NewHomeScheduleScale(days: lectureWeek.hasResult ? lectureWeek.days : week.days, calendar: calendar)
            GeometryReader { geometry in
                let insets = NewUITokens.inset * 2
                let contentWidth = max(geometry.size.width - insets, 1)
                let listWidth = NewHomeNotificationLayout.columnWidth(contentWidth: contentWidth, readerOpen: model.viewerItem != nil)
                let wide = listWidth != nil
                let leftWidth = contentWidth - (listWidth.map { $0 + NewHomeNotificationLayout.gap } ?? 0)
                let heights = columnHeights(for: week, in: geometry.size.height)
                let compact = listWidth == nil && NewHomeCompanion.isCompact(width: leftWidth)
                let retry: () -> Void = {
                    Task { await loadSchedule(browseRequest ?? defaultRequest, on: browseRequest == nil ? .home : .homeBrowse) }
                }
                let columnHeight = geometry.size.height - Self.verticalInset - Self.bottomInset
                let sessionEnded = lecture == nil && !week.hasResult && week.state.lastSuccess == nil && model.sessionNotice != nil
                let companionSplit = NewHomeColumnHeights.split(
                    space: columnHeight - NewHomeCompanion.gap, scheduleNeed: NewHomeCompanion.agendaNeed)
                HStack(alignment: .top, spacing: NewHomeNotificationLayout.gap) {
                    if compact && sessionEnded {
                        // The session has ended and nothing is saved: the banner above is the one cue, and a date
                        // over blank rows would read as an empty day, so the column says what is missing instead.
                        NewHomeCompanionUnsaved().frame(width: leftWidth, height: columnHeight, alignment: .top)
                    } else {
                        // One ScrollView and one VStack for both widths, with the card first in it: narrowing the
                        // column swaps only what lies under the card, so an open Brief, the card's scroll position
                        // and its focus survive opening and closing the reader. The column scrolls only in the
                        // wide layout; the narrow one fits the window, and the card and the day list scroll alone.
                        ScrollViewReader { scroll in
                            ScrollView(compact ? [] : .vertical) {
                                VStack(alignment: .leading, spacing: compact ? NewHomeCompanion.gap : Self.cardScheduleGap) {
                                    lectureCard(lecture, weekIsRead: weeksAreRead, now: now, height: compact ? companionSplit.card : heights.card, compact: compact)
                                        .frame(width: leftWidth)
                                    if compact {
                                        companionAgenda(
                                            lecture, week: week, defaultWeek: defaultWeek, now: now,
                                            height: companionSplit.schedule, retry: retry
                                        )
                                    } else if ParityGate.personalCalendar {
                                        // With no lecture the card is a placeholder of its own height: measure what is left.
                                        let remaining = scheduleTop.map { geometry.size.height - Self.verticalInset - Self.bottomInset - $0 } ?? 0
                                        schedule(week, scale: scale, lecture: lecture, defaultWeek: defaultWeek,
                                                 now: now, width: leftWidth,
                                                 availableHeight: lecture == nil ? remaining : heights.schedule) { target in
                                            NewHomeInput.animate(nil) { scroll.scrollTo(target) }
                                        }
                                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("new-home-content")).minY } action: {
                                            scheduleTop = $0
                                        }
                                    }
                                }
                                .frame(width: leftWidth, height: compact ? columnHeight : nil, alignment: .top)
                                .coordinateSpace(name: "new-home-content")
                                .padding(.bottom, compact ? 0 : Self.bottomInset)
                            }
                            .scrollIndicators(.never)
                            .scrollClipDisabled()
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
                .onChange(of: sessionEnded && model.viewerItem != nil, initial: true) { _, empty in
                    model.homeColumnIsEmpty = empty
                }
                .onDisappear { model.homeColumnIsEmpty = false }
                .onChange(of: wide, initial: true) { _, isWide in
                    activity.isWide = isWide
                    if isWide { activity.popoverIsOpen = false }
                }
                .onChange(of: model.navigation.requestsHomeUpdates, initial: true) { _, requested in
                    if requested {
                        model.navigation.requestsHomeUpdates = false
                        activity.filter = .announcement
                        if wide { activity.focusList += 1 } else { activity.popoverIsOpen = true }
                    }
                }
            }
            .environment(\.newHomeKeyboardFillSuppressed, activity.searchFieldIsEditing)
            .task(id: defaultRequest) { await loadSchedule(defaultRequest, on: .home) }
            .task(id: browseRequest) {
                if let browseRequest { await loadSchedule(browseRequest, on: .homeBrowse) }
            }
            .task(id: lookAheadRequest) {
                if let lookAheadRequest { await loadSchedule(lookAheadRequest, on: .homeLookAhead) }
            }
            .refreshAction {
                weekNavigation.displayedWeek = nil
                companionDay = nil
                selection = nil
                async let notifications: Void = activity.load(using: model, refreshing: true)
                await model.loadActivePlans()
                await loadSchedule(defaultRequest, on: .home)
                await notifications
            }
        }
        .background(tokens.canvas)
        .foregroundStyle(tokens.text)
        .tint(tokens.text)
        .navigationTitle("Home")
        .accessibilityIdentifier("home.redesigned")
        .task {
            await model.loadActivePlans()
            hasLoaded = true
        }
        .task(id: selection?.event.eventId) {
            if let selection, let courseId = ScheduledEventText(event: selection.event, courses: model.courses).courseId {
                await model.loadPlans(courseId: courseId)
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
        now: Date, width: CGFloat, availableHeight: CGFloat, revealInHome: @escaping (NewHomeSchedule.RevealTarget) -> Void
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
            )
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

    /// The lecture card, or the courses once it is known that no lecture is ahead, as in the exams.
    @ViewBuilder private func lectureCard(
        _ lecture: NewHomeLecture?, weekIsRead: Bool, now: Date, height: CGFloat, compact: Bool = false
    ) -> some View {
        let state = HomeContent.displayState(model.upcomingPlansState, hasLoaded: hasLoaded)
        if lecture == nil, NewHomeCourses.replacesLecture(plans: state, weekIsRead: weekIsRead), !model.activeCourses.isEmpty {
            if compact {
                ScrollView { NewHomeCourses(courses: model.activeCourses) }
                    .frame(height: height, alignment: .top)
            } else {
                NewHomeCourses(courses: model.activeCourses)
            }
        } else {
            NewHomeLectureCard(
                lecture: lecture, now: now, empty: (state, "No upcoming lectures"), height: height, compact: compact
            )
        }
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

    private func loadSchedule(_ request: ScheduleWeeks.Request, on surface: ScheduleWeeks.Surface) async {
        guard ParityGate.personalCalendar else { return }
        await model.scheduleWeeks.load(request, on: surface, using: model)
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

    /// A course's own entry, leaving out a room that is only still booked after teaching ended.
    private func isCourseBlock(_ block: ScheduleBlock) -> Bool {
        guard let courseId = ScheduledEventText(event: block.event, courses: model.courses).courseId else { return false }
        return !model.isPlainBooking(block.event, courseId: courseId)
    }

    private func featuredLecture(
        in week: ScheduleWeek, lookAhead: [ScheduleDay]?, upcoming: UpcomingLecture?, now: Date
    ) -> NewHomeLecture? {
        let blocks = week.days.flatMap(\.blocks)
        if let selection {
            return lecture(for: blocks.first(where: { $0.id == selection.id }) ?? selection)
        }
        let next = Self.nextLectureBlock(in: week.days, now: now, isCourse: isCourseBlock)
            ?? lookAhead.flatMap { Self.nextLectureBlock(in: $0, now: now, isCourse: isCourseBlock) }
        if let upcoming {
            let matching = blocks.filter { $0.end > now && !$0.isAllDay }.first { block in
                let text = ScheduledEventText(event: block.event, courses: model.courses)
                return text.courseId == upcoming.course.courseId
                    && model.plan(for: block.event, courseId: text.courseId)?.planId == upcoming.plan.planId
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
        let text = ScheduledEventText(event: event, courses: model.courses)
        return NewHomeLecture(courseTitle: text.heading, courseId: text.courseId,
                              plan: model.plan(for: event, courseId: text.courseId), event: event, room: text.room)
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

/// Legacy pinned and prepped plan data, exercised by the saved-state compatibility spec.
struct NewHomeStudyState: Decodable {
    let pinned: Set<String>
    let prepped: Set<String>

    init(from decoder: any Decoder) throws {
        enum Key: String, CodingKey { case pinned, prepped }
        let container = try decoder.container(keyedBy: Key.self)
        pinned = try container.decodeIfPresent(Set<String>.self, forKey: .pinned) ?? []
        prepped = try container.decodeIfPresent(Set<String>.self, forKey: .prepped) ?? []
    }

    static func load(from url: URL) -> Self? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

extension AppModel {
    var homeOpenedMaterialURL: URL? {
        homeStudyStateURL?.deletingPathExtension().appendingPathExtension("opened-material.json")
    }

    static let openedHomeMaterialLimit = 500

    func recordOpenedHomeMaterial(_ resource: Resource) {
        guard let url = homeOpenedMaterialURL, openedHomeMaterial.insert(resource.id).inserted else { return }
        openedHomeMaterialOrder.append(resource.id)
        if openedHomeMaterialOrder.count > Self.openedHomeMaterialLimit {
            let dropped = openedHomeMaterialOrder.prefix(openedHomeMaterialOrder.count - Self.openedHomeMaterialLimit)
            openedHomeMaterialOrder.removeFirst(dropped.count)
            openedHomeMaterial.subtract(dropped)
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(openedHomeMaterialOrder).write(to: url, options: .atomic)
    }

    func hasNewHomeMaterial(in plan: PlanPreview?, courseId: Int?) -> Bool {
        plan?.elements?.contains { element in
            guard element.id > 0, element.isResource != false else { return false }
            let resource = navigation.resource(for: element, courseId: courseId)
            let file = FileOpen.Classification(resource)
            return file.opensAsFile && (element.isResource == true || file.showsFileActions)
                && downloadStates[resource.id] != .websiteOnly && !openedHomeMaterial.contains(resource.id)
        } == true
    }

    var homeStudyStateURL: URL? {
        guard let site, case .ready(let person) = authState else { return nil }
        return AccountDirectory.url(root: localDataRoot, accountKey: "\(site.customerId)-\(person.personId)")
            .appending(path: "home.json")
    }
}

struct NewHomeTodayShortcut: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) { view.action = action }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        var action: () -> Void = {}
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
