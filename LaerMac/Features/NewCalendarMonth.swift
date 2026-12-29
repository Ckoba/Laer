import LaerCore
import SwiftUI

struct NewCalendarMonth: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(AppModel.self) private var model
    @FocusState private var focused: String?

    let weeks: [ScheduleWeek]
    let anchor: Date
    let now: Date
    let deadlines: [Date: [StudyTask]]
    let width: CGFloat
    let height: CGFloat
    let selected: NewCalendarPosition.Selection
    let actions: NewCalendarGridActions
    let navigation: NewHomeSchedule.WeekControls
    let isToday: Bool
    /// The view switch and What's due, in the heading's row when there is room.
    var accessory: AnyView?

    private let axis: CGFloat = 44
    private let gap: CGFloat = 4
    /// Week's and Day's inset, so the heading and the controls stay put between them.
    private let inset: CGFloat = 10
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var format: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    var body: some View {
        let minimumWidth = axis + 7 * 42 + 7 * gap + inset * 2
        let track = max(42, (max(width, minimumWidth) - axis - 7 * gap - inset * 2) / 7)
        // Room for an all-day chip, an exam and "more" where a day has all three. A second all-day event is under "more".
        let minimumRow: CGFloat = weeks.contains { $0.days.contains(where: isFullWithAnExam) } ? 28 + 3 * 25 : 80
        let rowHeight = max(minimumRow, (height - 30 - headerRowHeight) / CGFloat(max(1, weeks.count)))
        let form = lectureForm(track: track)
        let grid = VStack(alignment: .leading, spacing: 0) {
            header(track: track)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(weeks, id: \.start) { week in
                        weekRow(week, width: track, height: rowHeight, form: form)
                    }
                    // Closes the last week's cells, so the weeks visibly fill the height.
                    Rectangle().fill(tokens.hairline).frame(height: 0.5).accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, inset)

        return VStack(alignment: .leading, spacing: 0) {
            periodHeader
            if width < minimumWidth {
                ScrollView(.horizontal) { grid }
            } else {
                grid
            }
        }
        .frame(height: height)
        .onMoveCommand { move($0, track: track, rowHeight: rowHeight) }
        // A container, so its name does not replace those of the buttons in it.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Month schedule")
    }

    private func isFullWithAnExam(_ day: ScheduleDay) -> Bool {
        day.blocks.contains(where: \.isAllDay)
            && day.blocks.contains { !$0.isAllDay && OwnExamDay.isExam($0.event) }
            && day.blocks.count + (deadlines[day.date]?.count ?? 0) > 2
    }

    /// The chips a day shows, and how many more it has. An exam is never among the rest: a lecture gives way to it.
    private func shown(_ day: ScheduleDay, extraSpans: Int, capacity: Int) -> (items: [NewCalendarChip.Item], hidden: Int) {
        let entries = day.blocks.filter { !$0.isAllDay }.map(NewCalendarChip.Item.event)
            + (deadlines[day.date] ?? []).map(NewCalendarChip.Item.task)
        let hidden = entries.count + extraSpans > capacity ? max(0, entries.count - capacity + 1) + extraSpans : extraSpans
        let room = hidden == 0 ? capacity : capacity - 1
        let exams = entries.indices.filter {
            if case .event(let block) = entries[$0] { OwnExamDay.isExam(block.event) } else { false }
        }
        let kept = Set((exams + entries.indices.filter { !exams.contains($0) }).prefix(room))
        return (entries.indices.filter(kept.contains).map { entries[$0] }, hidden)
    }

    /// Only the days an all-day span crosses keep its lane; the rest start their chips under the date.
    private func room(for index: Int, spans: [ScheduleWeek.AllDaySpan], height: CGFloat) -> (hasAllDay: Bool, extraSpans: Int, capacity: Int) {
        let crossing = spans.filter { ($0.first...$0.last).contains(index) }
        let hasAllDay = crossing.contains { $0.row == 0 }
        return (hasAllDay, crossing.count { $0.row > 0 }, max(1, Int((height - 28) / 25) - (hasAllDay ? 1 : 0)))
    }

    /// The arrow keys move between the chips on screen and select them, taking an open popover along, as in Week and Day.
    private func move(_ direction: MoveCommandDirection, track: CGFloat, rowHeight: CGFloat) {
        var chips: [String: (item: NewCalendarChip.Item, frame: CGRect, week: Int)] = [:]
        for (row, week) in weeks.enumerated() {
            let spans = ScheduleWeek.allDaySpans(in: week.days)
            let top = CGFloat(row) * rowHeight
            func add(_ item: NewCalendarChip.Item, days: ClosedRange<Int>, line: Int) {
                let frame = CGRect(x: CGFloat(days.lowerBound) * (track + gap), y: top + 27 + CGFloat(line) * 25,
                                   width: CGFloat(days.count) * (track + gap) - gap, height: 24)
                chips[item.focusID] = (item, frame, row)
            }
            for span in spans where span.row == 0 { add(.event(span.block), days: span.first...span.last, line: 0) }
            for (index, day) in week.days.enumerated() {
                let room = room(for: index, spans: spans, height: rowHeight)
                let items = shown(day, extraSpans: room.extraSpans, capacity: room.capacity).items
                for (line, item) in items.enumerated() { add(item, days: index...index, line: line + (room.hasAllDay ? 1 : 0)) }
            }
        }
        guard let focused, let from = chips[focused] else { return }
        // Up and down keep to the weekday, left and right to the week, while either has more that way.
        let near = chips.filter { _, chip in
            direction == .up || direction == .down
                ? chip.frame.minX < from.frame.maxX && chip.frame.maxX > from.frame.minX : chip.week == from.week
        }
        guard let id = [near, chips].lazy.compactMap({
                  NewHomeScheduleLayout.neighbor(from: from.frame, toward: .init(direction), in: $0.mapValues(\.frame))
              }).first,
              let item = chips[id]?.item else { return }
        NewHomeInput.animate(nil) {
            self.focused = id
            let isOpen = actions.details.wrappedValue != nil
            switch item {
            case .event(let block):
                actions.selectEvent(block)
                if isOpen { actions.details.wrappedValue = .event(block.id) }
            case .task(let task):
                actions.selectTask(task)
                if isOpen { actions.details.wrappedValue = .task(task.id) }
            }
        }
    }

    /// The month, with its year only outside this one, as every other date in the new interface.
    static func title(_ anchor: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> String {
        anchor.formatted(style.month(.abbreviated).namingYear(of: anchor, now: now, calendar: calendar))
    }

    /// A schedule's month title: the bare month (`first`), and the title the person reads (`range`), which
    /// names the year of any month outside this one, and both where it spans two ("Dec 2026 – Jan 2027"). Day and Calendar
    /// Week name the month most of the shown days are in.
    static func scheduleTitles(
        days: [Date], byMajority: Bool, now: Date, style: Date.FormatStyle, calendar: Calendar
    ) -> (first: String, range: String) {
        guard let first = days.first, let last = days.last else { return ("", "") }
        let month = style.month(.abbreviated)
        if byMajority {
            let majority = days[days.count / 2]
            return (majority.formatted(month), title(majority, now: now, style: style, calendar: calendar))
        }
        let name = first.formatted(month)
        if calendar.isDate(first, equalTo: last, toGranularity: .month) {
            return (name, title(first, now: now, style: style, calendar: calendar))
        }
        // Two months in one year name it once, on the last ("Mar – Apr 2027").
        guard !calendar.isDate(first, equalTo: last, toGranularity: .year) else {
            return (name, "\(name) – \(title(last, now: now, style: style, calendar: calendar))")
        }
        return (name, "\(first.formatted(month.year())) – \(last.formatted(month.year()))")
    }

    /// A day as an event's time names it, "Wed, Dec 9", with its year only outside this one.
    static func day(_ date: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> String {
        date.formatted(style.weekday(.abbreviated).day().month(.abbreviated).namingYear(of: date, now: now, calendar: calendar))
    }

    /// The month in full, with its year only outside this one, as the heading over the grid.
    static func heading(_ anchor: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> String {
        anchor.formatted(style.month(.wide).namingYear(of: anchor, now: now, calendar: calendar))
    }

    /// What Week's heading says, widest first: the month or months it spans, in full where they fit, then
    /// abbreviated, naming a year only outside this one, or both ("December 2026 – January 2027", "Dec 2026 – Jan 2027").
    static func weekHeadings(days: [Date], now: Date, style: Date.FormatStyle, calendar: Calendar) -> [String] {
        guard let first = days.first, let last = days.last else { return [""] }
        func range(wide: Bool) -> String {
            let name: (Date) -> String = { wide ? heading($0, now: now, style: style, calendar: calendar)
                : title($0, now: now, style: style, calendar: calendar) }
            if calendar.isDate(first, equalTo: last, toGranularity: .month) { return name(first) }
            let month = style.month(wide ? .wide : .abbreviated)
            guard calendar.isDate(first, equalTo: last, toGranularity: .year) else {
                return "\(first.formatted(month.year())) – \(last.formatted(month.year()))"
            }
            // Two months in one year name it once, on the last.
            return "\(first.formatted(month)) – \(name(last))"
        }
        return [range(wide: true), range(wide: false)]
    }

    /// What Day's heading says, widest first: the weekday and date in full, then abbreviated, then the date alone,
    /// each in the user's locale and naming a year only outside this one.
    static func dayHeadings(_ date: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> [String] {
        [date.formatted(style.weekday(.wide).day().month(.wide).namingYear(of: date, now: now, calendar: calendar)),
         day(date, now: now, style: style, calendar: calendar),
         date.formatted(style.day().month(.abbreviated).namingYear(of: date, now: now, calendar: calendar))]
    }

    private var periodHeader: some View {
        HStack {
            // The month is what the grid is about, so it reads before the weekdays: the full name where it fits.
            NewCalendarPeriodHeading(
                titles: [Self.heading(anchor, now: now, style: format, calendar: calendar),
                         Self.title(anchor, now: now, style: format, calendar: calendar)],
                help: anchor.formatted(format.month(.wide).year()))
            Spacer(minLength: 0)
            NewSchedulePeriodButtons(actions: navigation, mode: .month, isToday: isToday)
            if let accessory { accessory.padding(.leading, Space.s8) }
        }
        .frame(minHeight: headerRowHeight, alignment: .top)
        .padding(.horizontal, inset)
    }

    private var headerRowHeight: CGFloat { NewHomeScheduleLayout.calendarControlsRow }

    private func header(track: CGFloat) -> some View {
        HStack(spacing: gap) {
            Color.clear.frame(width: axis)
                .accessibilityHidden(true)
            if let week = weeks.first {
                ForEach(week.days) { day in
                    ViewThatFits(in: .horizontal) {
                        Text(day.date.formatted(format.weekday(.abbreviated))).fixedSize()
                        Text(day.date.formatted(format.weekday(.short))).lineLimit(1)
                    }
                    .foregroundStyle(tokens.cardMuted)
                    .accessibilityLabel(day.date.formatted(format.weekday(.wide)))
                    .padding(.leading, 4)
                    .frame(width: track, alignment: .leading)
                }
            }
        }
        .font(NewUITokens.font(.secondary, .semibold))
        .frame(height: 30)
    }

    /// The one form every timed lecture chip in the visible weeks takes at this day width.
    private func lectureForm(track: CGFloat) -> NewCalendarChipForm {
        var seen = Set<String>()
        let lectures = weeks.flatMap(\.days).flatMap(\.blocks).compactMap { block -> (title: String, time: String)? in
            guard NewCalendarEventPresentation.isLecture(block) else { return nil }
            let course = ScheduledEventText(event: block.event, courses: model.account?.courses.all ?? [])
            guard course.courseId != nil else { return nil }
            let time = block.start.formatted(format.hour().minute())
            return seen.insert(course.heading + "\n" + time).inserted ? (course.heading, time) : nil
        }
        return NewCalendarChipForm.choose(lectures, cellWidth: track, measure: NewCalendarChipForm.chipTextWidth)
    }

    private func weekRow(_ week: ScheduleWeek, width: CGFloat, height: CGFloat, form: NewCalendarChipForm) -> some View {
        let spans = ScheduleWeek.allDaySpans(in: week.days)
        let weekNumber = calendar.component(.weekOfYear, from: week.start)
        return ZStack(alignment: .topLeading) {
            // One line over the whole week.
            Rectangle().fill(tokens.hairline).frame(height: 0.5).allowsHitTesting(false).accessibilityHidden(true)
            HStack(alignment: .top, spacing: gap) {
                NewHomeButton(action: { actions.openWeek(week.start) }) {
                    Text(weekNumber, format: .number.grouping(.never))
                        .font(NewUITokens.font(.secondary, .medium))
                        .foregroundStyle(tokens.cardMuted)
                        .padding(.horizontal, weekNumber < 10 ? Space.s8 : Space.s4)
                        .frame(minWidth: 24, minHeight: 24)
                }
                // The numbers keep one edge; the fill goes evenly round each.
                .padding(.leading, weekNumber < 10 ? -Space.s8 : -Space.s4)
                .frame(width: axis, alignment: .leading)
                .padding(.top, 2)
                .accessibilityLabel("Open week \(weekNumber)")
                ForEach(Array(week.days.enumerated()), id: \.element.date) { index, day in
                    let room = room(for: index, spans: spans, height: height)
                    dayCell(day, extraSpans: room.extraSpans, hasAllDay: room.hasAllDay, capacity: room.capacity, form: form)
                        .frame(width: width, height: height, alignment: .topLeading)
                }
            }
            ForEach(spans.filter { $0.row == 0 }) { span in
                let item = NewCalendarChip.Item.event(span.block)
                NewCalendarChip(item: item, isSelected: isSelected(item),
                                actions: actions, showsTime: false, showsFill: true, focus: $focused)
                    .frame(width: CGFloat(span.last - span.first + 1) * (width + gap) - gap)
                    .offset(x: axis + gap + (width + gap) * CGFloat(span.first), y: 27)
            }
        }
    }

    private func dayCell(
        _ day: ScheduleDay, extraSpans: Int, hasAllDay: Bool, capacity: Int, form: NewCalendarChipForm
    ) -> some View {
        let today = calendar.isDate(day.date, inSameDayAs: now)
        let inMonth = calendar.isDate(day.date, equalTo: anchor, toGranularity: .month)
        let (items, hidden) = shown(day, extraSpans: extraSpans, capacity: capacity)
        let number = NewHomeScheduleLayout.dayNumber(day.date, today: today, style: format, calendar: calendar)
        let isLone = !today && number.count == 1
        return VStack(alignment: .leading, spacing: 1) {
            NewHomeButton(radius: 12, action: { actions.openDay(day.date) }) {
                Text(number)
                    .font(NewUITokens.font(.secondary, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(today ? .white : inMonth ? tokens.text : tokens.cardMuted)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, today ? 2 : isLone ? 8 : 4)
                    .frame(minWidth: 24, minHeight: 24, alignment: today ? .center : .leading)
                    .background(today ? tokens.today : .clear, in: .capsule)
            }
            // A lone digit keeps the numbers' edge, in the middle of its fill.
            .padding(.leading, isLone ? -4 : 0)
            .accessibilityLabel(day.date.formatted(format.weekday(.wide).month(.wide).day()))
            if hasAllDay { Color.clear.frame(height: 24).accessibilityHidden(true) }
            ForEach(items, id: \.focusID) { item in
                NewCalendarChip(item: item, isSelected: isSelected(item), actions: actions, lectureForm: form, now: now,
                                focus: $focused)
            }
            if hidden > 0 {
                NewCalendarMore(count: hidden) { actions.openDay(day.date) }
            }
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { actions.openDay(day.date) }
                .accessibilityHidden(true)
        }
    }

    private func isSelected(_ item: NewCalendarChip.Item) -> Bool {
        switch item {
        case .event(let block): selected == .event(block.event.id)
        case .task(let task): selected == .task(task.id)
        }
    }
}

/// The heading over a Calendar period, the same in Day, Week and Month: its longest title that fits, down to
/// the shortest, which is cut rather than overflowing.
struct NewCalendarPeriodHeading: View {
    let titles: [String]
    let help: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(titles[0]).fixedSize()
            Text(titles[min(1, titles.count - 1)]).fixedSize()
            Text(titles[titles.count - 1])
        }
        .font(NewUITokens.font(.heading, .semibold))
        .lineLimit(1)
        .help(help)
        .accessibilityAddTraits(.isHeader)
    }
}
