import LaerCore
import SwiftUI

struct NewCalendarMonth: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme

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
        let rowHeight = max(80, (height - 54) / CGFloat(max(1, weeks.count)))
        let grid = VStack(alignment: .leading, spacing: 0) {
            header(track: track)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(weeks, id: \.start) { week in
                        weekRow(week, width: track, height: rowHeight)
                    }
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

    private var periodHeader: some View {
        HStack {
            Text(anchor.formatted(format.month(.abbreviated)))
                .font(NewUITokens.font(.secondary, .semibold))
                .help(anchor.formatted(format.month(.wide).year()))
            Spacer(minLength: 0)
            NewSchedulePeriodButtons(actions: navigation, mode: .month, isToday: isToday)
        }
        .padding(.horizontal, inset)
    }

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

    private func weekRow(_ week: ScheduleWeek, width: CGFloat, height: CGFloat) -> some View {
        let spans = ScheduleWeek.allDaySpans(in: week.days)
        let hasAllDay = !spans.isEmpty
        let capacity = max(1, Int((height - 28) / 25) - (hasAllDay ? 1 : 0))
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
                    dayCell(day, extraSpans: spans.count { $0.row > 0 && ($0.first...$0.last).contains(index) },
                            hasAllDay: hasAllDay, capacity: capacity)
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

    private func dayCell(_ day: ScheduleDay, extraSpans: Int, hasAllDay: Bool, capacity: Int) -> some View {
        let today = calendar.isDate(day.date, inSameDayAs: now)
        let inMonth = calendar.isDate(day.date, equalTo: anchor, toGranularity: .month)
        let entries = day.blocks.filter { !$0.isAllDay }.map(NewCalendarChip.Item.event)
            + (deadlines[day.date] ?? []).map(NewCalendarChip.Item.task)
        let hidden = entries.count + extraSpans > capacity ? max(0, entries.count - capacity + 1) + extraSpans : extraSpans
        let shows = hidden == 0 ? capacity : capacity - 1
        return VStack(alignment: .leading, spacing: 1) {
            NewHomeButton(radius: 12, action: { actions.openDay(day.date) }) {
                Text(day.date.formatted(format.day()))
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
                NewCalendarChip(item: item, isSelected: isSelected(item), actions: actions, now: now)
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
