import LaerCore
import SwiftUI

enum NewCalendarMode: String, CaseIterable {
    case day, week, month

    var title: LocalizedStringKey {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        }
    }

    /// The command that shows this mode from the keyboard, ⌃⌘1 to ⌃⌘3 until the person changes them.
    var shortcutCommand: ShortcutCommand {
        switch self {
        case .day: .calendarDay
        case .week: .calendarWeek
        case .month: .calendarMonth
        }
    }

    var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        }
    }
}

struct NewCalendarPosition {
    enum Selection: Equatable {
        case nextLecture
        case event(Int)
        case task(Int)
        case none
    }

    var mode: NewCalendarMode = .week
    /// Nil for now, so a calendar left open moves on with the date.
    var date: Date?
    /// The day an event was picked on. One that runs over several days stands on each of them.
    var pickedDay: Date?
    var selection: Selection = .nextLecture
    var searchArrival: String?
    var scrollToSelection = 0
    var details: NewCalendarDetails?

    /// Esc closes an open details popover first and leaves the selection; with none open it clears the selection.
    mutating func escape() {
        if details != nil { details = nil } else { selection = .none }
    }

    func anchor(now: Date) -> Date {
        date ?? now
    }

    /// Shows the period `day` is in. The one now is in keeps no date, so it moves on with the date.
    mutating func show(_ day: Date, now: Date, calendar: Calendar) {
        date = calendar.isDate(day, equalTo: now, toGranularity: mode.component) ? nil : day
    }

    func weeks(now: Date, calendar: Calendar) -> [Date] {
        let anchor = anchor(now: now)
        guard mode == .month, let month = calendar.dateInterval(of: .month, for: anchor) else {
            return [ScheduleWeek.start(of: anchor, calendar: calendar)]
        }
        let first = ScheduleWeek.start(of: month.start, calendar: calendar)
        return (0..<6).compactMap { offset in
            guard let week = calendar.date(byAdding: .weekOfYear, value: offset, to: first),
                  week < month.end else { return nil }
            return week
        }
    }
}

struct NewCalendarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var position: NewCalendarPosition
    @State private var scale: NewHomeScheduleScale?
    @State private var showsAgenda = false
    /// What was picked in What's due, shown once the popover has closed: moving the calendar to its day rebuilds
    /// the button the popover hangs from, and a popover losing its button while it closes stays on screen.
    @State private var agendaPick: (date: Date, selection: NewCalendarPosition.Selection)?

    var fixedNow: Date?

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        Group {
            if let fixedNow {
                content(now: fixedNow)
            } else {
                TimelineView(.everyMinute) { context in
                    content(now: context.date)
                }
            }
        }
        .background(tokens.canvas)
        .foregroundStyle(tokens.text)
        .navigationTitle("Calendar")
        .accessibilityIdentifier("screen.calendar")
    }

    private func content(now: Date) -> some View {
        let anchor = position.anchor(now: now)
        let requests = position.weeks(now: now, calendar: calendar)
            .map { ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: calendar) }
        let arrivedEvent = navigation.selectedCalendarEvent
        let arrival = navigation.searchArrival?.uuidString ?? navigation.searchTarget?.id
        let exams = model.ownExamDays(calendar: calendar)
        let weeks = requests.map {
            model.scheduleWeeks.week($0, on: .redesignedCalendar, including: arrivedEvent)
                .adding(exams, courses: model.account?.courses.all ?? [], calendar: calendar)
        }
        let days = weeks.flatMap(\.days)
        let selectedEvent = selectedEvent(in: days, now: now)
        let tasks = (model.account?.tasks.all ?? []).filter { realDate($0.deadline) != nil }
        let selectedTask = tasks.first { position.selection == .task($0.id) }
        let deadlines = Dictionary(grouping: tasks.sorted { ($0.deadline ?? .distantFuture, $0.id) < ($1.deadline ?? .distantFuture, $1.id) }) {
            calendar.startOfDay(for: $0.deadline ?? .distantFuture)
        }
        let session = CollectionSession(model)

        return GeometryReader { geometry in
            let margin: CGFloat = geometry.size.width < 600 ? 12 : 20
            // The heading and its controls stand on a course head's line, so nothing jumps between the two.
            let top = (NewCourseHead.band - NewCourseHead.controlHeight) / 2
            let width = geometry.size.width - margin * 2
            // The view switch and What's due share the period's row where there is room; beside a file at the
            // narrowest window they take a row of their own above it.
            let shares = geometry.size.width >= 560
            let controls = AnyView(accessory(
                // The next lecture is marked by itself; only what the person picked says which day they mean.
                now: now, selectedDay: position.selection == .nextLecture ? nil : selectedEvent?.start ?? selectedTask?.deadline
            ))
            let height = geometry.size.height - margin - top - (shares ? 0 : 44)
            VStack(alignment: .trailing, spacing: Space.s8) {
                if !shares { controls }
                grid(
                    weeks: weeks, deadlines: deadlines, anchor: anchor, now: now,
                    selection: selectedEvent, width: width, height: height,
                    accessory: shares ? controls : nil
                )
                .overlay(alignment: .bottomLeading) {
                    freshness(weeks, requests: requests)
                        .padding(Space.cardPad)
                }
            }
            .padding([.horizontal, .bottom], margin)
            .padding(.top, top)
        }
        .task(id: requests) {
            await model.scheduleWeeks.loadCalendar(requests, using: model)
            guard !Task.isCancelled, scale == nil,
                  requests.contains(where: {
                      model.scheduleWeeks.week($0, on: .redesignedCalendar).days.contains { !$0.blocks.isEmpty }
                  }) else { return }
            let loaded = requests.flatMap { model.scheduleWeeks.week($0, on: .redesignedCalendar).days }
            scale = NewHomeScheduleScale(days: loaded, calendar: calendar)
        }
        .task(id: session) {
            await model.account?.tasks.load()
            await model.account?.content.loadActivePlans()
        }
        .onChange(of: model.staleChecks) {
            guard weeks.contains(where: { SnapshotFreshness.isDue(lastSuccess: $0.state.lastSuccess) }) else { return }
            Task { await model.scheduleWeeks.loadCalendar(requests, using: model) }
        }
        .task(id: arrival) {
            guard let arrival, let event = arrivedEvent, let date = event.fromDate,
                  position.searchArrival != arrival else { return }
            position.searchArrival = arrival
            position.mode = .week
            position.show(date, now: now, calendar: calendar)
            position.pickedDay = date
            position.selection = .event(event.id)
            position.details = nil
            position.scrollToSelection += 1
        }
        .refreshAction {
            await model.scheduleWeeks.loadCalendar(requests, using: model)
            await model.account?.tasks.refresh()
        }
        .onExitCommand { escape() }
        .onKeyPress(.pageUp) {
            movePeriod(-1, now: now)
            return .handled
        }
        .onKeyPress(.pageDown) {
            movePeriod(1, now: now)
            return .handled
        }
    }

    @ViewBuilder private func grid(
        weeks: [ScheduleWeek], deadlines: [Date: [StudyTask]], anchor: Date, now: Date,
        selection: ScheduleBlock?, width: CGFloat, height: CGFloat, accessory: AnyView?
    ) -> some View {
        let controls = NewHomeSchedule.WeekControls(
            previous: { PeriodSlide.change(.schedule, reduceMotion: reduceMotion) { movePeriod(-1, now: now) } },
            today: { PeriodSlide.change(.schedule, reduceMotion: reduceMotion) { goToToday() } },
            next: { PeriodSlide.change(.schedule, reduceMotion: reduceMotion) { movePeriod(1, now: now) } }
        )
        let today = calendar.isDate(anchor, equalTo: now, toGranularity: position.mode.component)
        let actions = NewCalendarGridActions(
            details: $position.details,
            openDay: { show(.day, on: $0, now: now) }, openWeek: { show(.week, on: $0, now: now) },
            selectEvent: { selectEvent($0, now: now) },
            selectTask: { task in
                navigation.cancelScheduledEventOpening()
                position.selection = .task(task.id)
            },
            openTask: { navigation.openTask($0, fromHome: true) },
            clear: clearSelection,
            eventDetails: { block in AnyView(detailPopover(event: block, task: nil, now: now)) },
            taskDetails: { task in AnyView(detailPopover(event: nil, task: task, now: now)) }
        )
        let gridWidth = max(1, width)
        let gridHeight = max(1, height)
        Group {
            if position.mode == .month {
                NewCalendarMonth(
                    weeks: weeks, anchor: anchor, now: now, deadlines: deadlines, width: gridWidth,
                    // The default next-lecture selection resolves to an event, as in Week and Day.
                    height: gridHeight, selected: selection.map { .event($0.event.id) } ?? position.selection,
                    actions: actions,
                    navigation: controls, isToday: today, accessory: accessory
                )
            } else if let week = weeks.first {
                let day = position.mode == .day ? anchor : nil
                let days = day.map { week.visibleDays(on: .redesignedCalendar, selectedDay: $0, calendar: calendar) } ?? week.days
                NewHomeSchedule(
                    week: week, scale: scale ?? NewHomeScheduleScale(days: week.days, calendar: calendar), now: now,
                    selected: selection, width: gridWidth, availableHeight: gridHeight,
                    todayScroll: position.scrollToSelection, select: actions.selectEvent, weekControls: controls,
                    calendarPage: .init(
                        days: days, mode: position.mode, isToday: today, deadlines: deadlines,
                        selectedTaskID: selectedTaskID, actions: actions, accessory: accessory
                    )
                )
            }
        }
        .frame(width: gridWidth, height: gridHeight, alignment: .topLeading)
    }

    private var selectedTaskID: Int? {
        guard case .task(let id) = position.selection else { return nil }
        return id
    }

    /// The view switch and What's due beside it: the one control cluster of the page, as the toolbar of a calendar.
    private func accessory(now: Date, selectedDay: Date?) -> some View {
        HStack(spacing: Space.s8) {
            modeButtons(now: now, selectedDay: selectedDay)
            NewHomeIcon(symbol: Symbol.agenda, title: String(localized: "What’s due"), selected: showsAgenda) {
                showsAgenda.toggle()
            }
            .popover(isPresented: $showsAgenda, arrowEdge: .bottom) {
                inspector(event: nil, task: nil, now: now, maxHeight: 380)
                    .frame(width: 300)
                    .padding(Space.cardPad)
                    .onDisappear { showAgendaPick(now: now) }
            }
        }
    }

    /// The course tabs' switch: words alone, on the same capsule.
    private func modeButtons(now: Date, selectedDay: Date?) -> some View {
        HStack(spacing: Space.s2) {
            ForEach(NewCalendarMode.allCases, id: \.self) { mode in
                NewHomeButton(selected: mode == position.mode, selectionIsPill: true, radius: 12) {
                    SegmentSlide.change(reduceMotion: reduceMotion) {
                        switchMode(mode, date: selectedDay, now: now)
                    }
                } label: {
                    SegmentTitle(Text(mode.title), selected: mode == position.mode)
                        .foregroundStyle(mode == position.mode ? tokens.text : tokens.muted)
                        .lineLimit(1)
                        .padding(.horizontal, Space.s12)
                        .frame(height: Size.controlSmall)
                }
                .shortcut(mode.shortcutCommand)
                .segmentPillAnchor(mode == position.mode)
                .accessibilityLabel(Text(mode.title))
                .help(mode.title)
                .accessibilityIdentifier("calendar.mode.\(mode.rawValue)")
            }
        }
        .segmentPill(selection: position.mode) {
            Capsule().fill(tokens.switchChosen)
        }
        .padding(Space.s2)
        .background(Capsule().fill(tokens.switchTrack))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar view")
    }

    @ViewBuilder private func freshness(_ weeks: [ScheduleWeek], requests: [ScheduleWeeks.Request]) -> some View {
        let error = weeks.compactMap { week -> String? in
            guard case .failed(let reason) = week.state.phase else { return nil }
            return reason
        }.first
        let incomplete = weeks.contains { $0.state.isIncomplete }
        // Deadlines come from their own read: without them the grid looks free where it may not be.
        let deadlines = Self.deadlinesProblem(model.account?.tasks.state ?? CollectionState())
        if error != nil || incomplete || deadlines != nil {
            HStack(spacing: Space.s8) {
                Text([error ?? (incomplete ? String(localized: "Some calendar events couldn’t be loaded.") : nil), deadlines]
                    .compactMap(\.self).joined(separator: " "))
                    .font(NewUITokens.font(.secondary))
                NewHomeButton(action: {
                    Task {
                        async let weeks: Void = model.scheduleWeeks.loadCalendar(requests, using: model)
                        async let tasks: Void? = model.account?.tasks.refresh()
                        _ = await (weeks, tasks)
                    }
                }) {
                    Text("Retry").font(NewUITokens.font(.secondary, .semibold)).padding(.horizontal, 8)
                        .frame(minHeight: 24)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .floatingSurface(in: Capsule())
        } else if weeks.contains(where: { $0.state.phase == .loading && !$0.hasResult }) {
            Spinner()
                .padding(8)
                .floatingSurface(in: Capsule())
        }
    }

    static func deadlinesProblem(_ state: CollectionState) -> String? {
        if case .failed = state.phase { return String(localized: "Deadlines couldn’t be loaded.") }
        return state.isIncomplete ? String(localized: "Some deadlines couldn’t be loaded.") : nil
    }

    private func inspector(
        event: ScheduleBlock?, task: StudyTask?, now: Date, showsEventActions: Bool = false,
        maxHeight: CGFloat? = nil
    ) -> some View {
        NewCalendarInspector(event: event, task: task, now: now, findTask: { task in
            agendaPick = realDate(task.deadline).map { ($0, .task(task.id)) }
            showsAgenda = false
        }, findExam: { exam in
            agendaPick = (exam.date, .event(exam.id))
            showsAgenda = false
        }, showsEventActions: showsEventActions, maxHeight: maxHeight)
    }

    private func showAgendaPick(now: Date) {
        guard let pick = agendaPick else { return }
        agendaPick = nil
        position.mode = .day
        position.show(pick.date, now: now, calendar: calendar)
        position.pickedDay = pick.date
        position.selection = pick.selection
    }

    private func detailPopover(event: ScheduleBlock?, task: StudyTask?, now: Date) -> some View {
        inspector(event: event, task: task, now: now, showsEventActions: event != nil, maxHeight: 384)
            .frame(width: 306)
            .padding(Space.cardPad)
    }

    private func selectedEvent(in days: [ScheduleDay], now: Date) -> ScheduleBlock? {
        let blocks = days.flatMap(\.blocks)
        switch position.selection {
        case .event(let id):
            let day = days.first { day in
                position.pickedDay.map { calendar.isDate($0, inSameDayAs: day.date) } ?? false
            }
            return day?.blocks.first { $0.event.id == id } ?? blocks.first { $0.event.id == id }
        case .nextLecture:
            let visible = position.mode == .day
                ? days.filter { calendar.isDate($0.date, inSameDayAs: position.anchor(now: now)) }
                : days
            return ScheduleWeek.upcomingBlocks(in: visible, now: now).first {
                NewCalendarEventPresentation.isLecture($0)
                    && ScheduledEventText(event: $0.event, courses: model.account?.courses.all ?? []).courseId != nil
            }
        case .task, .none: return nil
        }
    }

    private func selectEvent(_ block: ScheduleBlock, now: Date) {
        navigation.cancelScheduledEventOpening()
        if position.mode != .month { position.show(block.start, now: now, calendar: calendar) }
        position.pickedDay = block.start
        position.selection = .event(block.event.id)
    }

    private func clearSelection() {
        navigation.cancelScheduledEventOpening()
        position.selection = .none
        position.details = nil
    }

    private func escape() {
        navigation.cancelScheduledEventOpening()
        position.escape()
    }

    private func switchMode(_ mode: NewCalendarMode, date: Date?, now: Date) {
        guard mode != position.mode else { return }
        navigation.cancelScheduledEventOpening()
        position.details = nil
        let anchor = position.anchor(now: now)
        let samePeriod = calendar.isDate(anchor, equalTo: now, toGranularity: position.mode.component)
        position.mode = mode
        position.show(date ?? (samePeriod ? now : anchor), now: now, calendar: calendar)
    }

    private func show(_ mode: NewCalendarMode, on date: Date, now: Date) {
        clearSelection()
        position.mode = mode
        position.show(date, now: now, calendar: calendar)
        if mode == .day { position.selection = .nextLecture }
    }

    private func movePeriod(_ offset: Int, now: Date) {
        let anchor = position.anchor(now: now)
        let first = calendar.dateInterval(of: position.mode.component, for: anchor)?.start ?? anchor
        guard let date = calendar.date(byAdding: position.mode.component, value: offset, to: first) else { return }
        show(position.mode, on: date, now: now)
    }

    private func goToToday() {
        navigation.cancelScheduledEventOpening()
        position.details = nil
        position.date = nil
        position.selection = .nextLecture
        position.scrollToSelection += 1
    }
}
