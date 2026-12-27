import LaerCore
import SwiftUI

/// Events grouped by day, in the user's calendar and time zone.
struct EventList: View {
    let events: [CalendarEvent]
    let state: CollectionState
    var showsLocation = true
    /// Inside a course: an event named after the course says nothing new, so its location leads.
    var courseNames: [String] = []
    /// What clicking an event does, or nil when it opens nothing.
    var action: (CalendarEvent) -> (() -> Void)? = { _ in nil }

    var body: some View {
        let groups = days
        FreshnessLine(state: state)
        if events.isEmpty {
            EmptyState(state: state, empty: "No events in this period")
        }
        ForEach(groups, id: \.day) { group in
            SectionHeader(title: group.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                // The header's own 20 pt leads the first group; later groups get 24.
                .padding(.top, group.day == groups.first?.day ? 0 : Space.s4)
            // Row text starts on the day heading's edge; the rows reach 8pt into the gutter.
            ForEach(group.events) { event in
                EventRow(event: event, showsLocation: showsLocation, courseNames: courseNames, action: action(event))
                    .environment(\.rowDividerHidden, event.id == group.events.last?.id)
                    .padding(.horizontal, -Space.s8)
            }
        }
    }

    private var days: [(day: Date, events: [CalendarEvent])] {
        let calendar = Calendar.current
        let dated = events.filter { $0.fromDate != nil }
        let grouped = Dictionary(grouping: dated) { calendar.startOfDay(for: $0.fromDate!) }
        return grouped.keys.sorted().map { day in
            (day, grouped[day]!.sorted { ($0.fromDate ?? .distantPast) < ($1.fromDate ?? .distantPast) })
        }
    }
}

private struct EventRow: View {
    let event: CalendarEvent
    let showsLocation: Bool
    var courseNames: [String] = []
    var action: (() -> Void)?

    private var title: String { CourseEventText.title(event, courseNames: courseNames) }

    /// The location as a second line, unless it is already the title.
    private var locationLine: String? {
        guard let location = event.displayLocation, !location.isEmpty, location != title else { return nil }
        return showsLocation || !courseNames.isEmpty ? location : nil
    }

    var body: some View {
        if let action {
            RowButton(action: action) { content }
                .accessibilityElement(children: .combine)
        } else {
            content
                .plainRow()
                .accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
            // As wide as the widest range in this locale, so 12-hour times stay on one line
            // and every title starts at the same edge.
            ZStack(alignment: .leading) {
                Text(CourseEventText.widestRange).hidden()
                Text(timeText)
            }
            .font(Type.t12)
            .foregroundStyle(Color.textMuted)
            .monospacedDigit()
            .lineLimit(2)
            .fixedSize()
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(2)
                if let location = locationLine {
                    Text(location)
                        .font(Type.t11)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
                if let text = event.eventDescription, !text.isEmpty {
                    Text(RichTextCache.preview(text))
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var timeText: String { CourseEventText.time(event) }
}

/// How an event reads in a course's list, shared by the classic and the redesigned course Calendar.
enum CourseEventText {
    /// The event's own title, or, when that only repeats the course, its location or "Class".
    static func title(_ event: CalendarEvent, courseNames: [String]) -> String {
        let own = event.title ?? ""
        let repeatsCourse = courseNames.contains { own.compare($0, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        guard !courseNames.isEmpty, own.isEmpty || repeatsCourse else {
            return own.isEmpty ? String(localized: "Untitled event") : own
        }
        if let location = event.displayLocation, !location.isEmpty { return location }
        return String(localized: "Class")
    }

    /// The widest time range in this locale, for a time column that keeps every title on one edge.
    static let widestRange: String = {
        let day = Calendar.current.startOfDay(for: Date())
        let start = day.addingTimeInterval(22 * 3600 + 45 * 60)
        return StudyDates.timeRange(start, start.addingTimeInterval(3600))
    }()

    /// The start and end time, the start alone, or "All day". An event that ends on a later day names that day on a
    /// second line, and whole days give their dates.
    static func time(_ event: CalendarEvent) -> String {
        guard let start = event.fromDate else { return "" }
        guard let end = event.toDate, end > start else {
            return StudyDates.time(start)
        }
        if Calendar.current.isDate(start, inSameDayAs: end),
           Calendar.current.dateComponents([.hour, .minute], from: start, to: end).hour ?? 0 >= 23 {
            return "All day"
        }
        let calendar = Calendar.current
        // Midnight ends the day before it.
        let lastDay = calendar.startOfDay(for: end) == end ? end.addingTimeInterval(-1) : end
        if start == calendar.startOfDay(for: start), lastDay != end {
            return calendar.isDate(start, inSameDayAs: lastDay) ? "All day" : StudyDates.weekRange(start, lastDay)
        }
        guard calendar.isDate(start, inSameDayAs: lastDay) else {
            return "\(StudyDates.time(start))–\n\(end.formatted(.dateTime.day().month(.abbreviated))) \(StudyDates.time(end))"
        }
        return StudyDates.timeRange(start, end)
    }
}

/// A course's events for the coming weeks.
struct CourseCalendarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    private let courseId: Int
    @State private var loader: CollectionLoader<CalendarEvent>
    private let courseNames: [String]

    init(course: Course) {
        let courseId = course.courseId
        self.courseId = courseId
        courseNames = [course.shortTitle, course.displayTitle, course.title].compactMap { $0 }
        _loader = State(initialValue: CollectionLoader(.courseCalendar(courseId: courseId)))
    }

    var body: some View {
        PageScroll(spacing: 0, lazy: true) {
            EventList(events: loader.records, state: loader.state, showsLocation: false, courseNames: courseNames) { event in
                { Task { await navigation.openScheduledEvent(event, courseId: courseId) } }
            }
        }
        .dividedRows()
        .task {
            async let events: Void = loader.load(using: model)
            async let plans: Void = model.loadPlans(courseId: courseId)
            _ = await (events, plans)
        }
        .courseRefresh { await loader.refresh(using: model) }
    }
}

/// The signed-in person's calendar as a week grid, one block per event.
struct PersonalCalendarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var weekStart = WeekSchedule.defaultWeek()
    @State private var mode: CalendarMode = .week
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())

    private var request: ScheduleWeeks.Request {
        ScheduleWeeks.Request(weekContaining: weekStart, model: model)
    }

    var body: some View {
        let target = request
        let week = model.scheduleWeeks.week(target, on: .calendar, including: navigation.selectedCalendarEvent)
        let isDay = mode == .day
        let days = week.visibleDays(on: .calendar, selectedDay: isDay ? selectedDay : nil)
        let isLoading = week.state.phase == .loading
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: week.title(for: days, isDay: isDay)) {
                HStack(spacing: Space.s8) {
                    if isLoading, !week.hasResult { Spinner() }
                    SectionTabs(
                        selection: Binding(get: { mode }, set: {
                            navigation.cancelScheduledEventOpening()
                            mode = $0
                        }),
                        items: CalendarMode.allCases.map { ($0, $0.label, $0.symbol) },
                        identifier: { "calendar.mode.\($0.rawValue)" }
                    )
                    CalendarNavigation(
                        isWeek: mode == .week,
                        previous: { shift(-1) }, today: { goToToday() }, next: { shift(1) }
                    )
                }
            }
            .padding(.leading, Space.page)
            .padding(.trailing, Space.page)
            .padding(.top, Space.page)
            if case .failed(let message) = week.state.phase {
                HStack(spacing: Space.s8) {
                    ErrorLine(message)
                    TextButton("Retry") { Task { await load(request) } }
                }
                .padding(.horizontal, Space.page)
            } else if week.state.isIncomplete {
                Text("Partial week")
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .padding(.horizontal, Space.page)
            }
            WeekGrid(
                days: days, showsHeader: mode == .week,
                selectedEventID: navigation.selectedCalendarEvent?.id,
                selectionArrival: navigation.searchArrival
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Calendar")
        .accessibilityIdentifier("screen.calendar")
        .onChange(of: mode) { _, mode in
            if mode == .day { weekStart = ScheduleWeek.start(of: selectedDay) }
        }
        .task(id: target) { await load(target) }
        .task(id: navigation.searchArrival?.uuidString ?? navigation.searchTarget?.id) {
            guard let date = navigation.selectedCalendarEvent?.fromDate else { return }
            mode = .week
            selectedDay = Calendar.current.startOfDay(for: date)
            weekStart = ScheduleWeek.start(of: date)
        }
        .refreshAction { await load(request) }
    }

    private func load(_ target: ScheduleWeeks.Request) async {
        await model.scheduleWeeks.load(target, on: .calendar, using: model)
    }

    private func shift(_ steps: Int) {
        navigation.cancelScheduledEventOpening()
        let calendar = Calendar.current
        if mode == .day {
            selectedDay = calendar.date(byAdding: .day, value: steps, to: selectedDay) ?? selectedDay
            let week = ScheduleWeek.start(of: selectedDay)
            if week != weekStart { weekStart = week }
        } else {
            weekStart = calendar.date(byAdding: .weekOfYear, value: steps, to: weekStart) ?? weekStart
            selectedDay = weekStart
        }
    }

    private func goToToday() {
        navigation.cancelScheduledEventOpening()
        let today = ScheduleWeek.today(now: Date(), calendar: .current)
        selectedDay = today.day
        weekStart = today.week
    }
}

extension View {
    /// Only the schedule clock observes minute ticks. The surrounding page updates on rollover.
    func onDefaultScheduleWeekChange(_ action: @escaping (Date) -> Void) -> some View {
        background {
            TimelineView(.everyMinute) { context in
                Color.clear
                    .onChange(of: WeekSchedule.defaultWeek(now: context.date), initial: true) { _, week in action(week) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private enum CalendarMode: String, CaseIterable {
    case day, week
    var label: String { self == .day ? "Day" : "Week" }
    var symbol: String { self == .day ? Symbol.calendarDay : Symbol.plan }
}

/// Previous, Today and Next as plain buttons with no track, so they don't read as a second segmented control.
private struct CalendarNavigation: View {
    let isWeek: Bool
    let previous: () -> Void
    let today: () -> Void
    let next: () -> Void
    @State private var isHoveringToday = false

    var body: some View {
        HStack(spacing: 0) {
            IconButton(Symbol.back, label: isWeek ? "Previous week" : "Previous day", action: previous)
            // Always enabled so it reads as a button; on this week it simply stays put.
            Button(action: today) {
                Text("Today")
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                    .padding(.horizontal, Space.s8)
                    .frame(height: Size.controlSmall)
                    .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(isHoveringToday ? Color.hover : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(FocusRingButtonStyle())
            .focusEffectDisabled()
            .onHover { isHoveringToday = $0 }
            .help("Go to today")
            IconButton(Symbol.disclosure, label: isWeek ? "Next week" : "Next day", action: next)
        }
        .fixedSize()
    }
}

/// Seven columns of hours with events placed by time. All-day events sit in a strip above.
private struct WeekGrid: View {
    let days: [ScheduleDay]
    /// The day names row; the single-day view leaves it out, since the page title says the day.
    var showsHeader = true
    var selectedEventID: Int?
    var selectionArrival: UUID?

    private var scrollTarget: ScrollTarget? {
        guard let selectedEventID,
              let block = days.lazy.flatMap(\.blocks).first(where: { $0.event.eventId == selectedEventID })
        else { return nil }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: block.start)
        return ScrollTarget(
            day: day,
            hour: block.isAllDay ? nil : Int(WeekSchedule.hour(of: block.start, on: day, calendar: calendar)),
            arrival: selectionArrival
        )
    }

    private struct ScrollTarget: Equatable {
        var day: Date
        var hour: Int?
        var arrival: UUID?
    }

    /// Hour rows are sized to the available height in Calendar.
    private let hourHeightRange: ClosedRange<CGFloat> = 58...64
    private var headerHeight: CGFloat { showsHeader ? 32 : 0 }
    private let gutter: CGFloat = 50
    /// Narrower than this and a block's words break mid-word; the grid scrolls sideways instead.
    private let minColumn: CGFloat = 64

    private var minimumWidth: CGFloat { gutter + minColumn * CGFloat(max(days.count, 1)) }

    var body: some View {
        let hours = WeekSchedule.hours(for: days)
        GeometryReader { proxy in
            let width = max(proxy.size.width, minimumWidth)
            let strip = allDayLayout(width: width)
            let viewport = proxy.size.height - headerHeight - strip.height - Space.s8 - (strip.spans.isEmpty ? 2 : 3)
            let row = (viewport / CGFloat(hours.count - 1)).rounded(.down)
            let hourHeight = min(max(row, hourHeightRange.lowerBound), hourHeightRange.upperBound)
            grid(width: width, strip: strip, hours: hours, hourHeight: hourHeight)
        }
    }

    private func grid(width: CGFloat, strip: AllDayLayout, hours: ClosedRange<Int>, hourHeight: CGFloat) -> some View {
        let target = scrollTarget
        return ScrollViewReader { week in
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    rule
                    if showsHeader {
                        header
                        rule
                    }
                    if !strip.spans.isEmpty {
                        allDayStrip(strip)
                        rule
                    }
                    ScrollViewReader { day in
                        ScrollView(.vertical) {
                            timeRows(hours: hours, hourHeight: hourHeight)
                        }
                        .contentMargins(.top, Space.s8, for: .scrollContent)
                        .task(id: target) {
                            if let hour = target?.hour { day.scrollTo(hour, anchor: .center) }
                        }
                    }
                }
                .background(alignment: .top) { columnBackdrop.padding(.top, 1) }
                .frame(width: width)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .task(id: target) {
                if showsHeader, let day = target?.day { week.scrollTo(day, anchor: .center) }
            }
        }
    }

    private func timeRows(hours: ClosedRange<Int>, hourHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            hourLabels(hours: hours, hourHeight: hourHeight)
            ForEach(days) { day in
                DayColumn(day: day, hours: hours, hourHeight: hourHeight, usesSharedHourLabels: days.count > 1)
            }
        }
    }

    /// One line at each day's leading edge and a closing one after the last; today's column is tinted.
    private var columnBackdrop: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter)
            ForEach(days) { day in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Calendar.current.isDateInToday(day.date) ? Color.accent.opacity(0.05) : Color.clear)
                    Rectangle().fill(Color.border).frame(width: 1)
                }
                .overlay(alignment: .trailing) {
                    if day.id == days.last?.id { Rectangle().fill(Color.border).frame(width: 1) }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    /// A hairline across the whole grid, gutter included.
    private var rule: some View {
        Rectangle().fill(Color.border).frame(height: 1).accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(days) { day in
                let isToday = Calendar.current.isDateInToday(day.date)
                let labels = ScheduleWeek.dayLabels(day)
                HStack(spacing: Space.s4) {
                    Text(labels.weekday)
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                    Text(labels.number)
                        .font(isToday ? Type.t13.weight(.semibold) : Type.t13)
                        .foregroundStyle(isToday ? Color.onAccent : Color.text)
                        .monospacedDigit()
                        .frame(minWidth: 22, minHeight: 22)
                        .background(Circle().fill(isToday ? Color.accentFill : Color.clear))
                }
                .padding(.leading, days.count == 1 ? Space.s8 : 0)
                .frame(maxWidth: .infinity, minHeight: headerHeight, alignment: days.count == 1 ? .leading : .center)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("calendar.day.\(Int(day.date.timeIntervalSince1970))")
                .id(day.date)
            }
        }
    }

    private struct AllDayLayout {
        var spans: [ScheduleWeek.AllDaySpan]
        var rows: Int
        var rowHeight: CGFloat
        /// The lane's height, with its bottom gap; zero when no all-day event is on.
        var height: CGFloat { spans.isEmpty ? 0 : CGFloat(rows) * rowHeight + Space.s2 }
    }

    private func allDayLayout(width: CGFloat) -> AllDayLayout {
        let spans = ScheduleWeek.allDaySpans(in: days)
        let rows = (spans.map(\.row).max() ?? 0) + 1
        let column = max(width - gutter, 1) / CGFloat(max(days.count, 1))
        // 30pt rows; 40pt when some title is too long for one line of its chip.
        let wraps = spans.contains { span in
            let chars = (span.block.event.title ?? "").count
            return CGFloat(chars) * 6.5 > column * CGFloat(span.last - span.first + 1) - 16
        }
        return AllDayLayout(spans: spans, rows: rows, rowHeight: wraps ? 40 : 30)
    }

    private func allDayStrip(_ layout: AllDayLayout) -> some View {
        let rowHeight = layout.rowHeight
        let laneHeight = CGFloat(layout.rows) * rowHeight
        return HStack(alignment: .top, spacing: 0) {
            Text("All day")
                .font(Type.t11)
                .foregroundStyle(Color.textMuted)
                .lineLimit(1)
                .padding(.trailing, Space.s6)
                .frame(width: gutter, height: laneHeight, alignment: .trailing)
            // Measured, so chips match the day columns below exactly.
            GeometryReader { grid in
                let col = grid.size.width / CGFloat(max(days.count, 1))
                ForEach(layout.spans) { span in
                    let count = CGFloat(span.last - span.first + 1)
                    EventBlock(block: span.block, compact: true)
                        .frame(width: max(col * count - Space.s8, 8), height: rowHeight - Space.s4)
                        .offset(x: col * CGFloat(span.first) + Space.s4, y: CGFloat(span.row) * rowHeight + Space.s2)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: laneHeight)
        }
        .padding(.bottom, Space.s2)
    }

    private func hourLabels(hours: ClosedRange<Int>, hourHeight: CGFloat) -> some View {
        let singleDay = days.count == 1 ? days.first?.date : nil
        return VStack(spacing: 0) {
            ForEach(Array(hours.dropLast()), id: \.self) { hour in
                Text(ScheduleWeek.hourText(hour, on: singleDay))
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .monospacedDigit()
                    .padding(.trailing, Space.s6)
                    .frame(width: gutter, height: hourHeight, alignment: .topTrailing)
                    .offset(y: -6)
            }
        }
        .frame(width: gutter)
        .accessibilityHidden(true)
    }
}

private struct DayColumn: View {
    let day: ScheduleDay
    let hours: ClosedRange<Int>
    let hourHeight: CGFloat
    let usesSharedHourLabels: Bool

    var body: some View {
        let timed = day.blocks.filter { !$0.isAllDay }
        let lanes = ScheduleWeek.lanes(timed)
        let height = CGFloat(hours.count - 1) * hourHeight
        let calendar = Calendar.current
        let dayEnd = calendar.dateInterval(of: .day, for: day.date)?.end
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(Array(hours.dropLast()), id: \.self) { hour in
                    let time = day.date.addingTimeInterval(Double(hour) * 3600)
                    let isInDay = dayEnd.map { time < $0 } ?? false
                    ZStack(alignment: .topTrailing) {
                        // The divider under the header already draws the top edge.
                        if isInDay && hour > hours.lowerBound {
                            Rectangle().fill(Color.border).frame(height: 1)
                        }
                        // A clock change can make this day's time differ from the shared gutter.
                        if isInDay && usesSharedHourLabels && ScheduleWeek.timeNeedsLabel(time, hour: hour, calendar: calendar) {
                            Text(StudyDates.time(time))
                                .font(Type.t11)
                                .foregroundStyle(Color.textMuted)
                                .monospacedDigit()
                                .padding(.trailing, Space.s6)
                                .padding(.top, Space.s2)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: hourHeight, maxHeight: hourHeight, alignment: .topTrailing)
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
            if Calendar.current.isDateInToday(day.date) {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.accent).frame(height: 1.5)
                        Circle().fill(Color.accent).frame(width: 7, height: 7).offset(x: -3)
                    }
                    .offset(y: offset(context.date) - 3.5)
                    .opacity(isVisible(context.date) ? 1 : 0)
                }
                .frame(height: height, alignment: .top)
                .allowsHitTesting(false)
                .zIndex(1)
            }
            GeometryReader { proxy in
                ForEach(timed) { block in
                    let lane = lanes[block.id] ?? (0, 1)
                    // Overlapping events cascade: each later one sits a step right and on top, so
                    // every block keeps most of the column and its words stay whole.
                    let step = min(Self.cascadeStep, (proxy.size.width - Space.s8) / CGFloat(lane.count + 1))
                    let inset = CGFloat(lane.index) * step
                    let blockHeight = max(offset(block.end) - offset(block.start) - 2, 18)
                    EventBlock(block: block, compact: false, height: blockHeight)
                        .frame(width: max(proxy.size.width - inset - Space.s8, 8), height: blockHeight, alignment: .topLeading)
                        .offset(x: inset + Space.s4, y: offset(block.start) + 1)
                }
            }
            .frame(height: height)
        }
        .frame(maxWidth: .infinity)
    }

    private func isVisible(_ date: Date) -> Bool {
        let y = offset(date)
        return y >= 0 && y <= CGFloat(hours.count - 1) * hourHeight
    }

    private func offset(_ date: Date) -> CGFloat {
        let hour = WeekSchedule.hour(of: date, on: day.date)
        return CGFloat(hour - Double(hours.lowerBound)) * hourHeight
    }

    static let cascadeStep: CGFloat = 18
}

struct EventBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var isShowingDetails = false
    let block: ScheduleBlock
    var compact = false
    var height: CGFloat?
    var timeLabel: String?
    var showsPlan = false

    var body: some View {
        let event = block.event
        let text = ScheduledEventText(event: event, courses: model.courses)
        let time = timeLabel ?? ScheduleWeek.timeLabel(for: block, as: .calendar)
        let planName = showsPlan ? model.plan(for: event, courseId: text.courseId)?.name?.nonEmpty : nil
        let availableHeight = height ?? .infinity
        let selected = model.selection == .calendar && navigation.searchTarget?.destination == .event(event.eventId)
        Button {
            navigation.selectScheduledEvent(event) { isShowingDetails = true }
        } label: {
            EventBlockText(
                title: text.heading,
                time: compact ? nil : time,
                room: compact || availableHeight < 46 ? nil : text.room,
                note: compact || availableHeight < 56 ? nil : text.title,
                plan: planName == text.title || planName == text.heading ? nil : planName,
                titleLines: !compact && availableHeight < 80 ? 1 : 2,
                noteLines: availableHeight < 80 ? 1 : 2
            )
            .frame(maxWidth: .infinity, maxHeight: height == nil ? nil : .infinity, alignment: .topLeading)
        }
        .buttonStyle(EventBlockStyle(tint: text.courseId.map(Color.course), isPast: block.end < Date(), isOpen: isShowingDetails || selected))
        .focusEffectDisabled()
        .clipped()
        .help([text.heading, text.title, text.room].compactMap { $0 }.joined(separator: "\n"))
        .contextMenu {
            Button("Show details") { isShowingDetails = true }
        }
        .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
            EventDetails(event: event)
        }
        .accessibilityLabel([text.heading, text.title, text.room, block.start.formatted(.dateTime.weekday(.wide).day().month()), time]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(text.courseId == nil ? "Shows details" : "Opens plan")
        .accessibilityIdentifier("calendar.event.\(event.eventId)")
    }
}

/// A calendar block's words, in one order wherever a block shows (Calendar and Home): the title,
/// then the time, then the room, then a note such as the plan it covers.
struct EventBlockText: View {
    let title: String
    var time: String?
    var room: String?
    var note: String?
    var plan: String?
    var titleLines = 2
    var noteLines = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Type.t12.weight(.semibold))
                .foregroundStyle(Color.text)
                .lineLimit(titleLines)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
            if let time {
                Text(time)
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            if let room {
                Text(room)
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(1)
            }
            ForEach([note, plan].compactMap { $0 }, id: \.self) { detail in
                Text(detail)
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(noteLines)
            }
        }
    }
}

/// A calendar block's chrome, the same in Calendar and on Home: the course's bar and wash, faded
/// once the event is over (its words keep full contrast), `hover` and `pressed` fills, and the
/// accent ring inside its edge under keyboard focus. `isOpen` edges it while its details show.
struct EventBlockStyle: ButtonStyle {
    let tint: Color?
    let isPast: Bool
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        EventBlockChrome(tint: tint, isPast: isPast, isOpen: isOpen, configuration: configuration)
    }
}

private struct EventBlockChrome: View {
    private static let barInset = Space.s2
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isFocused) private var isFocused
    @State private var isHovering = false
    let tint: Color?
    let isPast: Bool
    let isOpen: Bool
    let configuration: ButtonStyleConfiguration

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
        let fade = isPast ? 0.65 : 1
        configuration.label
            .padding(.leading, Space.s4 + (tint == nil ? 0 : Self.barInset + 3))
            .padding(.trailing, Space.s4)
            .padding(.vertical, Space.s2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(alignment: .leading) {
                if let tint {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(tint.opacity(fade))
                        .frame(width: 3)
                        .padding(.vertical, Self.barInset)
                        .padding(.leading, Self.barInset)
                }
            }
            // Opaque, with an edge in the column's colour, so a block on top of another reads as its own.
            .background(shape.fill(tint.map { $0.opacity((scheme == .light ? 0.16 : 0.22) * fade) } ?? Color.accentTint.opacity(fade)))
            .background(shape.fill(configuration.isPressed ? Color.pressed : isHovering ? Color.hover : Color.clear))
            .background(shape.fill(Color.stage))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.stage, lineWidth: 1))
            .overlay { if isOpen { shape.strokeBorder(tint ?? Color.accent, lineWidth: 2) } }
            .overlay { if isFocused { shape.strokeBorder(Color.accent, lineWidth: 2).allowsHitTesting(false) } }
            .contentShape(shape)
            .highlightOnHover { isHovering = $0 }
    }
}

struct EventDetails: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent

    /// "Tuesday 18 November, 8:00–9:30 AM", with both days when the event spans two.
    private static func when(_ start: Date, _ end: Date) -> String {
        let day = Date.FormatStyle.dateTime.weekday().day().month()
        if Calendar.current.isDate(start, inSameDayAs: end) {
            return "\(start.formatted(day)), \(StudyDates.timeRange(start, end))"
        }
        return "\(start.formatted(day)), \(StudyDates.time(start)) – \(end.formatted(day)), \(StudyDates.time(end))"
    }

    /// True when the course line would only repeat the title or room.
    private func repeats(_ course: Course) -> Bool {
        let known = [course.title, course.shortTitle, course.displayTitle].map { $0.lowercased() }
        return [event.title, event.displayLocation].compactMap { $0?.lowercased() }.contains { known.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            Text(event.title ?? "Untitled event")
                .font(Type.t13.weight(.semibold))
                .foregroundStyle(Color.text)
                .fixedSize(horizontal: false, vertical: true)
            if let start = event.fromDate {
                let end = max(event.toDate ?? start, start)
                Text(Self.when(start, end))
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
            }
            if let location = event.displayLocation, !location.isEmpty {
                Text(location).font(Type.t12).foregroundStyle(Color.textMuted)
            }
            if let id = event.courseId, let course = model.courses.first(where: { $0.courseId == id }),
               !repeats(course) {
                HStack(spacing: Space.s6) {
                    CourseDot(courseId: course.courseId)
                    Text(course.shortTitle).font(Type.t12).foregroundStyle(Color.textMuted).lineLimit(1)
                }
                .help(course.title)
                .accessibilityElement(children: .combine)
            }
            if let text = event.eventDescription, !text.isEmpty {
                RichTextView(html: text)
            }
        }
        .padding(Space.s12)
        .frame(width: 280, alignment: .leading)
    }
}
