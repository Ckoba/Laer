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

    var symbol: String {
        switch self {
        case .day: Symbol.calendarDay
        case .week: Symbol.calendarWeek
        case .month: Symbol.calendarMonth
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
    var date: Date?
    var selection: Selection = .nextLecture
    var searchArrival: String?
    var scrollToSelection = 0

    func anchor(now: Date) -> Date {
        date ?? now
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
        let weeks = requests.map { model.scheduleWeeks.week($0, on: .redesignedCalendar, including: arrivedEvent) }
        let days = weeks.flatMap(\.days)
        let selectedEvent = selectedEvent(in: days, now: now)
        let tasks = model.tasks.filter { realDate($0.deadline) != nil }
        let selectedTask = tasks.first { position.selection == .task($0.id) }
        let deadlines = Dictionary(grouping: tasks.sorted { ($0.deadline ?? .distantFuture, $0.id) < ($1.deadline ?? .distantFuture, $1.id) }) {
            calendar.startOfDay(for: $0.deadline ?? .distantFuture)
        }
        let session = CollectionSession(model)

        return GeometryReader { geometry in
            let wide = geometry.size.width >= 950
            let inspectorWidth: CGFloat = 306
            let gap: CGFloat = 16
            let margin: CGFloat = geometry.size.width < 600 ? 12 : 20
            let width = geometry.size.width - margin * 2 - (wide ? inspectorWidth + gap : 0)
            let height = geometry.size.height - margin * 2 - (wide ? 0 : 44)
            HStack(alignment: .top, spacing: gap) {
                VStack(alignment: .trailing, spacing: 8) {
                    if !wide {
                        HStack(spacing: 8) {
                            modeControls(now: now, selectedDay: selectedEvent?.start ?? selectedTask?.deadline)
                            NewHomeIcon(symbol: "list.bullet", title: String(localized: "What’s due"),
                                        selected: showsAgenda) { showsAgenda.toggle() }
                                .popover(isPresented: $showsAgenda, arrowEdge: .bottom) {
                                    inspector(event: nil, task: nil, now: now)
                                        .frame(width: 300, height: 380)
                                        .padding(12)
                                }
                        }
                    }
                    grid(
                        weeks: weeks, deadlines: deadlines, anchor: anchor, now: now,
                        selection: selectedEvent, width: width, height: max(1, height), wide: wide
                    )
                    .overlay(alignment: .bottomLeading) {
                        freshness(weeks, requests: requests)
                            .padding(12)
                    }
                }
                if wide {
                    VStack(alignment: .leading, spacing: 14) {
                        modeControls(now: now, selectedDay: selectedEvent?.start ?? selectedTask?.deadline)
                        inspector(event: selectedEvent, task: selectedTask, now: now, usesEventCard: true)
                    }
                    .frame(width: inspectorWidth)
                }
            }
            .padding(margin)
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
            await model.loadTasks()
            await model.loadActivePlans()
        }
        .task(id: arrival) {
            guard let arrival, let event = arrivedEvent, let date = event.fromDate,
                  position.searchArrival != arrival else { return }
            position.searchArrival = arrival
            position.date = date
            position.mode = .week
            position.selection = .event(event.id)
            position.scrollToSelection += 1
        }
        .refreshAction {
            await model.scheduleWeeks.loadCalendar(requests, using: model)
            await model.refreshTasks()
        }
        .onExitCommand { clearSelection() }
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
        selection: ScheduleBlock?, width: CGFloat, height: CGFloat, wide: Bool
    ) -> some View {
        let controls = NewHomeSchedule.WeekControls(
            previous: { PeriodSlide.change(.schedule, reduceMotion: reduceMotion) { movePeriod(-1, now: now) } },
            today: { PeriodSlide.change(.schedule, reduceMotion: reduceMotion) { goToToday(now) } },
            next: { PeriodSlide.change(.schedule, reduceMotion: reduceMotion) { movePeriod(1, now: now) } }
        )
        let today = calendar.isDate(anchor, equalTo: now, toGranularity: position.mode.component)
            && position.selection == .nextLecture
        let actions = NewCalendarGridActions(
            openDay: { show(.day, on: $0) }, openWeek: { show(.week, on: $0) },
            selectEvent: selectEvent,
            selectTask: { task in
                navigation.cancelScheduledEventOpening()
                position.selection = .task(task.id)
            },
            openTask: { navigation.openTask($0, fromHome: true) },
            clear: clearSelection,
            narrowDetails: !wide,
            eventDetails: { block in AnyView(detailPopover(event: block, task: nil, now: now)) },
            taskDetails: { task in AnyView(detailPopover(event: nil, task: task, now: now)) }
        )
        let gridWidth = max(1, width - 12)
        let gridHeight = max(1, height - 20)
        Group {
            if position.mode == .month {
                NewCalendarMonth(
                    weeks: weeks, anchor: anchor, now: now, deadlines: deadlines, width: gridWidth,
                    // The default next-lecture selection resolves to an event, as in Week and Day.
                    height: gridHeight, selected: selection.map { .event($0.event.id) } ?? position.selection,
                    actions: actions,
                    navigation: controls, isToday: today
                )
            } else if let week = weeks.first {
                let day = position.mode == .day ? anchor : nil
                let days = day.map { week.visibleDays(on: .calendar, selectedDay: $0, calendar: calendar) } ?? week.days
                NewHomeSchedule(
                    week: week, scale: scale ?? NewHomeScheduleScale(days: week.days, calendar: calendar), now: now,
                    selected: selection, width: gridWidth, availableHeight: gridHeight,
                    todayScroll: position.scrollToSelection, select: actions.selectEvent, weekControls: controls,
                    calendarPage: .init(
                        days: days, mode: position.mode, isToday: today, deadlines: deadlines,
                        selectedTaskID: selectedTaskID, actions: actions
                    )
                )
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 12)
        .frame(width: max(1, width), height: height, alignment: .topLeading)
    }

    private var selectedTaskID: Int? {
        guard case .task(let id) = position.selection else { return nil }
        return id
    }

    private func modeControls(now: Date, selectedDay: Date?) -> some View {
        let buttons = HStack(spacing: 2) {
            ForEach(Array(NewCalendarMode.allCases.enumerated()), id: \.element) { index, mode in
                NewHomeButton(selected: mode == position.mode, selectionIsPill: true, radius: 12) {
                    SegmentSlide.change(reduceMotion: reduceMotion) {
                        switchMode(mode, date: selectedDay, now: now)
                    }
                } label: {
                    Label { Text(mode.title) } icon: { Image(systemName: mode.symbol) }
                        .font(NewUITokens.font(.menu, .medium))
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 28)
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .segmentPillAnchor(mode == position.mode)
                .accessibilityIdentifier("calendar.mode.\(mode.rawValue)")
            }
        }
        .segmentPill(selection: position.mode) {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.selection)
        }
        .padding(3)
        return Group {
            if #available(macOS 26, *) {
                buttons.glassEffect(.regular, in: .capsule)
            } else {
                buttons.background(.regularMaterial, in: Capsule())
            }
        }
        .frame(maxWidth: 306)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar view")
    }

    @ViewBuilder private func freshness(_ weeks: [ScheduleWeek], requests: [ScheduleWeeks.Request]) -> some View {
        let error = weeks.compactMap { week -> String? in
            guard case .failed(let reason) = week.state.phase else { return nil }
            return reason
        }.first
        let incomplete = weeks.contains { $0.state.isIncomplete }
        if error != nil || incomplete {
            HStack(spacing: 8) {
                Text(error ?? String(localized: "Some calendar events couldn’t be loaded."))
                    .font(NewUITokens.font(.secondary))
                NewHomeButton(action: {
                    Task { await model.scheduleWeeks.loadCalendar(requests, using: model) }
                }) {
                    Text("Retry").font(NewUITokens.font(.secondary, .semibold)).padding(.horizontal, 8)
                        .frame(minHeight: 24)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: .capsule)
        } else if weeks.contains(where: { $0.state.phase == .loading && !$0.hasResult }) {
            Spinner()
                .padding(8)
                .background(.regularMaterial, in: .capsule)
        }
    }

    private func inspector(
        event: ScheduleBlock?, task: StudyTask?, now: Date, showsEventActions: Bool = false,
        usesEventCard: Bool = false
    ) -> some View {
        NewCalendarInspector(event: event, task: task, now: now, findTask: { task in
            guard let date = realDate(task.deadline) else { return }
            position.date = date
            position.selection = .task(task.id)
            position.mode = .day
            showsAgenda = false
        }, showsEventActions: showsEventActions, usesEventCard: usesEventCard)
    }

    private func detailPopover(event: ScheduleBlock?, task: StudyTask?, now: Date) -> some View {
        inspector(event: event, task: task, now: now, showsEventActions: event != nil)
            .frame(width: 306, height: 384)
            .padding(12)
    }

    private func selectedEvent(in days: [ScheduleDay], now: Date) -> ScheduleBlock? {
        let blocks = days.flatMap(\.blocks)
        switch position.selection {
        case .event(let id):
            let day = days.first { day in
                position.date.map { calendar.isDate($0, inSameDayAs: day.date) } ?? false
            }
            return day?.blocks.first { $0.event.id == id } ?? blocks.first { $0.event.id == id }
        case .nextLecture:
            let visible = position.mode == .day
                ? days.filter { calendar.isDate($0.date, inSameDayAs: position.anchor(now: now)) }
                : days
            return ScheduleWeek.upcomingBlocks(in: visible, now: now).first {
                NewCalendarEventPresentation.isLecture($0)
                    && ScheduledEventText(event: $0.event, courses: model.courses).courseId != nil
            }
        case .task, .none: return nil
        }
    }

    private func selectEvent(_ block: ScheduleBlock) {
        navigation.cancelScheduledEventOpening()
        if position.mode != .month { position.date = block.start }
        position.selection = .event(block.event.id)
    }

    private func clearSelection() {
        navigation.cancelScheduledEventOpening()
        position.selection = .none
    }

    private func switchMode(_ mode: NewCalendarMode, date: Date?, now: Date) {
        guard mode != position.mode else { return }
        navigation.cancelScheduledEventOpening()
        let anchor = position.anchor(now: now)
        let samePeriod = calendar.isDate(anchor, equalTo: now, toGranularity: position.mode.component)
        position.date = date ?? (samePeriod ? now : anchor)
        position.mode = mode
    }

    private func show(_ mode: NewCalendarMode, on date: Date) {
        clearSelection()
        position.mode = mode
        position.date = date
        if mode == .day { position.selection = .nextLecture }
    }

    private func movePeriod(_ offset: Int, now: Date) {
        let anchor = position.anchor(now: now)
        let first = calendar.dateInterval(of: position.mode.component, for: anchor)?.start ?? anchor
        guard let date = calendar.date(byAdding: position.mode.component, value: offset, to: first) else { return }
        show(position.mode, on: date)
    }

    private func goToToday(_ now: Date) {
        navigation.cancelScheduledEventOpening()
        position.date = now
        position.selection = .nextLecture
        position.scrollToSelection += 1
    }
}
