import LaerCore
import SwiftUI

struct NewCalendarGridActions {
    let openDay: (Date) -> Void
    let openWeek: (Date) -> Void
    let selectEvent: (ScheduleBlock) -> Void
    let selectTask: (StudyTask) -> Void
    let openTask: (StudyTask) -> Void
    let clear: () -> Void
    let narrowDetails: Bool
    let eventDetails: (ScheduleBlock) -> AnyView
    let taskDetails: (StudyTask) -> AnyView
}

struct NewCalendarEventPresentation {
    let block: ScheduleBlock
    let course: ScheduledEventText
    let plan: PlanPreview?

    @MainActor init(_ block: ScheduleBlock, model: AppModel) {
        self.block = block
        course = ScheduledEventText(event: block.event, courses: model.courses)
        plan = Self.isLecture(block) ? model.plan(for: block.event, courseId: course.courseId) : nil
    }

    private static func eventKind(_ block: ScheduleBlock) -> String? {
        block.event.eventType?.lowercased()
    }

    static func isLecture(_ block: ScheduleBlock) -> Bool {
        let kind = eventKind(block)
        return !block.isAllDay && kind != "exam" && kind != "personal"
    }

    var symbol: String? {
        switch Self.eventKind(block) {
        case "personal": Symbol.person
        case "exam": Symbol.exam
        default: block.isAllDay && course.courseId == nil ? Symbol.plan : nil
        }
    }

    var heading: String {
        if Self.isLecture(block) { return course.heading }
        return block.event.title?.nonEmpty ?? course.heading
    }

    var title: String { plan?.name ?? block.event.title?.nonEmpty ?? course.heading }

    var isExam: Bool { Self.eventKind(block) == "exam" }

    var canOpenPlan: Bool { Self.isLecture(block) && course.courseId != nil }

    func timeAndRoom(calendar: Calendar, locale: Locale) -> String {
        [exactTime(calendar: calendar, locale: locale), course.room].compactMap { $0 }.joined(separator: " · ")
    }

    func exactTime(calendar: Calendar, locale: Locale) -> String {
        let start = realDate(block.event.fromDate) ?? block.start
        let end = realDate(block.event.toDate)
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let day = start.formatted(format.weekday(.abbreviated).day().month(.abbreviated))
        if block.isAllDay {
            if let end, let last = calendar.date(byAdding: .day, value: -1, to: end),
               !calendar.isDate(start, inSameDayAs: last) {
                return "\(day) – \(last.formatted(format.weekday(.abbreviated).day().month(.abbreviated)))"
            }
            return String(localized: "\(day) · All day")
        }
        guard let end, end > start else {
            return "\(day) · \(start.formatted(format.hour().minute()))"
        }
        let interval = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let dates = calendar.isDate(start, inSameDayAs: end)
            ? interval.hour().minute() : interval.weekday().day().month().hour().minute()
        let formatted = (start..<end).formatted(dates)
        return calendar.isDate(start, inSameDayAs: end) ? "\(day) · \(formatted)" : formatted
    }
}

struct NewCalendarDetailsModifier: ViewModifier {
    let showDetails: () -> Void

    func body(content: Content) -> some View {
        content
            .contextMenu { Button("Show details", action: showDetails) }
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers == .shift else { return .ignored }
                showDetails()
                return .handled
            }
            .accessibilityAction(named: Text("Show details"), showDetails)
    }
}

struct NewCalendarChip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @State private var showDetails = false

    enum Item {
        case event(ScheduleBlock)
        case task(StudyTask)
    }

    let item: Item
    let isSelected: Bool
    let actions: NewCalendarGridActions
    var showsTime = true
    var showsFill = false
    var keepsTitle = false
    var now: Date = .now

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    var body: some View {
        switch item {
        case .task(let task):
            let time = task.deadline?.formatted(format.hour().minute())
            let completed = StudyDates.isCompleted(task)
            chip(task.title, symbol: completed ? Symbol.saved : Symbol.task, time: time, courseID: task.courseId,
                 completed: completed, overdue: !completed && task.deadline.map { $0 < now } == true)
                .simultaneousGesture(TapGesture(count: 2).onEnded { actions.openTask(task) })
                .contextMenu {
                    Button("Open task") { actions.openTask(task) }
                }
                .popover(isPresented: $showDetails, arrowEdge: .trailing) {
                    actions.taskDetails(task).onExitCommand { showDetails = false }
                }
        case .event(let block):
            let event = NewCalendarEventPresentation(block, model: model)
            let time = block.isAllDay ? nil : block.start.formatted(format.hour().minute())
            chip(event.heading, symbol: event.symbol, time: time, courseID: event.course.courseId)
                .modifier(NewCalendarDetailsModifier(showDetails: activate))
                .popover(isPresented: $showDetails, arrowEdge: .trailing) {
                    actions.eventDetails(block).onExitCommand { showDetails = false }
                }
        }
    }

    private var format: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    private func activate() {
        let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation) {
            switch item {
            case .event(let block): actions.selectEvent(block)
            case .task(let task): actions.selectTask(task)
            }
            showDetails = actions.narrowDetails
        }
    }

    private func chip(
        _ title: String, symbol: String?, time: String?, courseID: Int?, completed: Bool = false, overdue: Bool = false
    ) -> some View {
        let colors = courseID.map { tokens.courseColors(for: $0) }
        let color = completed ? Color.success : overdue ? tokens.courseOverdue : (colors?.hue ?? tokens.cardMuted)
        let initials = symbol == nil && !showsFill && colors != nil ? NewHomeNames.initials(title, locale: locale) : nil
        return NewHomeButton(selected: isSelected, radius: 5, action: activate) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    marker(symbol, initials: initials, color: color)
                    Text(title).fixedSize()
                    if showsTime, let time { timeLabel(time, overdue: overdue) }
                }
                if showsFill || keepsTitle {
                    HStack(spacing: 4) {
                        marker(symbol, initials: initials, color: color)
                        Text(title).truncationMode(.tail)
                    }
                } else {
                    HStack(spacing: 4) {
                        marker(symbol, initials: initials, color: color)
                        if showsTime, let time { timeLabel(time, overdue: overdue) }
                    }
                    marker(symbol, initials: initials, color: color)
                }
            }
            .font(NewUITokens.font(.secondary, .medium))
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        }
        .background {
            if showsFill {
                RoundedRectangle(cornerRadius: 5).fill(tokens.eventBackground(.upcoming))
            }
        }
        .foregroundStyle(completed ? tokens.cardMuted : tokens.text)
        .accessibilityLabel([title, time].compactMap { $0 }.joined(separator: ", "))
        .help([title, time].compactMap { $0 }.joined(separator: " · "))
    }

    private func timeLabel(_ time: String, overdue: Bool) -> some View {
        Text(time)
            .fontWeight(overdue ? .semibold : .medium)
            .foregroundStyle(overdue ? tokens.courseOverdue : tokens.cardMuted)
            .fixedSize()
    }

    @ViewBuilder private func marker(_ symbol: String?, initials: String?, color: Color) -> some View {
        if let symbol {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        } else if let initials {
            Text(initials)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tokens.text)
                .padding(.horizontal, 3)
                .frame(minWidth: 18, minHeight: 16)
                .background(color.opacity(0.18), in: .rect(cornerRadius: 4))
                .accessibilityHidden(true)
        } else {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
        }
    }
}

struct NewCalendarDeadlineStrip: View {
    let days: [ScheduleDay]
    let widths: [CGFloat]
    let axis: CGFloat
    let deadlines: [Date: [StudyTask]]
    let selectedEvent: ScheduleBlock?
    let selectedTaskID: Int?
    let now: Date
    let actions: NewCalendarGridActions

    static let rowHeight: CGFloat = 25
    static let shownRows = 2
    static let height = CGFloat(shownRows + 1) * rowHeight

    var body: some View {
        let spans = ScheduleWeek.allDaySpans(in: days)
        let rows = spans.map(\.row).max().map { $0 + 1 } ?? 0
        if let day = days.first, days.count == 1, let width = widths.first {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(spans) { span in eventChip(span.block) }
                        ForEach(deadlines[day.date] ?? []) { task in taskChip(task).id(task.id) }
                    }
                    .padding(.horizontal, 2)
                }
                .onChange(of: selectedTaskID, initial: true) { _, task in
                    if let task { proxy.scrollTo(task, anchor: .center) }
                }
            }
            .frame(width: width)
            .padding(.leading, axis + 4)
            .frame(height: Self.height)
        } else {
            ZStack(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 4) {
                    Color.clear.frame(width: axis)
                    ForEach(days.indices, id: \.self) { index in
                        dayTasks(for: index, spans: spans, allDayRows: rows)
                            .frame(width: widths[index])
                    }
                }
                ForEach(spans.filter { $0.row < Self.shownRows }) { span in
                    let width = widths[span.first...span.last].reduce(0, +) + CGFloat(span.last - span.first) * 4
                    eventChip(span.block)
                        .padding(.horizontal, 2)
                        .frame(width: width)
                        .offset(x: axis + 4 + widths.prefix(span.first).reduce(0, +) + CGFloat(span.first) * 4,
                                y: CGFloat(span.row) * Self.rowHeight)
                }
            }
            .frame(height: Self.height, alignment: .topLeading)
        }
    }

    private func dayTasks(for index: Int, spans: [ScheduleWeek.AllDaySpan], allDayRows: Int) -> some View {
        let day = days[index]
        let tasks = deadlines[day.date] ?? []
        let occupied = spans.filter { ($0.first...$0.last).contains(index) }
        let visible = min(Self.shownRows, allDayRows)
        let shown = max(0, Self.shownRows - visible)
        let hidden = max(0, tasks.count - shown) + occupied.count { $0.row >= Self.shownRows }
        return VStack(spacing: 1) {
            ForEach(tasks.prefix(shown)) { task in taskChip(task) }
            if hidden > 0 {
                NewCalendarMore(count: hidden) { actions.openDay(day.date) }
            }
        }
        .padding(.top, CGFloat(visible) * Self.rowHeight)
        .padding(.horizontal, 2)
    }

    private func eventChip(_ block: ScheduleBlock) -> some View {
        NewCalendarChip(item: .event(block), isSelected: selectedEvent?.event.id == block.event.id,
                        actions: actions, showsTime: false, showsFill: true)
    }

    private func taskChip(_ task: StudyTask) -> some View {
        NewCalendarChip(item: .task(task), isSelected: selectedTaskID == task.id,
                        actions: actions, keepsTitle: true, now: now)
    }
}

struct NewCalendarMore: View {
    @Environment(\.colorScheme) private var scheme
    let count: Int
    let action: () -> Void

    var body: some View {
        NewHomeButton(radius: 5, action: action) {
            Text("\(count) more")
                .font(NewUITokens.font(.secondary, .medium))
                .foregroundStyle(NewUITokens(scheme: scheme).cardMuted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }
}
