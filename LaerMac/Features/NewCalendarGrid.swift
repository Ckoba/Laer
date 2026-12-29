import LaerCore
import SwiftUI

/// The one item whose details popover is open. It lives in `NewCalendarPosition`, above every chip, so Esc
/// anywhere in the calendar closes it and a chip that is rebuilt cannot leave its popover orphaned.
enum NewCalendarDetails: Equatable {
    case event(String)
    case task(Int)
}

struct NewCalendarGridActions {
    /// The open details popover; a chip presents its own when this names it.
    let details: Binding<NewCalendarDetails?>
    let openDay: (Date) -> Void
    let openWeek: (Date) -> Void
    let selectEvent: (ScheduleBlock) -> Void
    let selectTask: (StudyTask) -> Void
    let openTask: (StudyTask) -> Void
    let clear: () -> Void
    let eventDetails: (ScheduleBlock) -> AnyView
    let taskDetails: (StudyTask) -> AnyView
}

struct NewCalendarEventPresentation {
    let block: ScheduleBlock
    let course: ScheduledEventText
    let plan: PlanPreview?

    @MainActor init(_ block: ScheduleBlock, model: AppModel) {
        self.block = block
        course = ScheduledEventText(event: block.event, courses: model.account?.courses.all ?? [])
        plan = Self.isLecture(block) ? model.account?.content.plan(for: block.event, courseId: course.courseId) : nil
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

    func timeAndRoom(calendar: Calendar, locale: Locale, now: Date = .now) -> String {
        [exactTime(calendar: calendar, locale: locale, now: now), course.room].compactMap { $0 }.joined(separator: " · ")
    }

    /// The event's day and from–to time, its year named only outside the current one (as every calendar title).
    func exactTime(calendar: Calendar, locale: Locale, now: Date = .now) -> String {
        let start = realDate(block.event.fromDate) ?? block.start
        let end = realDate(block.event.toDate)
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let day = NewCalendarMonth.day(start, now: now, style: format, calendar: calendar)
        if block.isAllDay {
            if let end, let last = calendar.date(byAdding: .day, value: -1, to: end),
               !calendar.isDate(start, inSameDayAs: last) {
                return "\(day) – \(NewCalendarMonth.day(last, now: now, style: format, calendar: calendar))"
            }
            return String(localized: "\(day) · All day")
        }
        guard let end, end > start else {
            return "\(day) · \(start.formatted(format.hour().minute()))"
        }
        // Same day: the day, then the range through the one shared clock format (the interval formatter
        // ignores a customised time separator and writes AM/PM once, so it would disagree with the blocks).
        if calendar.isDate(start, inSameDayAs: end) {
            return "\(day) · \(StudyDates.timeRange(start, end, calendar: calendar, locale: locale))"
        }
        let interval = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let thisYear = [start, end].allSatisfy { calendar.isDate($0, equalTo: now, toGranularity: .year) }
        let days = thisYear ? interval.weekday().day().month() : interval.weekday().day().month().year()
        return (start..<end).formatted(days.hour().minute())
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

/// How every timed lecture chip in a month is written: the course's name beside its time, cut at its end
/// where it must be, when every one of them can show at least a readable start; otherwise the course's
/// initials for all of them. Chosen once for the month, so one cell never shows a name above initials, and
/// a cut name always says enough to tell courses apart (council, 16 Dec 2026).
enum NewCalendarChipForm: Equatable {
    case name, initials

    /// The bar, its gap, the gap before the time and the chip's own padding, plus a point of slack.
    static let chrome: CGFloat = 3 + 4 + 4 + 8 + 1
    /// Letters a cut name keeps at the least: five ("Physi…") told the council no more than initials.
    static let readableLetters = 8

    static func choose(
        _ lectures: [(title: String, time: String)], cellWidth: CGFloat, measure: (String) -> CGFloat
    ) -> Self {
        lectures.allSatisfy { chrome + measure(shortest($0.title)) + measure($0.time) <= cellWidth } ? .name : .initials
    }

    /// The least of a name a chip shows in the name form: the whole name, or its start and an ellipsis.
    static func shortest(_ title: String) -> String {
        title.count <= readableLetters + 1 ? title : String(title.prefix(readableLetters)) + "…"
    }

    /// A chip's text is secondary size, medium weight.
    static func chipTextWidth(_ text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NewUITokens.TextSize.secondary.rawValue, weight: .medium)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

struct NewCalendarChip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    enum Item {
        case event(ScheduleBlock)
        case task(StudyTask)

        var focusID: String {
            switch self {
            case .event(let block): "event/\(block.id)"
            case .task(let task): "task/\(task.id)"
            }
        }
    }

    let item: Item
    let isSelected: Bool
    let actions: NewCalendarGridActions
    var showsTime = true
    var showsFill = false
    /// Month's one form for every timed lecture chip; nil lets each chip use its name where it fits.
    var lectureForm: NewCalendarChipForm?
    var now: Date = .now
    /// Set where the arrow keys move between chips.
    var focus: FocusState<String?>.Binding?

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }

    private var key: NewCalendarDetails {
        switch item {
        case .event(let block): .event(block.id)
        case .task(let task): .task(task.id)
        }
    }

    private var showDetails: Binding<Bool> {
        // Closing it returns the keyboard to the chip it came from.
        actions.details.isPresented(key, onClose: { focus?.wrappedValue = item.focusID })
    }

    var body: some View {
        switch item {
        case .task(let task):
            let time = task.deadline?.formatted(format.hour().minute())
            let completed = task.isFinished
            let overdue = !completed && task.deadline.map { $0 < now } == true
            // A deadline's chip has no course initials, so where it is narrow its title stays rather than its time.
            chip(task.title, symbol: completed ? Symbol.saved : Symbol.task, time: time, courseID: task.courseId,
                 completed: completed, overdue: overdue, keepsTitle: true,
                 spokenTime: overdue ? task.deadline.map {
                     NewHomeNotification.dueLine($0, overdue: true, now: now, calendar: calendar, locale: locale)
                 } : nil)
                .simultaneousGesture(TapGesture(count: 2).onEnded { actions.openTask(task) })
                .contextMenu {
                    Button("Open task") { actions.openTask(task) }
                }
                .popover(isPresented: showDetails, arrowEdge: .trailing) {
                    actions.taskDetails(task).onExitCommand(perform: closeDetails)
                }
        case .event(let block):
            let event = NewCalendarEventPresentation(block, model: model)
            let time = block.isAllDay ? nil : block.start.formatted(format.hour().minute())
            chip(event.heading, symbol: event.symbol, time: time, courseID: event.course.courseId,
                 past: !showsFill && !block.isAllDay && block.end <= now,
                 spokenTime: OwnExamDay.isOwn(block.event) ? String(localized: "Added by you") : nil)
                .modifier(NewCalendarDetailsModifier(showDetails: activate))
                .popover(isPresented: showDetails, arrowEdge: .trailing) {
                    actions.eventDetails(block).onExitCommand(perform: closeDetails)
                }
        }
    }

    private var format: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    private func closeDetails() {
        actions.details.wrappedValue = nil
        focus?.wrappedValue = item.focusID
    }

    private func activate() {
        let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation) {
            switch item {
            case .event(let block): actions.selectEvent(block)
            case .task(let task): actions.selectTask(task)
            }
            actions.details.wrappedValue = key
        }
    }

    private func chip(
        _ title: String, symbol: String?, time: String?, courseID: Int?, past: Bool = false, completed: Bool = false, overdue: Bool = false,
        keepsTitle: Bool = false, spokenTime: String? = nil
    ) -> some View {
        let colors = courseID.map { tokens.courseColors(for: $0) }
        let color = completed ? Color.success : overdue ? tokens.courseOverdue : (colors?.hue ?? tokens.cardMuted)
        let initials = symbol == nil && !showsFill && colors != nil ? NewHomeNames.initials(title, locale: locale) : nil
        return NewHomeButton(selected: isSelected, keyboardFocused: focus?.wrappedValue == item.focusID, shaped: showsFill, radius: 5,
                             itemFocus: focus.map { ($0, item.focusID) }, takesKeyboard: focus != nil, action: activate) {
            ViewThatFits(in: .horizontal) {
                // Overdue is said in words where the chip is wide enough (Day), then only by the red time.
                if overdue, showsTime, let time {
                    HStack(spacing: 4) {
                        marker(symbol, initials: initials, color: color)
                        Text(title).fixedSize()
                        timeLabel(Self.overdueTime(time), overdue: true)
                    }
                }
                // The course's name, with a plain bar for its colour: the initials say the same thing twice.
                // Month decides once for every timed lecture (`lectureForm`), so a name never sits above initials;
                // its name form is the one below, with every time on the trailing edge.
                if initials == nil || lectureForm == nil {
                    HStack(spacing: 4) {
                        marker(symbol, initials: nil, color: color)
                        Text(title).fixedSize()
                        if showsTime, let time { timeLabel(time, overdue: overdue) }
                    }
                }
                // Month's name form: the name, cut at its end where needed, and the time on the trailing edge, so the
                // times of a day line up as in macOS Calendar; `lectureForm` has checked that every lecture keeps a
                // readable start at this width.
                if initials != nil, lectureForm == .name, showsTime, let time {
                    HStack(spacing: 4) {
                        marker(symbol, initials: nil, color: color)
                        Text(title).truncationMode(.tail)
                            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                        timeLabel(time, overdue: overdue)
                    }
                }
                HStack(spacing: 4) {
                    marker(symbol, initials: initials, color: color)
                    if showsFill || keepsTitle {
                        truncatedTitle(title)
                    } else if showsTime, let time {
                        timeLabel(time, overdue: overdue)
                    }
                }
                // Too narrow for that, the marker alone stands for the title, as a timed block's
                // initials do; the label and tooltip still carry the title (lead, 10 Dec 2026).
                marker(symbol, initials: initials, color: color)
            }
            .font(NewUITokens.font(.secondary, .medium))
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        }
        .background {
            if showsFill {
                RoundedRectangle(cornerRadius: 5).fill(NewScheduleBlockLook(tokens: tokens, state: .upcoming).fill)
            }
        }
        .foregroundStyle(completed || past ? tokens.cardMuted : tokens.text)
        .accessibilityLabel([title, spokenTime ?? time].compactMap { $0 }.joined(separator: ", "))
        .help([title, spokenTime ?? time].compactMap { $0 }.joined(separator: " · "))
    }

    /// The time of an overdue deadline with its status said, as the inspector and the bell word it.
    static func overdueTime(_ time: String) -> String { String(localized: "Overdue · \(time)") }

    /// The title cut at its end, offered only where it can still say something: its first word whole, or five
    /// letters of a longer one ("Vocabul…" stays; "St…" does not). The hidden text sets the ideal width, so
    /// `ViewThatFits` passes over the title below it.
    private func truncatedTitle(_ title: String) -> some View {
        let firstWord = title.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? title
        let shortest = String(firstWord.prefix(5))
        return ZStack(alignment: .leading) {
            Text(shortest.count < title.count ? shortest + "…" : shortest).fixedSize().hidden()
            Text(title).truncationMode(.tail)
                .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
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
                .font(.system(size: GlyphSize.micro, weight: .semibold))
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
            // The bar of a week's block, at a line's height.
            Capsule().fill(color).frame(width: 3, height: 13).accessibilityHidden(true)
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

    /// Week sizes the strip to the rows its days use (none when empty), so hours start right under the date
    /// labels; Day takes up to the full strip, which scrolls.
    static func height(days: [ScheduleDay], deadlines: [Date: [StudyTask]]) -> CGFloat {
        if days.count == 1 {
            let rows = days[0].blocks.count(where: \.isAllDay) + (deadlines[days[0].date]?.count ?? 0)
            return CGFloat(min(rows, shownRows + 1)) * rowHeight
        }
        let spans = ScheduleWeek.allDaySpans(in: days)
        let allDay = allDayRows(spans)
        var needed = allDay
        for (index, day) in days.enumerated() {
            let tasks = deadlines[day.date]?.count ?? 0
            needed = max(needed, hidden(on: index, tasks: tasks, spans: spans) > 0 ? shownRows + 1 : allDay + tasks)
        }
        return CGFloat(needed) * rowHeight
    }

    /// The shown rows that all-day events take in Week; deadlines get the rest.
    private static func allDayRows(_ spans: [ScheduleWeek.AllDaySpan]) -> Int {
        min(shownRows, spans.map { $0.row + 1 }.max() ?? 0)
    }

    /// How many of a day's deadlines and all-day events Week has no row for.
    private static func hidden(on index: Int, tasks: Int, spans: [ScheduleWeek.AllDaySpan]) -> Int {
        max(0, tasks - (shownRows - allDayRows(spans)))
            + spans.count { $0.row >= shownRows && ($0.first...$0.last).contains(index) }
    }

    var body: some View {
        let spans = ScheduleWeek.allDaySpans(in: days)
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
            .frame(height: Self.height(days: days, deadlines: deadlines))
        } else {
            ZStack(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 4) {
                    Color.clear.frame(width: axis)
                    ForEach(days.indices, id: \.self) { index in
                        dayTasks(for: index, spans: spans)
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
            .frame(height: Self.height(days: days, deadlines: deadlines), alignment: .topLeading)
        }
    }

    private func dayTasks(for index: Int, spans: [ScheduleWeek.AllDaySpan]) -> some View {
        let day = days[index]
        let tasks = deadlines[day.date] ?? []
        let allDay = Self.allDayRows(spans)
        let hidden = Self.hidden(on: index, tasks: tasks.count, spans: spans)
        return VStack(spacing: 1) {
            ForEach(tasks.prefix(Self.shownRows - allDay)) { task in taskChip(task) }
            if hidden > 0 {
                NewCalendarMore(count: hidden) { actions.openDay(day.date) }
            }
        }
        .padding(.top, CGFloat(allDay) * Self.rowHeight)
        .padding(.horizontal, 2)
    }

    private func eventChip(_ block: ScheduleBlock) -> some View {
        NewCalendarChip(item: .event(block), isSelected: selectedEvent?.event.id == block.event.id,
                        actions: actions, showsTime: false, showsFill: true)
    }

    private func taskChip(_ task: StudyTask) -> some View {
        NewCalendarChip(item: .task(task), isSelected: selectedTaskID == task.id,
                        actions: actions, now: now)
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
                .padding(.horizontal, 4)
                .frame(minHeight: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Binding where Value == NewCalendarDetails? {
    /// Whether `item`'s details are open. Closing it clears the state only while it still names `item`, so
    /// the dismissal of one popover never closes the one just opened for another chip. `onClose` runs only
    /// when this closes `item`.
    func isPresented(_ item: NewCalendarDetails, onClose: (() -> Void)? = nil) -> Binding<Bool> {
        Binding<Bool>(
            get: { wrappedValue == item },
            set: {
                if !$0, wrappedValue == item {
                    wrappedValue = nil
                    onClose?()
                } else if $0 {
                    wrappedValue = item
                }
            }
        )
    }
}
