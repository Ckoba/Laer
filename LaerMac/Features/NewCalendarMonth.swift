import LaerCore
import SwiftUI

struct NewCalendarMonth: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(AppModel.self) private var model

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
    private let inset: CGFloat = 12
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var format: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    var body: some View {
        let minimumWidth = axis + 7 * 42 + 7 * gap + inset * 2
        let track = max(42, (max(width, minimumWidth) - axis - 7 * gap - inset * 2) / 7)
        let rowHeight = max(80, (height - 30 - headerRowHeight) / CGFloat(max(1, weeks.count)))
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
        .accessibilityLabel("Month schedule")
    }

    /// The month, with its year only outside this one, as every other date in the new interface.
    static func title(_ anchor: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> String {
        let thisYear = calendar.isDate(anchor, equalTo: now, toGranularity: .year)
        return anchor.formatted(thisYear ? style.month(.abbreviated) : style.month(.abbreviated).year())
    }

    /// A schedule's month title: the bare month (`first`), and the title the person reads (`range`), which
    /// names the year of any month outside this one ("Dec – Jan 2027", "Dec 2025 – Jan"). Day and Calendar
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
        let lead = calendar.isDate(first, equalTo: last, toGranularity: .year)
            ? name : title(first, now: now, style: style, calendar: calendar)
        return (name, "\(lead) – \(title(last, now: now, style: style, calendar: calendar))")
    }

    /// A day as an event's time names it, "Wed, Dec 9", with its year only outside this one.
    static func day(_ date: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> String {
        let thisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let day = style.weekday(.abbreviated).day().month(.abbreviated)
        return date.formatted(thisYear ? day : day.year())
    }

    /// The month in full, with its year only outside this one, as the heading over the grid.
    static func heading(_ anchor: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> String {
        let thisYear = calendar.isDate(anchor, equalTo: now, toGranularity: .year)
        return anchor.formatted(thisYear ? style.month(.wide) : style.month(.wide).year())
    }

    /// What Week's heading says, widest first: the month or months it spans, in full where they fit, then
    /// abbreviated ("December – January 2027", "Dec – Jan 2027"), each naming a year only outside this one.
    static func weekHeadings(days: [Date], now: Date, style: Date.FormatStyle, calendar: Calendar) -> [String] {
        guard let first = days.first, let last = days.last else { return [""] }
        func range(wide: Bool) -> String {
            let name: (Date) -> String = { wide ? heading($0, now: now, style: style, calendar: calendar)
                : title($0, now: now, style: style, calendar: calendar) }
            if calendar.isDate(first, equalTo: last, toGranularity: .month) { return name(first) }
            // Two months in one year name it once, on the last.
            let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
            let lead = sameYear ? first.formatted(style.month(wide ? .wide : .abbreviated)) : name(first)
            return "\(lead) – \(name(last))"
        }
        return [range(wide: true), range(wide: false)]
    }

    /// What Day's heading says, widest first: the weekday and date in full, then abbreviated, then the date alone,
    /// each in the user's locale and naming a year only outside this one.
    static func dayHeadings(_ date: Date, now: Date, style: Date.FormatStyle, calendar: Calendar) -> [String] {
        let thisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let full = style.weekday(.wide).day().month(.wide)
        let short = style.day().month(.abbreviated)
        return [date.formatted(thisYear ? full : full.year()),
                day(date, now: now, style: style, calendar: calendar),
                date.formatted(thisYear ? short : short.year())]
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
        .frame(minHeight: headerRowHeight)
        .padding(.horizontal, inset)
    }

    private var headerRowHeight: CGFloat { accessory == nil ? 24 : Size.controlGlass }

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
            let course = ScheduledEventText(event: block.event, courses: model.courses)
            guard course.courseId != nil else { return nil }
            let time = block.start.formatted(format.hour().minute())
            return seen.insert(course.heading + "\n" + time).inserted ? (course.heading, time) : nil
        }
        return NewCalendarChipForm.choose(lectures, cellWidth: track, measure: NewCalendarChipForm.chipTextWidth)
    }

    private func weekRow(_ week: ScheduleWeek, width: CGFloat, height: CGFloat, form: NewCalendarChipForm) -> some View {
        let spans = ScheduleWeek.allDaySpans(in: week.days)
        let rows = max(1, Int((height - 28) / 25))
        let weekNumber = calendar.component(.weekOfYear, from: week.start)
        return ZStack(alignment: .topLeading) {
            HStack(alignment: .top, spacing: gap) {
                NewHomeButton(action: { actions.openWeek(week.start) }) {
                    Text(weekNumber, format: .number.grouping(.never))
                        .font(NewUITokens.font(.secondary, .medium))
                        .foregroundStyle(tokens.cardMuted)
                        .frame(width: axis, height: 24, alignment: .leading)
                }
                .accessibilityLabel("Open week \(weekNumber)")
                ForEach(Array(week.days.enumerated()), id: \.element.date) { index, day in
                    // Only the days an all-day span crosses keep its lane; the rest start their chips under the date.
                    let hasAllDay = spans.contains { $0.row == 0 && ($0.first...$0.last).contains(index) }
                    dayCell(day, extraSpans: spans.count { $0.row > 0 && ($0.first...$0.last).contains(index) },
                            hasAllDay: hasAllDay, capacity: max(1, rows - (hasAllDay ? 1 : 0)), form: form)
                        .frame(width: width, height: height, alignment: .topLeading)
                }
            }
            ForEach(spans.filter { $0.row == 0 }) { span in
                let block = span.block
                NewCalendarChip(item: .event(block), isSelected: selected == .event(block.event.id),
                                actions: actions, showsTime: false, showsFill: true)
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
        let entries = day.blocks.filter { !$0.isAllDay }.map(NewCalendarChip.Item.event)
            + (deadlines[day.date] ?? []).map(NewCalendarChip.Item.task)
        let hidden = entries.count + extraSpans > capacity ? max(0, entries.count - capacity + 1) + extraSpans : extraSpans
        let shows = hidden == 0 ? capacity : capacity - 1
        return VStack(alignment: .leading, spacing: 1) {
            NewHomeButton(radius: 12, action: { actions.openDay(day.date) }) {
                Text(NewHomeScheduleLayout.dayNumber(day.date, today: today, style: format, calendar: calendar))
                    .font(NewUITokens.font(.secondary, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(today ? .white : inMonth ? tokens.text : tokens.cardMuted)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, today ? 2 : 4)
                    .frame(minWidth: 24, minHeight: 24, alignment: today ? .center : .leading)
                    .background(today ? tokens.today : .clear, in: .capsule)
            }
            .accessibilityLabel(day.date.formatted(format.weekday(.wide).month(.wide).day()))
            if hasAllDay { Color.clear.frame(height: 24).accessibilityHidden(true) }
            ForEach(Array(entries.prefix(shows).enumerated()), id: \.offset) { _, item in
                NewCalendarChip(item: item, isSelected: isSelected(item), actions: actions, lectureForm: form, now: now)
            }
            if hidden > 0 {
                NewCalendarMore(count: hidden) { actions.openDay(day.date) }
            }
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(DayHover(fill: tokens.hover.opacity(0.45)))
        .background(alignment: .top) {
            Rectangle().fill(tokens.hairline).frame(height: 0.5).allowsHitTesting(false)
        }
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { actions.openDay(day.date) }
                .accessibilityHidden(true)
        }
    }

    /// Each day keeps its own hover, so moving the pointer redraws two cells, not the month.
    private struct DayHover: ViewModifier {
        @State private var hovered = false
        let fill: Color

        func body(content: Content) -> some View {
            content
                .background(hovered ? fill : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .highlightOnHover { hovered = $0 }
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
