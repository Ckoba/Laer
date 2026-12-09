import LaerCore
import SwiftUI

struct NewHomeScheduleScale: Equatable {
    let hours: ClosedRange<Int>
    let parity: Int

    init(days: [ScheduleDay], calendar: Calendar) {
        hours = WeekSchedule.hours(for: days, calendar: calendar)
        let starts = days.flatMap(\.blocks).filter { !$0.isAllDay }.map {
            calendar.component(.hour, from: $0.start)
        }
        let odd = starts.count { $0 % 2 == 1 }
        parity = odd > starts.count - odd ? 1 : 0
    }

    var labels: [Int] { hours.filter { $0 % 2 == parity && $0 < 24 } }

    static func start(_ block: ScheduleBlock, on day: Date, calendar: Calendar) -> Double {
        let hour = WeekSchedule.hour(of: block.start, on: day, calendar: calendar)
        let line = hour.rounded(.down)
        return hour - line <= 0.25 ? line : hour
    }
}

struct NewHomeScheduleNavigation {
    var displayedWeek: Date?
    private(set) var todayScroll = 0

    mutating func showToday(now: Date, calendar: Calendar) {
        displayedWeek = ScheduleWeek.today(now: now, calendar: calendar).week
        todayScroll += 1
    }
}

enum NewHomeScheduleLayout {
    static let hourHeight: CGFloat = 36
    static let minimumTarget: CGFloat = 24
    // Keep room for a five-character clock time beside the stripe, even in an overlapping lane.
    static let minimumTimedWidth: CGFloat = 45
    static let gridMargin: CGFloat = 9
    static let lineHeight: CGFloat = 15
    static let inset: CGFloat = 20
    static let headerHeight: CGFloat = 30
    // Breathing room between the weekday/month row and the first hour line when no all-day rows sit between them.
    static let headerGridGap: CGFloat = 6
    // Space between the axis cell and the day columns; the axis line runs down its middle.
    static let axisGap: CGFloat = 4
    // Space between an hour label and the start of its line.
    static let labelGap: CGFloat = 4
    // Room kept after the widest hour label so every label has a visible stub.
    static let stubReserve: CGFloat = 8

    /// Height of a schedule showing 08:00 to 18:00 with `allDayRows` rows of all-day events: the
    /// weekday row, its gap, the all-day rows and the ten hours.
    static func fullDayHeight(allDayRows: Int) -> CGFloat {
        headerHeight + (allDayRows == 0 ? headerGridGap : CGFloat(allDayRows) * 27) + 10 * hourHeight + gridMargin * 2
    }

    /// Where the vertical axis line sits, measured from the axis cell's leading edge.
    static func axisLineX(axis: CGFloat) -> CGFloat { axis + axisGap / 2 }

    /// The month label's text for a week that spans two months.
    static func monthRangeLabel(_ first: String, _ last: String) -> String { "\(first) – \(last)" }

    /// The month area is never narrower or wider than this, whatever the locale measures.
    static let monthAreaRange: ClosedRange<CGFloat> = 40...96

    /// Measure adjacent months in the user's locale so the label and hours stay put between weeks.
    /// A compact schedule reserves space for the single-month fallback.
    static func monthAreaWidth(
        calendar: Calendar, locale: Locale, compact: Bool, measure: (String) -> CGFloat
    ) -> CGFloat {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated)
        let start = calendar.dateInterval(of: .month, for: Date(timeIntervalSinceReferenceDate: 0))?.start
            ?? Date(timeIntervalSinceReferenceDate: 0)
        // Sample two years so the measured pairs include the year boundary.
        let months = (0...24).compactMap { calendar.date(byAdding: .month, value: $0, to: start) }
        let names = months.map { $0.formatted(style) }
        let labels = compact ? names : zip(names, names.dropFirst()).map { monthRangeLabel($0, $1) }
        let widest = labels.map(measure).max() ?? 0
        return min(max(widest, monthAreaRange.lowerBound), monthAreaRange.upperBound)
    }

    /// Hour labels share the month label's leading edge (and the hero card's text line above it).
    static func hourLabelLeading(monthWidth: CGFloat, hourWidth: CGFloat) -> CGFloat {
        0
    }

    /// The axis cell: wide enough for the month area, and for the hour labels plus their stubs.
    static func axisCellWidth(monthWidth: CGFloat, hourWidth: CGFloat) -> CGFloat {
        let leading = hourLabelLeading(monthWidth: monthWidth, hourWidth: hourWidth)
        return max(leading + hourWidth + stubReserve, monthWidth)
    }

    /// Length of the hour line between the end of its label and the axis line.
    static func stubLength(labelWidth: CGFloat, axis: CGFloat, leading: CGFloat) -> CGFloat {
        axisLineX(axis: axis) - (leading + labelWidth + labelGap)
    }

    enum Direction { case left, right, up, down }

    static func lines(height: CGFloat, narrow: Bool) -> Int {
        max(1, Int((height - (narrow ? 8 : 10)) / lineHeight))
    }

    static func neighbor(from origin: CGRect, toward direction: Direction, in events: [String: CGRect]) -> String? {
        events.compactMap { id, frame -> (id: String, distance: CGFloat)? in
            let x = frame.midX - origin.midX
            let y = frame.midY - origin.midY
            let primary = switch direction {
            case .left: -x
            case .right: x
            case .up: -y
            case .down: y
            }
            guard primary > 0.5 else { return nil }
            return (id, x * x + y * y)
        }.min { ($0.distance, $0.id) < ($1.distance, $1.id) }?.id
    }

    static func revealAnchor(event: ClosedRange<CGFloat>, viewport: ClosedRange<CGFloat>) -> UnitPoint? {
        if event.lowerBound < viewport.lowerBound { return .top }
        if event.upperBound > viewport.upperBound { return .bottom }
        return nil
    }

    static func nowSegments(width: CGFloat, y: CGFloat, avoiding text: [CGRect]) -> [Range<CGFloat>] {
        let gaps = text.map { $0.insetBy(dx: -2, dy: -2) }
            .filter { $0.minY <= y && y <= $0.maxY && $0.minX < width && $0.maxX > 0 }
            .sorted { $0.minX < $1.minX }
        var segments: [Range<CGFloat>] = []
        var start: CGFloat = 0
        for gap in gaps {
            if gap.minX > start { segments.append(start..<gap.minX) }
            start = max(start, min(width, gap.maxX))
        }
        if start < width { segments.append(start..<width) }
        return segments
    }

    static func initialOffset(
        eventTop: CGFloat, eventHeight: CGFloat, viewport: CGFloat, labelTops: [CGFloat] = []
    ) -> CGFloat {
        let leadingSpace = min(hourHeight, max(viewport - eventHeight, 0))
        let target = max(0, eventTop - leadingSpace)
        return labelTops.first { labelTop in
            labelTop < target && target < labelTop + gridMargin * 2
                && eventTop + eventHeight <= labelTop + viewport
        } ?? target
    }
}

struct NewHomeSchedule: View {
    private typealias Metrics = NewHomeScheduleLayout

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @FocusState private var focusedEvent: String?
    @State private var visibleGridTop: CGFloat = 0
    @State private var calendarDetailsID: String?
    @State private var periodDirection = PeriodSlideDirection()

    let week: ScheduleWeek
    let scale: NewHomeScheduleScale
    let now: Date
    let selected: ScheduleBlock?
    let width: CGFloat
    let availableHeight: CGFloat
    let todayScroll: Int
    let select: (ScheduleBlock) -> Void
    var revealInHome: (RevealTarget) -> Void = { _ in }
    var weekControls: WeekControls?
    var calendarPage: CalendarPage?

    struct CalendarPage {
        let days: [ScheduleDay]
        let mode: NewCalendarMode
        let isToday: Bool
        let deadlines: [Date: [StudyTask]]
        let selectedTaskID: Int?
        let actions: NewCalendarGridActions
    }

    struct WeekControls {
        let previous: () -> Void
        let today: () -> Void
        let next: () -> Void
    }

    struct RevealTarget: Hashable {
        let eventID: String
    }

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
    private var days: [ScheduleDay] { calendarPage?.days ?? week.visibleDays(on: .home, calendar: calendar) }
    private var isCalendarWeek: Bool { calendarPage?.mode == .week }
    private var separateControls: Bool { isCalendarWeek || (calendarPage != nil && width < 500) }
    private var scheduleInset: CGFloat { calendarPage == nil ? Metrics.inset : 10 }
    private var hourHeight: CGFloat {
        guard calendarPage != nil else { return Metrics.hourHeight }
        let header = Metrics.headerHeight + (separateControls ? Metrics.minimumTarget : 0)
        let plot = availableHeight - header - NewCalendarDeadlineStrip.height - Metrics.gridMargin * 2 - 4
        return min(80, max(Metrics.hourHeight, plot / 10))
    }
    private var blocks: [ScheduleBlock] { days.flatMap(\.blocks) }
    private var weekControlsWidth: CGFloat { weekControls == nil || separateControls ? 0 : Metrics.minimumTarget * 3 + 4 }
    private var timeStyle: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    private struct Placement: Identifiable {
        let block: ScheduleBlock
        let frame: CGRect
        var id: String { block.id }
    }

    private struct DayTracks {
        let day: ScheduleDay
        let events: [(block: ScheduleBlock, start: CGFloat, height: CGFloat, lane: Int, lanes: Int)]

        var minimumWidth: CGFloat {
            guard let count = events.map(\.lanes).max() else { return Metrics.minimumTarget + 4 }
            return CGFloat(count) * (Metrics.minimumTimedWidth + 4)
        }

        func placements(in width: CGFloat) -> [Placement] {
            events.map { event in
                let laneWidth = width / CGFloat(event.lanes)
                return Placement(block: event.block, frame: CGRect(
                    x: CGFloat(event.lane) * laneWidth + 2, y: event.start,
                    width: laneWidth - 4, height: event.height
                ))
            }
        }
    }

    private struct Opening: Equatable {
        let week: Date
        let todayScroll: Int
        let hasResult: Bool
        let calendarDay: Date?
    }

    var body: some View {
        let timed = calendarPage != nil || blocks.contains { !$0.isAllDay }
        let monthWidth = monthAxisWidth
        let hourWidth = axisWidth
        let axis = Metrics.axisCellWidth(monthWidth: monthWidth, hourWidth: hourWidth)
        let hourLeading = Metrics.hourLabelLeading(monthWidth: monthWidth, hourWidth: hourWidth)
        let tracks = days.map(dayTracks)
        let minimumWidths = tracks.enumerated().map { index, track in
            if isCalendarWeek {
                return max(track.minimumWidth, calendarWeekdayWidth(track.day.date))
            }
            guard weekControlsWidth > 0, index == tracks.count - 1 else { return track.minimumWidth }
            // The final column shares its header with the controls. Keep the compact date legible.
            return max(track.minimumWidth, 40 + weekControlsWidth)
        }
        let gapWidth = CGFloat(max(0, days.count - 1)) * 4 + (axis > 0 ? 4 : 0)
        let minimum = minimumWidths.reduce(0, +) + axis + gapWidth + (days.isEmpty ? weekControlsWidth : 0)
        let innerWidth = max(minimum, width - scheduleInset * 2)
        let scrollsHorizontally = innerWidth + scheduleInset * 2 > width
        let compactColumns = Set(tracks.indices.filter { isEmptyWeekend(tracks[$0].day) })
        let trackWidths = columnWidths(minimumWidths, available: innerWidth - axis - gapWidth, compact: compactColumns)
        let content = scheduleContent(tracks, widths: trackWidths, axis: axis, hourLeading: hourLeading, timed: timed)
            .frame(width: innerWidth, alignment: .leading)
        // The whole grid, axis and weekday row included, slides to a new week or day; the
        // controls and the month label above it stay put. One slide covers both layouts, so a
        // week that scrolls sideways still slides in after one that fits, and back.
        let period = calendarPage?.mode == .day ? days.first?.date ?? week.start : week.start
        VStack(alignment: .leading, spacing: 0) {
            if separateControls, let weekControls {
                HStack {
                    if isCalendarWeek { monthLabel }
                    Spacer(minLength: 0)
                    periodButtons(weekControls)
                }
                .padding(.horizontal, scheduleInset)
            }
            Group {
                if scrollsHorizontally {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) { content.padding(.horizontal, scheduleInset) }
                            .onChange(of: focusedEvent) { _, id in
                                guard let day = days.first(where: { $0.blocks.contains { $0.id == id } }) else { return }
                                NewHomeInput.animate(nil) { proxy.scrollTo(day.id) }
                            }
                            .onChange(of: calendarPage == nil ? nil : todayScroll, initial: true) { _, reveal in
                                guard reveal != nil, let selected,
                                      let day = days.first(where: { $0.blocks.contains { $0.id == selected.id } }) else { return }
                                NewHomeInput.animate(nil) { proxy.scrollTo(day.id) }
                            }
                    }
                } else {
                    content.padding(.horizontal, scheduleInset)
                }
            }
            .periodSlide(period, view: calendarPage?.mode, direction: periodDirection)
        }
        .overlay(alignment: .topTrailing) {
            if !separateControls, let weekControls {
                periodButtons(weekControls)
                    .frame(height: Metrics.headerHeight)
                    .padding(.leading, 4)
                    .padding(.trailing, scheduleInset)
                    .background {
                        if scrollsHorizontally { tokens.canvas }
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Schedule")
        .accessibilityIdentifier(calendarPage == nil ? "home.redesigned.schedule" : "calendar.redesigned.schedule")
    }

    private func isEmptyWeekend(_ day: ScheduleDay) -> Bool {
        isCalendarWeek && calendar.isDateInWeekend(day.date) && day.blocks.isEmpty
            && calendarPage?.deadlines[day.date] == nil
    }

    private func columnWidths(_ minimumWidths: [CGFloat], available: CGFloat, compact: Set<Int>) -> [CGFloat] {
        var widths = minimumWidths
        let expandable = widths.indices.filter { !compact.contains($0) }
        var remaining = available - compact.reduce(0) { $0 + minimumWidths[$1] }
        var flexible = expandable.count
        for index in expandable.sorted(by: { widths[$0] > widths[$1] }) {
            let share = remaining / CGFloat(flexible)
            widths[index] = max(widths[index], share)
            remaining -= widths[index]
            flexible -= 1
        }
        return widths
    }

    private func dayTracks(_ day: ScheduleDay) -> DayTracks {
        let timed = day.blocks.filter { !$0.isAllDay }
        let pointsPerSecond = hourHeight / 3600
        let drawing = timed.map { block in
            var adjusted = block
            let start = NewHomeScheduleScale.start(block, on: day.date, calendar: calendar)
            adjusted.start = day.date.addingTimeInterval(start * 3600)
            // Reserve enough lane space for the actual hit target, including short events.
            adjusted.end = max(adjusted.end, adjusted.start.addingTimeInterval(Double((Metrics.minimumTarget + 2) / pointsPerSecond)))
            return adjusted
        }
        let lanes = ScheduleWeek.lanes(drawing)
        return DayTracks(day: day, events: zip(timed, drawing).map { block, adjusted in
            let lane = lanes[adjusted.id] ?? (0, 1)
            let start = CGFloat(adjusted.start.timeIntervalSince(day.date)) * pointsPerSecond + 1
            let height = max(Metrics.minimumTarget, CGFloat(block.end.timeIntervalSince(adjusted.start)) * pointsPerSecond - 2)
            return (block, start, height, lane.index, lane.count)
        })
    }

    private func scheduleContent(
        _ tracks: [DayTracks], widths: [CGFloat], axis: CGFloat, hourLeading: CGFloat, timed: Bool
    ) -> some View {
        let columns = zip(tracks, widths).map { $0.placements(in: $1) }
        let allDay = tracks.map { $0.day.blocks.filter(\.isAllDay) }
        let allDayCount = allDay.map(\.count).max() ?? 0
        let baseHours = WeekSchedule.hours(for: days, calendar: calendar)
        let start = min(scale.hours.lowerBound, baseHours.lowerBound)
        return VStack(alignment: .leading, spacing: 0) {
            dayHeader(widths: widths, axis: axis)
            if let calendarPage {
                NewCalendarDeadlineStrip(
                    days: days, widths: widths, axis: axis, deadlines: calendarPage.deadlines, selectedEvent: selected,
                    selectedTaskID: calendarPage.selectedTaskID, now: now, actions: calendarPage.actions
                )
            } else if allDayCount > 0 {
                allDayRows(allDay, widths: widths, axis: axis, count: allDayCount)
            }
            if timed {
                let headerGap = allDayCount == 0 && calendarPage == nil ? Metrics.headerGridGap : 0
                let strip = calendarPage == nil ? CGFloat(allDayCount) * 27 : NewCalendarDeadlineStrip.height
                let extraHeader = separateControls ? Metrics.minimumTarget : 0
                let viewport = availableHeight - Metrics.headerHeight - strip - headerGap - extraHeader
                timedGrid(columns, widths: widths, axis: axis, hourLeading: hourLeading,
                          viewport: viewport, baseHours: baseHours)
                    .padding(.top, headerGap)
                    .overlay(alignment: .top) {
                        if let calendarPage, week.hasResult, !week.state.isIncomplete,
                           week.state.phase == .idle, blocks.isEmpty,
                           !days.contains(where: { calendarPage.deadlines[$0.date] != nil }) {
                            Text(calendarPage.mode == .day ? "No events on this day." : "No events this week.")
                                .font(NewUITokens.font(.secondary))
                                .foregroundStyle(tokens.cardMuted)
                                .padding(.top, 36)
                                .allowsHitTesting(false)
                        }
                    }
            }
            if calendarPage == nil, blocks.isEmpty {
                if week.hasResult, case .idle = week.state.phase {
                    Text("No lectures this week.")
                        .font(NewUITokens.font(.content))
                        .foregroundStyle(tokens.muted)
                        .padding(.top, 16)
                } else {
                    EmptyState(state: week.state, empty: "No lectures this week.")
                }
            } else if calendarPage == nil, case .failed(let message) = week.state.phase {
                Text(message).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
            }
        }
        .onMoveCommand { direction in
            if calendarPage != nil {
                moveFocus(direction, columns: columns, widths: widths)
                return
            }
            let top = CGFloat(start) * hourHeight - CGFloat(allDayCount) * 27 - Metrics.gridMargin
            let placements = columns.indices.map { index in
                allDay[index].enumerated().map { row, block in
                    Placement(block: block, frame: CGRect(x: 2, y: top + CGFloat(row) * 27,
                                                           width: widths[index] - 4, height: Metrics.minimumTarget))
                } + columns[index]
            }
            moveFocus(direction, columns: placements, widths: widths)
        }
    }

    private func dayHeader(widths: [CGFloat], axis: CGFloat) -> some View {
        HStack(spacing: 4) {
            if axis > 0 {
                if isCalendarWeek {
                    Color.clear.frame(width: axis)
                        .accessibilityHidden(true)
                } else {
                    monthLabel.frame(width: axis, alignment: .leading)
                }
            }
            // One weekday form for the whole row: if any day needs the narrow form, every day uses it.
            let compact = !isCalendarWeek && days.indices.contains { index in
                let reservedWidth = index == widths.count - 1 ? weekControlsWidth : 0
                return fullWeekdayWidth(days[index].date, width: widths[index] - reservedWidth, axis: axis)
                    > widths[index] - reservedWidth
            }
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                // Leave room for the last date to scroll clear of the pinned controls.
                let reservedWidth = index == widths.count - 1 ? weekControlsWidth : 0
                dayHeaderLabel(day.date, width: widths[index] - reservedWidth, axis: axis, compact: compact)
                    .background(alignment: .leading) {
                        Color.clear.frame(width: widths[index])
                            .id(day.id)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
            }
        }
        .frame(height: Metrics.headerHeight)
    }

    @ViewBuilder private func dayHeaderLabel(_ date: Date, width: CGFloat, axis: CGFloat, compact: Bool) -> some View {
        if let calendarPage, calendarPage.mode == .week {
            NewHomeButton(radius: 6, action: { calendarPage.actions.openDay(date) }) {
                dayLabel(date, width: width, axis: axis, compact: compact)
                    .frame(minHeight: Metrics.minimumTarget)
            }
            .accessibilityLabel(date.formatted(timeStyle.weekday(.wide).month().day()))
            .help(date.formatted(timeStyle.weekday(.wide).month(.wide).day()))
        } else {
            dayLabel(date, width: width, axis: axis, compact: compact)
        }
    }

    private func dayLabelLeading(width: CGFloat, axis: CGFloat) -> CGFloat {
        axis == 0 ? 0 : width < 90 ? 9 : 13
    }

    /// The width the full "Mon 7" label needs in a column, inset included.
    private func fullWeekdayWidth(_ date: Date, width: CGFloat, axis: CGFloat) -> CGFloat {
        let number = labelWidth(date.formatted(timeStyle.day()), weight: .semibold)
        let numberWidth = calendar.isDate(date, inSameDayAs: now) ? max(24, number + 4) : number
        return dayLabelLeading(width: width, axis: axis)
            + labelWidth(date.formatted(timeStyle.weekday(.abbreviated)), weight: .medium) + 6 + numberWidth
    }

    private func dayLabel(_ date: Date, width: CGFloat, axis: CGFloat, compact: Bool) -> some View {
        let today = calendar.isDate(date, inSameDayAs: now)
        let leading = dayLabelLeading(width: width, axis: axis)
        return ViewThatFits(in: .horizontal) {
            if !compact {
                weekday(date, today: today, compact: false)
                    .padding(.leading, leading)
                    .fixedSize()
            }
            if !isCalendarWeek {
                weekday(date, today: today, compact: true)
                    .padding(.leading, leading)
                    .fixedSize()
                weekday(date, today: today, compact: true).fixedSize()
            }
        }
        .lineLimit(1)
        .frame(width: width, alignment: .leading)
        .accessibilityLabel(date.formatted(timeStyle.weekday(.wide).month().day()))
    }

    private var monthNames: (first: String, range: String) {
        let first = days.first?.date ?? week.start
        let last = days.last?.date ?? first
        let style = timeStyle.month(.abbreviated)
        if calendarPage != nil {
            let majority = (days.isEmpty ? first : days[days.count / 2].date).formatted(style)
            return (majority, majority)
        }
        let name = first.formatted(style)
        let range = calendar.isDate(first, equalTo: last, toGranularity: .month)
            ? name : Metrics.monthRangeLabel(name, last.formatted(style))
        return (name, range)
    }

    private var compactMonthLabel: Bool { calendarPage != nil || width < 480 }

    private var monthAxisWidth: CGFloat {
        Metrics.monthAreaWidth(calendar: calendar, locale: locale, compact: compactMonthLabel) {
            labelWidth($0, weight: .semibold)
        }
    }

    private var monthLabel: some View {
        let names = monthNames
        return ViewThatFits(in: .horizontal) {
            Text(names.range).fixedSize()
                .anchorPreference(key: NewHomeScheduleAxisBounds.self, value: .bounds) { [.month: $0] }
            Text(names.first).lineLimit(1)
                .anchorPreference(key: NewHomeScheduleAxisBounds.self, value: .bounds) { [.month: $0] }
        }
        .font(NewUITokens.font(.secondary, .semibold))
        .foregroundStyle(tokens.text)
        .accessibilityLabel(names.range)
        .help(calendarPage == nil ? names.range : (days.first?.date ?? week.start).formatted(timeStyle.month(.wide).year()))
    }

    private func periodButtons(_ actions: WeekControls) -> some View {
        NewSchedulePeriodButtons(
            actions: actions, mode: calendarPage?.mode,
            isToday: calendarPage?.isToday ?? (week.start == ScheduleWeek.start(of: now, calendar: calendar))
        )
    }

    private func calendarWeekdayWidth(_ date: Date) -> CGFloat {
        let name = labelWidth(date.formatted(timeStyle.weekday(.abbreviated)), weight: .medium)
        let number = date.formatted(timeStyle.day())
        let numberWidth = calendar.isDate(date, inSameDayAs: now)
            ? calendarDateBadgeWidth(number)
            : labelWidth(number, weight: .semibold)
        // Keep the full label and its inset even when a weekend column is compact.
        return 13 + name + 6 + numberWidth
    }

    private func calendarDateBadgeWidth(_ number: String) -> CGFloat {
        max(24, labelWidth(number, weight: .semibold) + 4)
    }

    private func weekday(_ date: Date, today: Bool, compact: Bool) -> some View {
        let number = date.formatted(timeStyle.day())
        let badgeSize: CGFloat = compact ? 16 : 24
        let dateWidth = calendarPage == nil || compact ? badgeSize : calendarDateBadgeWidth(number)
        return HStack(spacing: compact ? 2 : 6) {
            Text(date.formatted(timeStyle.weekday(compact ? .narrow : .abbreviated)))
                .font(NewUITokens.font(.secondary, .medium))
                .foregroundStyle(tokens.muted)
            Text(number)
                .font(NewUITokens.font(.secondary, .semibold))
                .monospacedDigit()
                .foregroundStyle(today ? .white : tokens.text)
                .frame(width: today ? dateWidth : nil, height: badgeSize)
                .background(today ? tokens.today : .clear, in: Capsule())
        }
    }

    private func allDayRows(_ columns: [[ScheduleBlock]], widths: [CGFloat], axis: CGFloat, count: Int) -> some View {
        HStack(alignment: .top, spacing: 4) {
            if axis > 0 { Color.clear.frame(width: axis, height: 1) }
            ForEach(columns.indices, id: \.self) { index in
                VStack(spacing: 3) {
                    ForEach(columns[index]) { block in
                        event(block, width: widths[index] - 4, height: Metrics.minimumTarget)
                            .id(RevealTarget(eventID: block.id))
                    }
                }
                .frame(width: widths[index])
            }
        }
        .frame(height: CGFloat(count) * 27, alignment: .top)
        .onChange(of: focusedEvent) { _, id in
            if let id, columns.joined().contains(where: { $0.id == id }) {
                revealInHome(RevealTarget(eventID: id))
            }
        }
    }

    private func timedGrid(
        _ columns: [[Placement]], widths: [CGFloat], axis: CGFloat, hourLeading: CGFloat,
        viewport: CGFloat, baseHours: ClosedRange<Int>
    ) -> some View {
        let start = min(scale.hours.lowerBound, baseHours.lowerBound)
        let lastTarget = columns.joined().map { $0.frame.maxY }.max() ?? 0
        let lastLectureEnd = max(18, Int(ceil(lastTarget / hourHeight)))
        let fullEnd = max(lastLectureEnd, scale.hours.upperBound, baseHours.upperBound)
        // The padding hour after the last lecture is empty. It is dropped when it alone would make
        // the day scroll, so the whole day through the end of the last lecture shows.
        func height(through end: Int) -> CGFloat { CGFloat(end - start) * hourHeight + Metrics.gridMargin * 2 }
        let end = viewport < height(through: fullEnd) && viewport >= height(through: lastLectureEnd)
            ? lastLectureEnd : fullEnd
        let scrolls = calendarPage != nil || viewport >= hourHeight * 2 + Metrics.gridMargin * 2
        let visibleHours = scrolls ? Int((viewport - Metrics.gridMargin * 2) / hourHeight) : 0
        let extendedEnd = max(end, min(22, start + visibleHours))
        let spare = max(0, visibleHours - (extendedEnd - start))
        let extendedStart = start - 2 * min(spare / 2, max(0, start - 7) / 2)
        let top = CGFloat(extendedStart) * hourHeight - Metrics.gridMargin
        let gridHeight = CGFloat(extendedEnd - extendedStart) * hourHeight + Metrics.gridMargin * 2
        let placements = Dictionary(columns.joined().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let eventTop = selected.flatMap { placements[$0.id] }.map { $0.frame.minY - top }
        let opening = Opening(
            week: week.start, todayScroll: todayScroll, hasResult: week.hasResult,
            calendarDay: calendarPage?.mode == .day ? days.first?.date : nil
        )
        let labels = (extendedStart...extendedEnd).filter { $0 % 2 == scale.parity && $0 < 24 }
        let labelTops = labels.map { CGFloat($0) * hourHeight - top - Metrics.gridMargin }
        let viewportHeight = max(1, min(viewport, gridHeight))
        let visible = scrolls ? visibleGridTop...(visibleGridTop + viewportHeight) : 0...gridHeight
        let grid = ZStack(alignment: .topLeading) {
            hourLines(labels, leading: hourLeading, top: top, visible: visible)
            Rectangle().fill(tokens.hairline)
                .frame(width: 0.5, height: gridHeight)
                .padding(.leading, Metrics.axisLineX(axis: axis) - 0.25)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            HStack(alignment: .top, spacing: 4) {
                Color.clear.frame(width: axis)
                ForEach(days.indices, id: \.self) { index in
                    timedColumn(days[index], events: columns[index], width: widths[index],
                                top: top, height: gridHeight, visibleTop: visible.lowerBound)
                }
            }
        }
        .frame(height: gridHeight)
        return Group {
            if scrolls {
                ScrollViewReader { proxy in
                    ScrollView {
                        let target = eventTop.flatMap { y in
                            selected.flatMap { placements[$0.id] }.map {
                                Metrics.initialOffset(eventTop: y, eventHeight: $0.frame.height, viewport: viewport,
                                                      labelTops: labelTops)
                            }
                        } ?? 0
                        grid
                            .overlay(alignment: .topLeading) {
                                VStack(spacing: 0) {
                                    Color.clear.frame(height: target)
                                    Color.clear.frame(height: 1).id("home-schedule-opening")
                                }
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                            .id("home-schedule-grid")
                            .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .named("home-schedule-hours")).minY } action: {
                                visibleGridTop = $0
                            }
                    }
                    .coordinateSpace(name: "home-schedule-hours")
                    .onChange(of: opening, initial: true) { _, _ in
                        NewHomeInput.animate(nil) { proxy.scrollTo("home-schedule-opening", anchor: .top) }
                    }
                    .onChange(of: focusedEvent) { _, id in
                        guard let id, let frame = placements[id]?.frame, gridHeight > viewportHeight else { return }
                        let event = (frame.minY - top)...(frame.maxY - top)
                        guard let edge = Metrics.revealAnchor(event: event, viewport: visible) else { return }
                        // Align equal fractions of the grid and viewport to reach the desired offset.
                        // An event's positioned button has a different scroll target frame.
                        let offset = edge == .top ? event.lowerBound : event.upperBound - viewportHeight
                        let fraction = min(max(offset / (gridHeight - viewportHeight), 0), 1)
                        NewHomeInput.animate(nil) { proxy.scrollTo("home-schedule-grid", anchor: UnitPoint(x: 0.5, y: fraction)) }
                    }
                }
                .frame(height: viewportHeight)
            } else {
                grid.onChange(of: focusedEvent) { _, id in
                    if let id, placements[id] != nil { revealInHome(RevealTarget(eventID: id)) }
                }
            }
        }
    }

    private var axisWidth: CGFloat {
        (0..<24).map { labelWidth(hourLabel($0), weight: .medium) }.max() ?? 0
    }

    private func labelWidth(_ label: String, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NewUITokens.TextSize.secondary.rawValue, weight: weight)
        return ceil((label as NSString).size(withAttributes: [.font: font]).width)
    }

    private func hourLabel(_ hour: Int) -> String {
        // A shared day axis uses the local clock even on a week with a DST change.
        var style = timeStyle.hour()
        style.timeZone = .gmt
        return Date(timeIntervalSince1970: Double(hour) * 3600).formatted(style)
    }

    private func hourLines(
        _ labels: [Int], leading: CGFloat, top: CGFloat, visible: ClosedRange<CGFloat>
    ) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(labels, id: \.self) { hour in
                let center = CGFloat(hour) * hourHeight - top
                HStack(spacing: Metrics.labelGap) {
                    Text(hourLabel(hour))
                        .font(NewUITokens.font(.secondary, .medium))
                        .foregroundStyle(tokens.muted)
                        .fixedSize()
                        .frame(height: Metrics.gridMargin * 2)
                        .anchorPreference(key: NewHomeScheduleAxisBounds.self, value: .bounds) { [.hour(hour): $0] }
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                }
                .padding(.leading, leading)
                .opacity(visible.contains(center - Metrics.gridMargin) && visible.contains(center + Metrics.gridMargin) ? 1 : 0)
                .offset(y: center - Metrics.gridMargin)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func timedColumn(
        _ day: ScheduleDay, events: [Placement], width: CGFloat, top: CGFloat, height: CGFloat, visibleTop: CGFloat
    ) -> some View {
        let today = calendar.isDate(day.date, inSameDayAs: now)
        let nowY = CGFloat(WeekSchedule.hour(of: now, on: day.date, calendar: calendar)) * hourHeight
        let showNow = today && nowY >= top + Metrics.gridMargin && nowY <= top + height - Metrics.gridMargin
        return ZStack(alignment: .topLeading) {
            Color.clear
                .background {
                    if let calendarPage {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(today ? tokens.tint.opacity(0.6) : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture(perform: calendarPage.actions.clear)
                            .accessibilityHidden(true)
                    }
                }
            if showNow {
                Rectangle().fill(tokens.now).frame(height: 1)
                    .overlay(alignment: .leading) {
                        Circle().fill(tokens.now).frame(width: 6, height: 6).offset(x: -3)
                    }
                    .offset(y: nowY - top - 0.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            ForEach(events) { placement in
                let frame = placement.frame
                let crosses = showNow && (frame.minY..<frame.maxY).contains(nowY)
                interactiveEvent(placement.block, width: frame.width, height: frame.height,
                                 nowY: crosses ? nowY - frame.minY : nil,
                                 clippedTop: max(0, visibleTop - (frame.minY - top)))
                    .background {
                        // The positioned ForEach child spans the column. Target the button's bounds.
                        Color.clear
                            .id(RevealTarget(eventID: placement.id))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .position(x: frame.midX, y: frame.midY - top)
                    .zIndex(selected?.id == placement.id ? 1 : 0)
            }
        }
        .frame(width: width, height: height)
    }

    @ViewBuilder private func interactiveEvent(
        _ block: ScheduleBlock, width: CGFloat, height: CGFloat, nowY: CGFloat?, clippedTop: CGFloat
    ) -> some View {
        let button = event(block, width: width, height: height, nowY: nowY, clippedTop: clippedTop)
        if let calendarPage {
            button
                .modifier(NewCalendarDetailsModifier(showDetails: { showCalendarDetails(block) }))
                .popover(isPresented: Binding(
                    get: { calendarDetailsID == block.id },
                    set: { if !$0 && calendarDetailsID == block.id { calendarDetailsID = nil } }
                ), arrowEdge: .trailing) {
                    calendarPage.actions.eventDetails(block)
                        .onExitCommand { calendarDetailsID = nil }
                }
        } else {
            button
        }
    }

    private func showCalendarDetails(_ block: ScheduleBlock) {
        guard let calendarPage else { return }
        select(block)
        if calendarPage.actions.narrowDetails { calendarDetailsID = block.id }
    }

    private func event(
        _ block: ScheduleBlock, width: CGFloat, height: CGFloat, nowY: CGFloat? = nil, clippedTop: CGFloat = 0
    ) -> some View {
        // A block that starts above the scrolled grid keeps its label at the visible top.
        let visibleHeight = max(0, height - clippedTop)
        let hideContent = visibleHeight < Metrics.minimumTarget
        let text = ScheduledEventText(event: block.event, courses: model.courses)
        let lecture = calendarPage.map { _ in NewCalendarEventPresentation(block, model: model) }
        let isSelected = selected?.id == block.id
        let state: NewUITokens.EventState = isSelected ? .selected : block.end <= now ? .past : .upcoming
        let narrow = width < 90
        let lines = Metrics.lines(height: visibleHeight, narrow: narrow)
        let time = block.start.formatted(timeStyle.hour().minute())
        let compactTime = block.start.formatted(timeStyle.hour(.defaultDigits(amPM: .omitted)).minute())
        let heading = lecture?.heading ?? text.heading
        // An all-day chip spans its column, so it keeps its title and truncates it instead.
        let title = lecture?.symbol == nil && (narrow || (lines == 1 && !block.isAllDay))
            ? NewHomeNames.initials(heading, locale: locale) : heading
        let fill = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let when = block.isAllDay ? String(localized: "All day") : ScheduleWeek.timeLabel(for: block, as: .calendar)
        let hasNewMaterial = calendarPage == nil && lines > 1 &&
            model.hasNewHomeMaterial(in: model.plan(for: block.event, courseId: text.courseId), courseId: text.courseId)
        let planTitle = lecture?.plan?.name
        let exam = lecture?.isExam == true && state == .upcoming
        let personal = lecture?.symbol == "person" && state == .upcoming
        let fullDetails = [heading, planTitle ?? text.title, text.room, when,
                           hasNewMaterial ? String(localized: "New material") : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return NewHomeButton(
            keyboardFocused: focusedEvent == block.id, eventState: state, radius: 6,
            itemFocus: ($focusedEvent, block.id), action: {
                if calendarPage != nil { showCalendarDetails(block) } else { select(block) }
            }
        ) {
            // Keep the focus target's label mounted when its text crosses the scroll edge.
            eventLines(title, time: time, compactTime: compactTime, room: text.room,
                       state: state, lines: lines, narrow: narrow, hasNewMaterial: hasNewMaterial,
                       planTitle: planTitle, symbol: lecture?.symbol, inverted: exam)
                .opacity(hideContent ? 0 : 1)
                .transformPreference(NewHomeScheduleTextBounds.self) { bounds in
                    if hideContent { bounds.removeAll() }
                }
                .padding(.leading, lines == 1 ? 5 : narrow ? 7 : 11)
                .padding(.trailing, lines == 1 ? 1 : narrow ? 3 : 8)
                .padding(.top, lines == 1 ? 0 : narrow ? 4 : 6)
                .frame(width: width, height: visibleHeight, alignment: lines == 1 ? .leading : .topLeading)
                .frame(width: width, height: height, alignment: .bottom)
        }
        .background {
            fill.fill(exam ? tokens.text : personal ? tokens.card : tokens.eventBackground(state))
                .overlay {
                    if personal { fill.fill(tokens.tint) }
                }
                .overlay { fill.strokeBorder(tokens.eventHairline(state), lineWidth: 0.5) }
                .shadow(color: .black.opacity(isSelected ? 0.22 : 0), radius: 5, y: 3)
        }
        .overlay(alignment: .leading) {
            if let courseID = text.courseId, !exam {
                Rectangle().fill(tokens.courseColors(for: courseID).hue)
                    .overlay { tokens.eventStripeOverlay(state) }
                    .frame(width: 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipShape(fill)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlayPreferenceValue(NewHomeScheduleTextBounds.self) { bounds in
            if let nowY {
                GeometryReader { geometry in
                    let segments = Metrics.nowSegments(width: width, y: nowY, avoiding: bounds.map { geometry[$0] })
                    Path { path in
                        for segment in segments {
                            path.addRect(CGRect(x: segment.lowerBound, y: nowY - 0.5,
                                                width: segment.upperBound - segment.lowerBound, height: 1))
                        }
                    }
                    .fill(tokens.nowOverEvent)
                }
                .clipShape(fill)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(fullDetails)
        .help(fullDetails)
    }

    private func eventLines(
        _ title: String, time: String, compactTime: String, room: String?,
        state: NewUITokens.EventState, lines: Int, narrow: Bool, hasNewMaterial: Bool,
        planTitle: String? = nil, symbol: String? = nil, inverted: Bool = false
    ) -> some View {
        let secondary = inverted ? tokens.canvas : tokens.eventSecondary(state)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(secondary)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: lines == 1 && narrow ? 11 : 12, weight: .medium))
                    .lineLimit(lines >= 4 && !narrow && planTitle == nil ? 2 : 1)
                    .foregroundStyle(state == .past || inverted ? secondary : tokens.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Metrics.lineHeight)
                    .scheduleTextBounds()
                if hasNewMaterial {
                    Image(systemName: Symbol.material)
                        .font(.system(size: 10))
                        .foregroundStyle(secondary)
                        .scheduleTextBounds()
                }
            }
            if calendarPage != nil {
                if lines >= 2, let room {
                    eventRoom(room, narrow: narrow)
                        .font(NewUITokens.font(.secondary))
                        .foregroundStyle(secondary)
                }
                if lines >= (room == nil ? 2 : 3), !narrow, let planTitle {
                    Text(planTitle)
                        .font(NewUITokens.font(.secondary))
                        .foregroundStyle(secondary)
                        .lineLimit(lines >= 5 ? 2 : 1)
                        .scheduleTextBounds()
                }
            } else if lines >= 2 {
                let fullClock = clockLine(time)
                let clock = ViewThatFits(in: .horizontal) {
                    fullClock.fixedSize(horizontal: true, vertical: false)
                    clockLine(compactTime)
                }
                Group {
                    if let room {
                        ViewThatFits(in: .horizontal) {
                            if !narrow {
                                HStack(spacing: 9) {
                                    fullClock
                                    eventRoom(room, narrow: false)
                                }
                                .fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                clock
                                if lines >= 3 { eventRoom(room, narrow: narrow) }
                            }
                        }
                    } else {
                        clock
                    }
                }
                .font(NewUITokens.font(.secondary))
                .monospacedDigit()
                .foregroundStyle(secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func clockLine(_ time: String) -> some View {
        Text(time)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(height: Metrics.lineHeight)
            .scheduleTextBounds()
    }

    private func eventRoom(_ room: String, narrow: Bool) -> some View {
        HStack(spacing: 3) {
            if !narrow { Image(systemName: Symbol.room).font(.system(size: 10)) }
            if narrow, let split = room.lastIndex(where: \.isWhitespace) {
                let suffix = room[room.index(after: split)...]
                if suffix.contains(where: \.isNumber) {
                    ViewThatFits(in: .horizontal) {
                        Text(room).fixedSize()
                        HStack(spacing: 2) {
                            Text(room[..<split]).truncationMode(.tail)
                            Text(suffix).layoutPriority(1)
                        }
                    }
                } else {
                    Text(room).truncationMode(.middle)
                }
            } else {
                Text(room).truncationMode(narrow ? .middle : .tail)
            }
        }
        .lineLimit(1)
        .frame(height: Metrics.lineHeight)
        .scheduleTextBounds()
    }

    private func moveFocus(_ direction: MoveCommandDirection, columns: [[Placement]], widths: [CGFloat]) {
        let direction: Metrics.Direction = switch direction {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        @unknown default: .right
        }
        var frames: [String: CGRect] = [:]
        var x: CGFloat = 0
        for (events, width) in zip(columns, widths) {
            for event in events { frames[event.id] = event.frame.offsetBy(dx: x, dy: 0) }
            x += width + 4
        }
        guard let focusedEvent, let from = frames[focusedEvent],
              let id = Metrics.neighbor(from: from, toward: direction, in: frames),
              let event = columns.joined().first(where: { $0.id == id }) else { return }
        NewHomeInput.animate(nil) {
            self.focusedEvent = id
            if calendarDetailsID != nil { calendarDetailsID = id }
            select(event.block)
        }
    }
}

struct NewSchedulePeriodButtons: View {
    @Environment(\.colorScheme) private var scheme
    let actions: NewHomeSchedule.WeekControls
    var mode: NewCalendarMode?
    let isToday: Bool

    var body: some View {
        let previousLabel: LocalizedStringKey = switch mode {
        case .day: "Previous day"
        case .month: "Previous month"
        default: "Previous week"
        }
        let nextLabel: LocalizedStringKey = switch mode {
        case .day: "Next day"
        case .month: "Next month"
        default: "Next week"
        }
        return HStack(spacing: 0) {
            if mode != nil {
                button("chevron.backward", label: previousLabel, action: actions.previous)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            } else {
                button("chevron.backward", label: previousLabel, action: actions.previous)
            }
            button("circle.fill", label: "Today (T)", font: .system(size: 6),
                   enabled: !isToday, ink: NewUITokens(scheme: scheme).today, action: actions.today)
            if mode != nil {
                button("chevron.forward", label: nextLabel, action: actions.next)
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            } else {
                button("chevron.forward", label: nextLabel, action: actions.next)
            }
        }
        .background { NewHomeTodayShortcut(action: actions.today) }
    }

    private func button(
        _ symbol: String, label: LocalizedStringKey,
        font: Font = NewUITokens.font(.secondary, .medium), enabled: Bool = true, ink: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        NewHomeButton(action: action) {
            Image(systemName: symbol)
                .font(font)
                .modifier(OptionalInk(ink: ink))
                .opacity(enabled ? 1 : 0.4)
                .frame(width: NewHomeScheduleLayout.minimumTarget, height: NewHomeScheduleLayout.minimumTarget)
        }
        .disabled(!enabled)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    /// Sets a colour only when one is given, so other buttons keep the style's own ink.
    private struct OptionalInk: ViewModifier {
        let ink: Color?

        func body(content: Content) -> some View {
            if let ink { content.foregroundStyle(ink) } else { content }
        }
    }
}

struct NewHomeScheduleAxisBounds: PreferenceKey {
    enum Label: Hashable {
        case month
        case hour(Int)
    }

    static var defaultValue: [Label: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Label: Anchor<CGRect>], nextValue: () -> [Label: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct NewHomeScheduleTextBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }

    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    func scheduleTextBounds() -> some View {
        anchorPreference(key: NewHomeScheduleTextBounds.self, value: .bounds) { [$0] }
    }
}

enum NewHomeNames {
    static func initials(_ title: String, locale: Locale) -> String {
        let parts = title.split { !$0.isLetter && !$0.isNumber }
        let initials = parts.count == 1 ? String(parts[0].prefix(2)) : String(parts.prefix(2).compactMap(\.first))
        return initials.uppercased(with: locale)
    }
}
