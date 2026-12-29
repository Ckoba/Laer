import LaerCore
import SwiftUI

struct NewHomeScheduleScale: Equatable {
    let hours: ClosedRange<Int>
    let parity: Int

    init(days: [ScheduleDay], calendar: Calendar) {
        hours = WeekSchedule.clockHours(for: days, calendar: calendar)
        let starts = days.flatMap(\.blocks).filter { !$0.isAllDay }.map {
            calendar.component(.hour, from: $0.start)
        }
        let odd = starts.count { $0 % 2 == 1 }
        parity = odd > starts.count - odd ? 1 : 0
    }

    var labels: [Int] { hours.filter { $0 % 2 == parity && $0 < 24 } }

    /// Where a block is drawn from: the hour line for a start up to 15 minutes past it, but never over one of `others`
    /// that ended by its real start, which would put the two side by side as if they overlapped.
    static func start(_ block: ScheduleBlock, among others: [ScheduleBlock] = [], on day: Date, calendar: Calendar) -> Double {
        let hour = WeekSchedule.clockHour(of: block.start, on: day, calendar: calendar)
        let line = hour.rounded(.down)
        guard hour - line <= 0.25 else { return hour }
        let ended = others.filter { $0.start < block.start && $0.end <= block.start }
            .map { WeekSchedule.clockHour(of: $0.end, on: day, calendar: calendar) }.max()
        return max(line, ended ?? line)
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
    /// The day of the month as the date label shows it, except that today's badge holds the bare number: a
    /// locale's ordinal period ("11.") sits off-centre inside the pill.
    static func dayNumber(_ date: Date, today: Bool, style: Date.FormatStyle, calendar: Calendar) -> String {
        guard today else { return date.formatted(style.day()) }
        return calendar.component(.day, from: date).formatted(.number.locale(style.locale).grouping(.never))
    }

    static let hourHeight: CGFloat = 36
    // The least an hour is drawn in Calendar's Day and Week, which grow their hours to fill the window (owner,
    // 16 Dec 2026, replacing the fixed Week height of 11 Dec): a shorter window scrolls. An hour block still fits
    // its title and time range.
    static let weekHourHeight: CGFloat = 40
    /// So tall an hour is never drawn that a short day's one lecture turns into a poster.
    static let calendarMaxHourHeight: CGFloat = 96
    /// A day with less than this many hours is spread over this many, then scrolls.
    static let calendarMinimumSpan = 6

    /// Calendar's hours for the shown days: from the hour of the first timed item to an hour after the last ends
    /// (never past midnight). Earlier and later hours are still in the grid and scroll into view. Without a timed
    /// item the working day, 08 to 18, and as far as the hour it is when today is shown.
    static func calendarHours(days: [ScheduleDay], now: Date, calendar: Calendar) -> ClosedRange<Int> {
        var first: Int?
        var last: Int?
        for day in days {
            for block in day.blocks where !block.isAllDay {
                let start = Int(WeekSchedule.clockHour(of: block.start, on: day.date, calendar: calendar).rounded(.down))
                let end = Int(WeekSchedule.clockHour(of: block.end, on: day.date, calendar: calendar).rounded(.up))
                first = min(first ?? start, start)
                last = max(last ?? end, end)
            }
        }
        guard let first, let last else {
            guard days.contains(where: { calendar.isDate($0.date, inSameDayAs: now) }) else { return 8...18 }
            let hour = calendar.component(.hour, from: now)
            return min(8, hour)...max(18, hour + 1)
        }
        return first...min(max(last + 1, first + 1), 24)
    }

    /// How tall an hour is drawn so `hours` fill `viewport` (the grid's own margins excluded), between the floor
    /// and the cap.
    static func calendarHourHeight(viewport: CGFloat, hours: Int) -> CGFloat {
        let span = CGFloat(max(hours, calendarMinimumSpan))
        return min(calendarMaxHourHeight, max(weekHourHeight, (viewport - gridMargin * 2) / span))
    }

    /// Where Calendar's grid opens: at the first hour, unless the selected event lies outside what that shows.
    static func calendarOpeningOffset(
        firstHour: Int, hourHeight: CGFloat, event: (top: CGFloat, height: CGFloat)?, viewport: CGFloat,
        labelTops: [CGFloat], maxOffset: CGFloat
    ) -> CGFloat {
        let base = min(CGFloat(firstHour) * hourHeight, max(0, maxOffset))
        guard let event, !(event.top >= base && event.top + event.height <= base + viewport) else { return base }
        return initialOffset(eventTop: event.top, eventHeight: event.height, viewport: viewport,
                             labelTops: labelTops, maxOffset: maxOffset)
    }
    /// Calendar's heading and controls, and the air under them before the weekdays.
    static let calendarControlsRow: CGFloat = Size.control + Space.s8
    static let minimumTarget: CGFloat = 24
    // Keep room for a five-character clock time beside the stripe, even in an overlapping lane.
    static let minimumTimedWidth: CGFloat = 45
    nonisolated static let gridMargin: CGFloat = 9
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

    /// The axis cell: wide enough for the month area, and for the hour labels plus their stubs.
    static func axisCellWidth(monthWidth: CGFloat, hourWidth: CGFloat) -> CGFloat {
        max(hourWidth + stubReserve, monthWidth)
    }

    /// The width each day's blocks use. When the last column is widened only so its header holds the
    /// week controls, its blocks keep the lane width of the other days and the extra room stays a margin
    /// under the controls, so one day never draws wider (or in a fuller form) than the rest. Lanes are
    /// compared one by one: a two-lane day elsewhere doesn't make the last day's single lane twice as wide.
    static func blockWidths(_ columns: [CGFloat], minimums: [CGFloat], lanes: [Int], widenedForControls: Bool) -> [CGFloat] {
        guard widenedForControls, columns.count > 1, lanes.count == columns.count, let last = columns.last,
              let lastMinimum = minimums.last,
              let lane = zip(columns, lanes).dropLast().map({ $0 / CGFloat(max(1, $1)) }).max() else { return columns }
        var widths = columns
        widths[widths.count - 1] = min(last, max(lane * CGFloat(max(1, lanes[lanes.count - 1])), lastMinimum))
        return widths
    }

    /// An hour's label shows only whole. The grid rests a fraction of a point off its hours, so a label level with
    /// the edge within a point counts as whole; without that the first hour lost its label.
    nonisolated static func showsHourLabel(center: CGFloat, visible: ClosedRange<CGFloat>) -> Bool {
        center - gridMargin >= visible.lowerBound - 1 && center + gridMargin <= visible.upperBound + 1
    }

    /// How strongly a block is drawn as the top edge of the scrolled grid cuts it. Once its words are gone (under 24 pt
    /// left) it fades out, so a lecture ending on the first hour shown leaves no strip above that hour's line.
    static func topEdgeOpacity(height: CGFloat, clippedTop: CGFloat) -> Double {
        guard clippedTop > 0 else { return 1 }
        let half = minimumTarget / 2
        return Double(min(1, max(0, (height - clippedTop - half) / half)))
    }

    enum Direction {
        case left, right, up, down

        init(_ command: MoveCommandDirection) {
            self = switch command {
            case .left: .left
            case .right: .right
            case .up: .up
            case .down: .down
            @unknown default: .right
            }
        }
    }

    /// Timed blocks fall back to initials when they are narrow or one line tall. An all-day chip spans its
    /// column and is one line by design, so it keeps the start of its title (truncated) rather than
    /// two letters nobody can place.
    static func usesInitials(isAllDay: Bool, narrow: Bool, lines: Int, hasSymbol: Bool) -> Bool {
        !hasSymbol && !isAllDay && (narrow || lines == 1)
    }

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

    /// Where the grid opens. `maxOffset` is how far it can scroll at all: a grid only a few points taller than
    /// its viewport must not open nudged by those points, which would cut the first hour label in half.
    static func initialOffset(
        eventTop: CGFloat, eventHeight: CGFloat, viewport: CGFloat, labelTops: [CGFloat] = [],
        maxOffset: CGFloat = .infinity
    ) -> CGFloat {
        let leadingSpace = min(hourHeight, max(viewport - eventHeight, 0))
        let target = min(max(0, eventTop - leadingSpace), max(0, maxOffset))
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
    @State private var scrollTracker = NewScheduleScrollTracker()
    @State private var periodDirection = PeriodSlideDirection()
    @State private var scrollOffset = NewScheduleScrollOffset()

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
    /// Home's: Calendar says itself that a read failed.
    var retry: (() -> Void)?
    var calendarPage: CalendarPage?

    struct CalendarPage {
        let days: [ScheduleDay]
        let mode: NewCalendarMode
        let isToday: Bool
        let deadlines: [Date: [StudyTask]]
        let selectedTaskID: Int?
        let actions: NewCalendarGridActions
        /// The view switch and What's due, in the row of the heading and the period controls when there is room.
        var accessory: AnyView?
    }

    struct WeekControls {
        let previous: () -> Void
        let today: () -> Void
        let next: () -> Void
    }

    /// A resting offset of the sideways scroll, marked in the content so it can be scrolled to exactly. Lining up a
    /// fraction of the day's header with the same fraction of the viewport came to rest between columns.
    private struct ColumnStop: Hashable {
        let offset: CGFloat
    }

    private static func stopMarkers(_ stops: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(zip(stops, stops.dropFirst() + [(stops.last ?? 0) + 1])), id: \.0) { stop, next in
                Color.clear.frame(width: next - stop, height: 1).id(ColumnStop(offset: stop))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    struct RevealTarget: Hashable {
        let eventID: String
    }

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
    private var days: [ScheduleDay] { calendarPage?.days ?? week.visibleDays(on: .home, calendar: calendar) }
    private var isCalendarWeek: Bool { calendarPage?.mode == .week }
    /// Calendar's Day and Week keep the period's heading and its controls in a row above the grid, as Month does.
    private func separateControls(_ tracks: [DayTracks]) -> Bool {
        calendarPage != nil || homeControlsNeedOwnRow(tracks) || monthNeedsOwnRow
    }
    /// Day's heading names the date, so the grid has no date row of its own, only a gap under the heading.
    private var dayHeaderHeight: CGFloat { calendarPage?.mode == .day ? Metrics.headerGridGap : Metrics.headerHeight }
    /// Home keeps ‹ • › in the last day's header while the week fits. When sharing that header would make the
    /// week scroll sideways, the controls take a row of their own above it, so no date ever sits under them.
    private func homeControlsNeedOwnRow(_ tracks: [DayTracks]) -> Bool {
        guard calendarPage == nil, weekControls != nil, !days.isEmpty else { return false }
        let minimums = columnMinimums(tracks, controls: NewSchedulePeriodButtons.width)
        return minimumInnerWidth(minimums, axis: axisCellWidth, controls: 0) + scheduleInset * 2 > width
    }
    private var scheduleInset: CGFloat { calendarPage == nil ? Metrics.inset : 10 }
    private var hourHeight: CGFloat {
        guard calendarPage != nil else { return Metrics.hourHeight }
        // Calendar's hours fill what the window leaves under the headings (owner, 16 Dec 2026).
        let header = dayHeaderHeight + controlsRowHeight(true)
        let range = calendarRange
        return Metrics.calendarHourHeight(viewport: availableHeight - header - stripHeight,
                                          hours: range.upperBound - range.lowerBound)
    }
    /// The row of the period's heading and controls above the grid, as tall as the view switch when it shares it.
    private func controlsRowHeight(_ separateControls: Bool) -> CGFloat {
        guard separateControls else { return 0 }
        if calendarPage != nil { return Metrics.calendarControlsRow }
        return Metrics.minimumTarget
    }
    /// Calendar's first hour to its last, the span the hours are sized to.
    private var calendarRange: ClosedRange<Int> { Metrics.calendarHours(days: days, now: now, calendar: calendar) }
    private var blocks: [ScheduleBlock] { days.flatMap(\.blocks) }
    /// Week's all-day and deadline strip takes only the rows it uses, so no empty band sits above the hours.
    private var stripHeight: CGFloat {
        guard let calendarPage else { return 0 }
        return NewCalendarDeadlineStrip.height(days: days, deadlines: calendarPage.deadlines)
    }

    /// The day the selected lecture is on, once the shown days hold it.
    private var selectedDay: ScheduleDay.ID? {
        guard let selected else { return nil }
        return days.first { $0.blocks.contains { $0.id == selected.id } }?.id
    }
    /// Calendar's column for today, where nothing is selected to bring into view.
    private var todayColumn: ScheduleDay.ID? {
        guard calendarPage != nil else { return nil }
        return days.first { calendar.isDate($0.date, inSameDayAs: now) }?.id
    }
    private static let scrollSpace = "schedule-scroll"

    /// The hours stay in place as the days pass under them, so a day rests against the hours, not the window's edge.
    private func columnSnap(widths: [CGFloat], axis: CGFloat, innerWidth: CGFloat) -> NewScheduleColumnSnap {
        let hours = scheduleInset + axis + Metrics.axisGap
        var leading: CGFloat = 0
        var leadings: [CGFloat] = []
        for width in widths {
            leadings.append(leading)
            leading += width + 4
        }
        return NewScheduleColumnSnap(
            leadings: leadings, widths: widths, inset: scheduleInset, viewport: width - hours,
            contentWidth: innerWidth + scheduleInset * 2 - hours
        )
    }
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

        var laneCount: Int { events.map(\.lanes).max() ?? 1 }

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
        /// A resized Calendar window re-opens at its first hour, as its hours are drawn taller or shorter.
        let hourHeight: Int
    }

    var body: some View {
        let _ = NewScheduleRenders.noteScheduleBody()
        let timed = calendarPage != nil || blocks.contains { !$0.isAllDay }
        let axis = axisCellWidth
        let tracks = days.map(dayTracks)
        // Laying out the days' lectures is a good part of a redraw, so what follows from it is worked out here, once.
        let separateControls = separateControls(tracks)
        let weekControlsWidth = weekControls == nil || separateControls ? 0 : NewSchedulePeriodButtons.width
        let minimumWidths = squeezed(columnMinimums(tracks, controls: weekControlsWidth), axis: axis)
        let minimum = minimumInnerWidth(minimumWidths, axis: axis, controls: weekControlsWidth)
        let innerWidth = max(minimum, width - scheduleInset * 2)
        let scrollsHorizontally = innerWidth + scheduleInset * 2 > width
        let compactColumns = Set(tracks.indices.filter { isEmptyWeekend(tracks[$0].day) })
        let available = innerWidth - axis - Self.gapWidth(days: days.count)
        let trackWidths = trackWidths(minimumWidths, available: available, compact: compactColumns, controls: weekControlsWidth)
        let blockWidths = Metrics.blockWidths(
            trackWidths, minimums: tracks.map(\.minimumWidth), lanes: tracks.map(\.laneCount),
            widenedForControls: weekControlsWidth > 0
        )
        let content = scheduleContent(tracks, widths: trackWidths, blockWidths: blockWidths, axis: axis, timed: timed,
                                      pinsHours: scrollsHorizontally, controls: weekControlsWidth,
                                      controlsRow: controlsRowHeight(separateControls))
            .frame(width: innerWidth, alignment: .leading)
        // The whole grid, axis and weekday row included, slides to a new week or day; the
        // controls and the month label above it stay put. One slide covers both layouts, so a
        // week that scrolls sideways still slides in after one that fits, and back.
        let period = calendarPage?.mode == .day ? days.first?.date ?? week.start : week.start
        VStack(alignment: .leading, spacing: 0) {
            if separateControls, weekControls != nil || monthNeedsOwnRow {
                HStack {
                    if calendarPage != nil { periodHeading.padding(.leading, -scheduleInset) } else if monthNeedsOwnRow { monthLabel }
                    Spacer(minLength: 0)
                    if let weekControls { periodButtons(weekControls) }
                    if let accessory = calendarPage?.accessory { accessory.padding(.leading, Space.s8) }
                }
                .frame(minHeight: controlsRowHeight(separateControls), alignment: .top)
                .padding(.horizontal, scheduleInset)
            }
            Group {
                if scrollsHorizontally {
                    ScrollViewReader { proxy in
                        // Rests on whole day columns: never a day cut at the leading edge (see NewScheduleColumnSnap).
                        let snap = columnSnap(widths: trackWidths, axis: axis, innerWidth: innerWidth)
                        // A day brought into view lands on a column boundary; from a day already whole, nothing moves.
                        let reveal: (ScheduleDay.ID) -> Void = { id in
                            guard let index = days.firstIndex(where: { $0.id == id }) else { return }
                            guard snap.isActive else {
                                NewHomeInput.animate(nil) { proxy.scrollTo(id) }
                                return
                            }
                            guard let stop = snap.stop(forColumn: index, from: scrollOffset.value) else {
                                scrollOffset.landing = (days[index].date, scrollOffset.value)
                                return
                            }
                            scrollOffset.landing = (days[index].date, stop)
                            NewHomeInput.animate(nil) { proxy.scrollTo(ColumnStop(offset: stop), anchor: .leading) }
                        }
                        ScrollView(.horizontal) {
                            content
                                .padding(.leading, scheduleInset)
                                .padding(.trailing, scheduleInset + snap.trailingPadding)
                                .background(alignment: .topLeading) { Self.stopMarkers(snap.stops) }
                                .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .named(Self.scrollSpace)).minX } action: {
                                    scrollOffset.value = $0
                                }
                        }
                        .coordinateSpace(name: Self.scrollSpace)
                        .scrollTargetBehavior(NewScheduleColumnScroll(stops: snap.stops))
                        .onChange(of: focusedEvent) { _, id in
                            guard let day = days.first(where: { $0.blocks.contains { $0.id == id } }) else { return }
                            reveal(day.id)
                        }
                        // Events arriving or a resize change the columns' widths under a resting week: it rests
                        // again on a whole column, still showing the day it was brought to.
                        .onChange(of: snap) { _, snap in
                            let landed = scrollOffset.landedDay
                            guard let stop = snap.rest(from: scrollOffset.value, showing: days.firstIndex { $0.date == landed }) else { return }
                            if let landed { scrollOffset.landing = (landed, stop) }
                            NewHomeInput.animate(nil) { proxy.scrollTo(ColumnStop(offset: stop), anchor: .leading) }
                        }
                        // On open and on Today the selected lecture's day comes into view, on Home as in
                        // Calendar: a narrow week beside the reader otherwise opens on Monday. Calendar
                        // with nothing selected brings today's column in instead.
                        .onChange(of: todayScroll, initial: true) { _, _ in
                            guard let day = selectedDay ?? todayColumn else { return }
                            reveal(day)
                        }
                        // And when that day first becomes known or changes, such as a week whose events arrive
                        // after it is shown. Only then, so a sideways scroll by hand stays where it was left.
                        .onChange(of: selectedDay) { _, day in
                            if let day { reveal(day) }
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

    /// A weekend day with nothing timed: all-day items and deadlines alone don't widen it.
    private func isEmptyWeekend(_ day: ScheduleDay) -> Bool {
        isCalendarWeek && calendar.isDateInWeekend(day.date) && day.blocks.allSatisfy(\.isAllDay)
    }

    /// The least each day's column can be. The last shares its header with the week controls and only keeps room for
    /// its compact date beside them, so the narrowest weeks scroll no sooner; `trackWidths` widens it where there is room.
    private func columnMinimums(_ tracks: [DayTracks], controls: CGFloat) -> [CGFloat] {
        tracks.enumerated().map { index, track in
            if isCalendarWeek {
                return max(track.minimumWidth, fullWeekdayWidth(track.day.date, width: .infinity))
            }
            guard controls > 0, index == tracks.count - 1 else { return track.minimumWidth }
            return max(track.minimumWidth, 40 + controls)
        }
    }

    /// Calendar's week that is only a few points too wide gives them up between its days. Scrolled to today at its end, it
    /// rested on the next whole day and showed no Monday, with nothing to say so (27 Dec 2026).
    private func squeezed(_ minimumWidths: [CGFloat], axis: CGFloat) -> [CGFloat] {
        guard isCalendarWeek, !minimumWidths.isEmpty else { return minimumWidths }
        let excess = minimumInnerWidth(minimumWidths, axis: axis, controls: 0) + scheduleInset * 2 - width
        let share = excess / CGFloat(minimumWidths.count)
        // More than this and the day names would touch the next day.
        guard share > 0, share <= 4 else { return minimumWidths }
        return minimumWidths.map { $0 - share - 0.01 }
    }

    /// The gaps after the axis and between the days.
    private static func gapWidth(days: Int) -> CGFloat { CGFloat(max(1, days)) * 4 }

    private func minimumInnerWidth(_ minimumWidths: [CGFloat], axis: CGFloat, controls: CGFloat) -> CGFloat {
        minimumWidths.reduce(0, +) + axis + Self.gapWidth(days: minimumWidths.count)
            + (minimumWidths.isEmpty ? controls : 0)
    }

    /// The day columns' widths. The last column shares its header with ‹ • ›, so it widens to hold its full weekday
    /// beside them, but only when every day then shows its full weekday; otherwise all days keep the plain widths.
    private func trackWidths(_ minimumWidths: [CGFloat], available: CGFloat, compact: Set<Int>, controls: CGFloat) -> [CGFloat] {
        let plain = columnWidths(minimumWidths, available: available, compact: compact)
        guard !isCalendarWeek, controls > 0, let last = days.indices.last,
              last == minimumWidths.count - 1 else { return plain }
        var widths = minimumWidths
        // Measured with the leading the label will get in the widened column, as `headerIsCompact` measures it.
        let date = days[last].date
        let label = fullWeekdayWidth(date, width: fullWeekdayWidth(date, width: 0))
        widths[last] = max(widths[last], label + controls)
        guard widths.reduce(0, +) <= available else { return plain }
        let widened = columnWidths(widths, available: available, compact: compact)
        return headerIsCompact(widened, controls: controls) ? plain : widened
    }

    /// One weekday form for the whole row: if any day needs the narrow form, every day uses it.
    private func headerIsCompact(_ widths: [CGFloat], controls: CGFloat) -> Bool {
        !isCalendarWeek && days.indices.contains { index in
            let reservedWidth = index == widths.count - 1 ? controls : 0
            let width = widths[index] - reservedWidth
            return fullWeekdayWidth(days[index].date, width: width) > width
        }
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
        // On the clock's hours, as the lines are. An event over the hour the clocks go back may end before it starts there.
        let ends = timed.map { block in
            day.date.addingTimeInterval(WeekSchedule.clockHour(of: block.end, on: day.date, calendar: calendar) * 3600)
        }
        let drawing = zip(timed, ends).map { block, end in
            var adjusted = block
            let start = NewHomeScheduleScale.start(block, among: timed, on: day.date, calendar: calendar)
            adjusted.start = day.date.addingTimeInterval(start * 3600)
            // Reserve enough lane space for the actual hit target, including short events.
            adjusted.end = max(end, adjusted.start.addingTimeInterval(Double((Metrics.minimumTarget + 2) / pointsPerSecond)))
            return adjusted
        }
        let lanes = ScheduleWeek.lanes(drawing)
        return DayTracks(day: day, events: zip(zip(timed, ends), drawing).map { timed, adjusted in
            let (block, end) = timed
            let lane = lanes[adjusted.id] ?? (0, 1)
            let start = CGFloat(adjusted.start.timeIntervalSince(day.date)) * pointsPerSecond + 1
            let height = max(Metrics.minimumTarget, CGFloat(end.timeIntervalSince(adjusted.start)) * pointsPerSecond - 2)
            return (block, start, height, lane.index, lane.count)
        })
    }

    private func scheduleContent(
        _ tracks: [DayTracks], widths: [CGFloat], blockWidths: [CGFloat], axis: CGFloat, timed: Bool,
        pinsHours: Bool, controls: CGFloat, controlsRow: CGFloat
    ) -> some View {
        let columns = zip(tracks, blockWidths).map { $0.placements(in: $1) }
        let allDay = tracks.map { $0.day.blocks.filter(\.isAllDay) }
        let allDayCount = allDay.map(\.count).max() ?? 0
        let baseHours = WeekSchedule.clockHours(for: days, calendar: calendar)
        let hours = min(scale.hours.lowerBound, baseHours.lowerBound)...max(scale.hours.upperBound, baseHours.upperBound)
        return VStack(alignment: .leading, spacing: 0) {
            dayHeader(widths: widths, axis: axis, controls: controls)
                .overlay(alignment: .leading) {
                    if pinsHours {
                        hoursCover(axis: axis) {
                            if calendarPage == nil, !monthNeedsOwnRow { monthLabel.frame(width: axis, alignment: .leading) }
                        }
                    }
                }
            Group {
                if let calendarPage {
                    NewCalendarDeadlineStrip(
                        days: days, widths: widths, axis: axis, deadlines: calendarPage.deadlines, selectedEvent: selected,
                        selectedTaskID: calendarPage.selectedTaskID, now: now, actions: calendarPage.actions
                    )
                } else if allDayCount > 0 {
                    allDayRows(allDay, widths: blockWidths, axis: axis, count: allDayCount)
                }
            }
            .overlay(alignment: .leading) { if pinsHours { hoursCover(axis: axis) { EmptyView() } } }
            if timed {
                let headerGap = allDayCount == 0 && calendarPage == nil ? Metrics.headerGridGap : 0
                let strip = calendarPage == nil ? CGFloat(allDayCount) * 27 : stripHeight
                // The line under a saved week that could not be refreshed stays in view.
                let failureLine = savedWeekFailure == nil ? 0 : Size.control
                let viewport = availableHeight - dayHeaderHeight - strip - headerGap - controlsRow - failureLine
                timedGrid(columns, widths: blockWidths, axis: axis,
                          viewport: viewport, hours: hours, pinsHours: pinsHours)
                    .padding(.top, headerGap)
                    .overlay(alignment: .top) {
                        if let calendarPage, week.hasResult, !week.state.isIncomplete,
                           week.state.phase == .idle, blocks.isEmpty,
                           !days.contains(where: { calendarPage.deadlines[$0.date] != nil }) {
                            Text(calendarPage.mode == .day ? "No events on this day" : "No events this week")
                                .font(NewUITokens.font(.secondary))
                                .foregroundStyle(tokens.cardMuted)
                                .padding(.top, 36)
                                .allowsHitTesting(false)
                        }
                    }
            }
            if calendarPage == nil, blocks.isEmpty {
                if week.hasResult, case .idle = week.state.phase {
                    Text("No lectures this week")
                        .font(NewUITokens.font(.content))
                        .foregroundStyle(tokens.muted)
                        .padding(.top, 16)
                } else {
                    EmptyState(state: week.state, empty: "No lectures this week")
                    retryButton
                }
            } else if let savedWeekFailure {
                HStack(spacing: Space.s8) {
                    Text(savedWeekFailure).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted).lineLimit(1)
                    retryButton
                }
                .frame(height: Size.control)
            }
        }
        .onMoveCommand { direction in
            if calendarPage != nil {
                moveFocus(direction, columns: columns, widths: widths)
                return
            }
            let top = CGFloat(hours.lowerBound) * hourHeight - CGFloat(allDayCount) * 27 - Metrics.gridMargin
            let placements = columns.indices.map { index in
                allDay[index].enumerated().map { row, block in
                    Placement(block: block, frame: CGRect(x: 2, y: top + CGFloat(row) * 27,
                                                           width: blockWidths[index] - 4, height: Metrics.minimumTarget))
                } + columns[index]
            }
            moveFocus(direction, columns: placements, widths: widths)
        }
    }

    /// Why Home's week, drawn from its saved copy, could not be refreshed.
    private var savedWeekFailure: String? {
        guard calendarPage == nil, !blocks.isEmpty, case .failed(let message) = week.state.phase else { return nil }
        return message
    }

    /// Under a week that could not be read, unless the person has to sign in first.
    @ViewBuilder private var retryButton: some View {
        if let retry, case .failed(let message) = week.state.phase, message != AppModel.signedOutMessage {
            NewUIEmptyAction(title: "Retry", small: true, action: retry)
                .accessibilityIdentifier("home.redesigned.schedule.retry")
        }
    }

    private func dayHeader(widths: [CGFloat], axis: CGFloat, controls: CGFloat) -> some View {
        HStack(spacing: 4) {
            if calendarPage != nil || monthNeedsOwnRow {
                Color.clear.frame(width: axis)
                    .accessibilityHidden(true)
            } else {
                monthLabel.frame(width: axis, alignment: .leading)
            }
            let compact = headerIsCompact(widths, controls: controls)
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                // Leave room for the last date to scroll clear of the pinned controls.
                let reservedWidth = index == widths.count - 1 ? controls : 0
                dayHeaderLabel(day.date, width: widths[index] - reservedWidth, compact: compact)
                    .background(alignment: .leading) {
                        Color.clear.frame(width: widths[index])
                            .id(day.id)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
            }
        }
        .frame(height: dayHeaderHeight)
    }

    @ViewBuilder private func dayHeaderLabel(_ date: Date, width: CGFloat, compact: Bool) -> some View {
        if calendarPage?.mode == .day {
            Color.clear.frame(width: width, height: 0)
        } else if let calendarPage, calendarPage.mode == .week {
            NewHomeButton(radius: Radius.m, chromeInset: -Space.s2, action: { calendarPage.actions.openDay(date) }) {
                weekday(date, today: calendar.isDate(date, inSameDayAs: now), compact: false)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, Space.s6)
                    .frame(minHeight: Metrics.minimumTarget)
            }
            // The fill holds the day's name, which keeps its place in the column.
            .padding(.leading, dayLabelLeading(width: width) - Space.s6)
            .frame(width: width, alignment: .leading)
            .accessibilityLabel(date.formatted(timeStyle.weekday(.wide).month().day()))
            .help(date.formatted(timeStyle.weekday(.wide).month(.wide).day()))
        } else {
            dayLabel(date, width: width, compact: compact)
        }
    }

    private func dayLabelLeading(width: CGFloat) -> CGFloat { width < 90 ? 10 : 13 }

    /// The width the full "Mon 7" label needs in a column, inset included.
    private func fullWeekdayWidth(_ date: Date, width: CGFloat) -> CGFloat {
        let today = calendar.isDate(date, inSameDayAs: now)
        let number = Metrics.dayNumber(date, today: today, style: timeStyle, calendar: calendar)
        let numberWidth = today ? badgeWidth(number, compact: false) : labelWidth(number, weight: .semibold, digits: true)
        return dayLabelLeading(width: width)
            + labelWidth(date.formatted(timeStyle.weekday(.abbreviated)), weight: .medium) + 6 + numberWidth
    }

    private func dayLabel(_ date: Date, width: CGFloat, compact: Bool) -> some View {
        let today = calendar.isDate(date, inSameDayAs: now)
        let leading = dayLabelLeading(width: width)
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
        let dates = days.isEmpty ? [week.start] : days.map(\.date)
        return NewCalendarMonth.scheduleTitles(days: dates, byMajority: calendarPage != nil, now: now,
                                               style: timeStyle, calendar: calendar)
    }

    /// A title naming a year that the axis column can't hold moves to the row above the grid (where Calendar's
    /// Week keeps it), so the year is never cut away. A narrow same-year "Mar – Apr" still shows "Mar" there.
    private var monthNeedsOwnRow: Bool {
        guard !isCalendarWeek, !days.isEmpty,
              days.contains(where: { !calendar.isDate($0.date, equalTo: now, toGranularity: .year) }) else { return false }
        let names = monthNames
        guard names.range != names.first else { return false }
        return labelWidth(names.range, weight: .semibold) > axisCellWidth
    }

    private var compactMonthLabel: Bool { calendarPage != nil || width < 480 }

    /// Measuring text is the schedule's costliest step and the result only follows the calendar, locale and label
    /// form, so each is measured once.
    private var monthAxisWidth: CGFloat {
        let key = AxisWidthKey(calendar: calendar, locale: locale, compact: compactMonthLabel)
        if let known = AxisWidthCache.month[key] { return known }
        let width = Metrics.monthAreaWidth(calendar: calendar, locale: locale, compact: key.compact) {
            labelWidth($0, weight: .semibold)
        }
        AxisWidthCache.month[key] = width
        return width
    }

    /// Calendar's heading for the period shown, in Month's heading style: the date in Day, the month or
    /// months in Week.
    private var periodHeading: some View {
        let dates = days.isEmpty ? [week.start] : days.map(\.date)
        let forever = Date.distantPast
        if calendarPage?.mode == .day, let date = dates.first {
            return NewCalendarPeriodHeading(
                titles: NewCalendarMonth.dayHeadings(date, now: now, style: timeStyle, calendar: calendar),
                help: NewCalendarMonth.dayHeadings(date, now: forever, style: timeStyle, calendar: calendar)[0])
        }
        return NewCalendarPeriodHeading(
            titles: NewCalendarMonth.weekHeadings(days: dates, now: now, style: timeStyle, calendar: calendar),
            help: NewCalendarMonth.weekHeadings(days: dates, now: forever, style: timeStyle, calendar: calendar)[0])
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
        .help(names.range)
    }

    private func periodButtons(_ actions: WeekControls) -> some View {
        NewSchedulePeriodButtons(
            actions: actions, mode: calendarPage?.mode,
            isToday: calendarPage?.isToday ?? (week.start == ScheduleWeek.start(of: now, calendar: calendar))
        )
    }

    /// Today's pill, which a two-digit date keeps clear of the edges of.
    private func badgeWidth(_ number: String, compact: Bool) -> CGFloat {
        max(compact ? 16 : 24, labelWidth(number, weight: .semibold, digits: true) + (compact ? 6 : 4))
    }

    private func weekday(_ date: Date, today: Bool, compact: Bool) -> some View {
        let number = Metrics.dayNumber(date, today: today, style: timeStyle, calendar: calendar)
        // The compact today circle keeps clear of its weekday letter.
        return HStack(spacing: compact ? Space.s4 : 6) {
            Text(date.formatted(timeStyle.weekday(compact ? .narrow : .abbreviated)))
                .font(NewUITokens.font(.secondary, .medium))
                .foregroundStyle(today ? tokens.text : tokens.muted)
            Text(number)
                .font(NewUITokens.font(.secondary, .semibold))
                .monospacedDigit()
                .foregroundStyle(today ? .white : tokens.text)
                .frame(width: today ? badgeWidth(number, compact: compact) : nil, height: compact ? 16 : 24)
                .background(today ? tokens.today : .clear, in: Capsule())
        }
    }

    private func allDayRows(_ columns: [[ScheduleBlock]], widths: [CGFloat], axis: CGFloat, count: Int) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Color.clear.frame(width: axis, height: 1)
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
        _ columns: [[Placement]], widths: [CGFloat], axis: CGFloat,
        viewport: CGFloat, hours: ClosedRange<Int>, pinsHours: Bool
    ) -> some View {
        let start = hours.lowerBound
        let lastTarget = columns.joined().map { $0.frame.maxY }.max() ?? 0
        let lastLectureEnd = max(18, Int(ceil(lastTarget / hourHeight)))
        let fullEnd = max(lastLectureEnd, hours.upperBound)
        // The padding hour after the last lecture is empty. It is dropped when it alone would make
        // the day scroll, so the whole day through the end of the last lecture shows.
        func height(through end: Int) -> CGFloat { CGFloat(end - start) * hourHeight + Metrics.gridMargin * 2 }
        let end = viewport < height(through: fullEnd) && viewport >= height(through: lastLectureEnd)
            ? lastLectureEnd : fullEnd
        let scrolls = calendarPage != nil || viewport >= hourHeight * 2 + Metrics.gridMargin * 2
        let visibleHours = scrolls ? Int((viewport - Metrics.gridMargin * 2) / hourHeight) : 0
        let homeEnd = max(end, min(22, start + visibleHours))
        let spare = max(0, visibleHours - (homeEnd - start))
        // Calendar holds the whole day, opening at its first item; Home holds the hours around its lectures.
        let extendedEnd = calendarPage != nil ? 24 : homeEnd
        let extendedStart = calendarPage != nil ? 0 : start - 2 * min(spare / 2, max(0, start - 7) / 2)
        let top = CGFloat(extendedStart) * hourHeight - Metrics.gridMargin
        let gridHeight = CGFloat(extendedEnd - extendedStart) * hourHeight + Metrics.gridMargin * 2
        let placements = Dictionary(columns.joined().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let event = selected.flatMap { placements[$0.id] }.map { (top: $0.frame.minY - top, height: $0.frame.height) }
        let opening = Opening(
            week: week.start, todayScroll: todayScroll, hasResult: week.hasResult,
            calendarDay: calendarPage?.mode == .day ? days.first?.date : nil,
            hourHeight: calendarPage == nil ? 0 : Int(hourHeight.rounded())
        )
        let labels = (extendedStart...extendedEnd).filter { $0 % 2 == scale.parity && $0 < 24 }
        let labelTops = labels.map { CGFloat($0) * hourHeight - top - Metrics.gridMargin }
        let viewportHeight = max(1, min(viewport, gridHeight))
        let trackedBlocks = columns.joined().map { (id: $0.id, top: $0.frame.minY - top, height: $0.frame.height) }
        scrollTracker.prepare(blocks: trackedBlocks, scrolls: scrolls, viewport: viewportHeight)
        let lines = hourLines(labels, top: top, scrolls: scrolls)
        let axisLine = Rectangle().fill(tokens.scheduleLine)
            .frame(width: 0.5, height: gridHeight)
            .padding(.leading, Metrics.axisLineX(axis: axis) - 0.25)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        let grid = ZStack(alignment: .topLeading) {
            lines
            axisLine
            HStack(alignment: .top, spacing: 4) {
                Color.clear.frame(width: axis)
                ForEach(days.indices, id: \.self) { index in
                    timedColumn(days[index], events: columns[index], width: widths[index],
                                top: top, height: gridHeight, scrolls: scrolls)
                }
            }
        }
        .frame(height: gridHeight)
        .overlay(alignment: .topLeading) {
            if pinsHours {
                hoursCover(axis: axis) {
                    ZStack(alignment: .topLeading) {
                        lines
                        axisLine
                    }
                    .frame(width: axis + Metrics.axisGap, height: gridHeight, alignment: .topLeading)
                    .clipped()
                }
            }
        }
        let target = calendarPage != nil
            ? Metrics.calendarOpeningOffset(
                firstHour: calendarRange.lowerBound, hourHeight: hourHeight,
                event: event,
                viewport: viewportHeight, labelTops: labelTops, maxOffset: gridHeight - viewportHeight)
            : event.map {
                Metrics.initialOffset(eventTop: $0.top, eventHeight: $0.height, viewport: viewport,
                                      labelTops: labelTops, maxOffset: gridHeight - viewportHeight)
            } ?? 0
        return Group {
            if scrolls {
                ScrollViewReader { proxy in
                    ScrollView {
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
                                scrollTracker.update(visibleGridTop: $0)
                                // Where the hours got shorter, macOS 27.2 pulls the old place in to fit them, and that
                                // takes the place of the scroll asked for. Then once more, and never against the person.
                                if scrollTracker.isOpening {
                                    scrollTracker.isOpening = false
                                    if abs($0 - target) > 1 {
                                        NewHomeInput.animate(nil) { proxy.scrollTo("home-schedule-opening", anchor: .top) }
                                    }
                                }
                            }
                    }
                    .coordinateSpace(name: "home-schedule-hours")
                    .modifier(NewScheduleEdgeFade(cut: calendarPage == nil ? scrollTracker.cut : nil, hours: axis + Metrics.axisGap))
                    .onChange(of: trackedBlocks.flatMap { [$0.top, $0.height] } + [viewportHeight], initial: true) { _, _ in
                        scrollTracker.refreshCut()
                    }
                    .onChange(of: opening, initial: true) { _, _ in
                        scrollTracker.isOpening = abs(scrollTracker.visibleGridTop - target) > 1
                        NewHomeInput.animate(nil) { proxy.scrollTo("home-schedule-opening", anchor: .top) }
                    }
                    .onChange(of: focusedEvent) { _, id in
                        guard let id, let frame = placements[id]?.frame, gridHeight > viewportHeight else { return }
                        let event = (frame.minY - top)...(frame.maxY - top)
                        let visible = scrollTracker.visibleGridTop...(scrollTracker.visibleGridTop + viewportHeight)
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

    /// The hour column where the days scroll sideways under it: what it holds, on the page's own colour, kept at the
    /// window's leading edge. It moves as it is drawn, so scrolling rebuilds nothing.
    private func hoursCover(axis: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        // The clear colour stands in where there is nothing to hold: a modifier on no view draws nothing.
        ZStack(alignment: .leading) {
            Color.clear
            content()
        }
        .frame(width: axis + Metrics.axisGap)
        .background { tokens.canvas.padding(.leading, -scheduleInset) }
        .contentShape(Rectangle())
        .visualEffect { [scheduleInset] content, geometry in
            content.offset(x: max(0, scheduleInset - geometry.frame(in: .named(Self.scrollSpace)).minX))
        }
    }

    private var axisCellWidth: CGFloat { Metrics.axisCellWidth(monthWidth: monthAxisWidth, hourWidth: hourLabelWidth) }

    private var hourLabelWidth: CGFloat {
        let key = AxisWidthKey(calendar: calendar, locale: locale, compact: false)
        if let known = AxisWidthCache.hours[key] { return known }
        let width = (0..<24).map { labelWidth(hourLabel($0), weight: .medium) }.max() ?? 0
        AxisWidthCache.hours[key] = width
        return width
    }

    private func labelWidth(_ label: String, weight: NSFont.Weight, digits: Bool = false) -> CGFloat {
        let size = NewUITokens.TextSize.secondary.rawValue
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        return ceil((label as NSString).size(withAttributes: [.font: font]).width)
    }

    private func hourLabel(_ hour: Int) -> String {
        // A shared day axis uses the local clock even on a week with a DST change.
        var style = timeStyle.hour()
        style.timeZone = .gmt
        return Date(timeIntervalSince1970: Double(hour) * 3600).formatted(style)
    }

    private func hourLines(_ labels: [Int], top: CGFloat, scrolls: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(labels, id: \.self) { hour in
                HStack(spacing: Metrics.labelGap) {
                    Text(hourLabel(hour))
                        .font(NewUITokens.font(.secondary, .medium))
                        .foregroundStyle(tokens.muted)
                        .fixedSize()
                        .frame(height: Metrics.gridMargin * 2)
                        .anchorPreference(key: NewHomeScheduleAxisBounds.self, value: .bounds) { [.hour(hour): $0] }
                    Rectangle().fill(tokens.scheduleLine).frame(height: 0.5)
                }
                .visualEffect { content, geometry in
                    // Without its own scroll, the grid is as tall as its hours and cuts none of them.
                    guard scrolls, let height = geometry.bounds(of: .scrollView(axis: .vertical))?.height else {
                        return content.opacity(1)
                    }
                    let center = geometry.frame(in: .scrollView(axis: .vertical)).midY
                    return content.opacity(Metrics.showsHourLabel(center: center, visible: 0...height) ? 1 : 0)
                }
                .offset(y: CGFloat(hour) * hourHeight - top - Metrics.gridMargin)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func timedColumn(
        _ day: ScheduleDay, events: [Placement], width: CGFloat, top: CGFloat, height: CGFloat, scrolls: Bool
    ) -> some View {
        let today = calendar.isDate(day.date, inSameDayAs: now)
        let nowY = CGFloat(WeekSchedule.clockHour(of: now, on: day.date, calendar: calendar)) * hourHeight
        let showNow = today && nowY >= top + Metrics.gridMargin && nowY <= top + height - Metrics.gridMargin
        return ZStack(alignment: .topLeading) {
            Color.clear
                .background {
                    if let calendarPage {
                        // Today is said by its red date and the time line; a band behind the column swallowed what was over.
                        Color.clear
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
                    .visualEffect { content, geometry in
                        // The dot shows whole or not at all, never as a sliver at the edge.
                        guard scrolls, let height = geometry.bounds(of: .scrollView(axis: .vertical))?.height else {
                            return content.opacity(1)
                        }
                        let center = geometry.frame(in: .scrollView(axis: .vertical)).midY
                        return content.opacity(center >= 3 && center <= height - 3 ? 1 : 0)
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
                                 clip: scrollTracker.clip(for: placement.id))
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
        _ block: ScheduleBlock, width: CGFloat, height: CGFloat, nowY: CGFloat?, clip: NewScheduleEventClip?
    ) -> some View {
        let button = event(block, width: width, height: height, nowY: nowY, clip: clip)
        if let calendarPage {
            button
                .modifier(NewCalendarDetailsModifier(showDetails: { showCalendarDetails(block) }))
                // Closing it returns the keyboard to the event it came from.
                .popover(isPresented: calendarPage.actions.details.isPresented(
                    .event(block.id), onClose: { focusedEvent = block.id }
                ), arrowEdge: .trailing) {
                    calendarPage.actions.eventDetails(block)
                        .onExitCommand { calendarPage.actions.details.wrappedValue = nil; focusedEvent = block.id }
                }
        } else {
            button
        }
    }

    private func showCalendarDetails(_ block: ScheduleBlock) {
        select(block)
        calendarPage?.actions.details.wrappedValue = .event(block.id)
    }

    private func event(
        _ block: ScheduleBlock, width: CGFloat, height: CGFloat, nowY: CGFloat? = nil,
        clip: NewScheduleEventClip? = nil
    ) -> some View {
        let _ = NewScheduleRenders.noteEventButton()
        let text = ScheduledEventText(event: block.event, courses: model.account?.courses.all ?? [])
        let lecture = calendarPage.map { _ in NewCalendarEventPresentation(block, model: model) }
        let isSelected = selected?.id == block.id
        let state: NewUITokens.EventState = isSelected ? .selected : block.end <= now ? .past : .upcoming
        let narrow = width < 90
        // The calendar's Day and Week name the whole range; Home names the start.
        let (time, compactTime) = calendarPage != nil && !block.isAllDay && block.end > block.start
            ? StudyDates.blockRange(block.start, block.end, calendar: calendar, locale: locale)
            : (full: block.start.formatted(timeStyle.hour().minute()),
               compact: block.start.formatted(timeStyle.hour(.defaultDigits(amPM: .omitted)).minute()))
        let heading = lecture?.heading ?? text.heading
        let look = NewScheduleBlockLook(tokens: tokens, state: state)
        let fill = RoundedRectangle(cornerRadius: NewScheduleBlockLook.radius, style: .continuous)
        let when = block.isAllDay ? String(localized: "All day") : StudyDates.timeRange(block.start, block.end)
        let eventHasNewMaterial = calendarPage == nil &&
            model.hasNewHomeMaterial(in: model.account?.content.plan(for: block.event, courseId: text.courseId), courseId: text.courseId)
        let planTitle = lecture?.plan?.name
        let exam = lecture?.isExam == true && state == .upcoming
        let personal = lecture?.symbol == Symbol.person && state == .upcoming
        let secondary = exam ? tokens.canvas : tokens.eventSecondary(state)
        let unclippedHasNewMaterial = eventHasNewMaterial && Metrics.lines(height: height, narrow: narrow) > 1
        let fullDetails = [heading, planTitle ?? text.title, text.room, when,
                           unclippedHasNewMaterial ? String(localized: "New material") : nil]
            .compactMap { $0 }.joined(separator: " · ")
        // Only Home's blocks fade at the grid's top edge.
        let fadeClip = calendarPage == nil ? clip : nil
        return NewHomeButton(
            keyboardFocused: focusedEvent == block.id, eventState: state, radius: NewScheduleBlockLook.radius,
            itemFocus: ($focusedEvent, block.id), action: {
                if calendarPage != nil { showCalendarDetails(block) } else { select(block) }
            }
        ) {
            EventLabelContent(
                clip: clip, isAllDay: block.isAllDay, isCalendarPage: calendarPage != nil,
                width: width, height: height, narrow: narrow, heading: heading,
                time: time, compactTime: compactTime, room: text.room, planTitle: planTitle,
                symbol: lecture?.symbol, state: state, exam: exam, secondary: secondary,
                eventHasNewMaterial: eventHasNewMaterial, tokens: tokens, locale: locale
            )
        }
        .background {
            fill.fill(exam ? tokens.text : personal ? tokens.card : look.fill)
                .overlay {
                    if personal { fill.fill(tokens.tint) }
                }
                .overlay { fill.strokeBorder(personal ? tokens.cardEdge : look.edge, lineWidth: 0.5) }
                .shadow(color: .black.opacity(isSelected ? 0.07 : 0), radius: 2.5, y: 1)
                .modifier(TopEdgeFadeModifier(clip: fadeClip, height: height))
        }
        .overlay(alignment: .leading) {
            if let courseID = text.courseId, !exam {
                Capsule().fill(tokens.courseColors(for: courseID).hue)
                    .opacity(look.barOpacity)
                    .frame(width: NewScheduleBlockLook.barWidth(narrow: narrow))
                    .padding(NewScheduleBlockLook.barInset(narrow: narrow))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(TopEdgeFadeModifier(clip: fadeClip, height: height))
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

    /// The room for words inside a Calendar block, its paddings taken off; nil where a name can't be read.
    private static func calendarTextSize(width: CGFloat, height: CGFloat, narrow: Bool) -> CGSize? {
        let size = CGSize(width: width - (narrow ? 10 : 16), height: height - (narrow ? 8 : 12))
        return size.width >= NewCalendarBlockText.minimumNameWidth ? size : nil
    }

    /// Leaf view that observes only its own block's `NewScheduleEventClip`, so scrolling never rebuilds
    /// unclipped or scrolled-past events, `NewHomeButton`, or `NewHomeSchedule.body`.
    private struct EventLabelContent: View {
        let clip: NewScheduleEventClip?
        let isAllDay: Bool
        let isCalendarPage: Bool
        let width: CGFloat
        let height: CGFloat
        let narrow: Bool
        let heading: String
        let time: String
        let compactTime: String
        let room: String?
        let planTitle: String?
        let symbol: String?
        let state: NewUITokens.EventState
        let exam: Bool
        let secondary: Color
        let eventHasNewMaterial: Bool
        let tokens: NewUITokens
        let locale: Locale

        private var ink: Color { exam ? secondary : tokens.eventTitle(state) }

        var body: some View {
            let _ = NewScheduleRenders.noteEventLabel()
            // A block that starts above the scrolled grid keeps its label at the visible top.
            let clippedTop = clip?.clippedTop ?? 0
            let visibleHeight = max(0, height - clippedTop)
            let hideContent = visibleHeight < Metrics.minimumTarget
            let lines = Metrics.lines(height: visibleHeight, narrow: narrow)
            let title = Metrics.usesInitials(isAllDay: isAllDay, narrow: narrow, lines: lines,
                                             hasSymbol: symbol != nil)
                ? NewHomeNames.initials(heading, locale: locale) : heading
            let hasNewMaterial = eventHasNewMaterial && lines > 1
            // Calendar's timed blocks of three lines or more hold the whole name and the plan (`NewCalendarBlockText`).
            let blockSize = !isCalendarPage || isAllDay || lines < 3 ? nil
                : NewHomeSchedule.calendarTextSize(width: width, height: visibleHeight, narrow: narrow)
            // Keep the focus target's label mounted when its text crosses the scroll edge.
            return Group {
                if let blockSize {
                    NewCalendarBlockText(
                        title: heading, time: time, compactTime: compactTime, room: room, planTitle: planTitle,
                        symbol: symbol, size: blockSize, ink: ink, secondary: secondary
                    )
                } else {
                    eventLines(title, lines: lines, hasNewMaterial: hasNewMaterial)
                }
            }
            .opacity(hideContent ? 0 : 1)
            .transformPreference(NewHomeScheduleTextBounds.self) { bounds in
                if hideContent { bounds.removeAll() }
            }
            .padding(.leading, narrow ? 8 : 11)
            .padding(.trailing, lines == 1 ? 1 : narrow ? 2 : 5)
            .padding(.top, lines == 1 ? 0 : narrow ? 4 : 5)
            .frame(width: width, height: visibleHeight, alignment: lines == 1 ? .leading : .topLeading)
            .frame(width: width, height: height, alignment: .bottom)
        }

        private func titleRow(_ title: String, wraps: Bool) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: GlyphSize.micro, weight: .medium))
                        .foregroundStyle(secondary)
                        .accessibilityHidden(true)
                }
                // A short name keeps the second line free, so the times of lectures side by side stand level.
                WholeWordName(name: title, native: .systemFont(ofSize: NewUITokens.TextSize.caption.rawValue, weight: .medium),
                              lines: wraps ? 2 : 1, reservesSpace: wraps) { shown in
                    Text(verbatim: shown).foregroundStyle(ink).scheduleTextBounds()
                }
                    .font(NewUITokens.font(.caption, .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Metrics.lineHeight)
            }
        }

        private func eventLines(_ title: String, lines: Int, hasNewMaterial: Bool) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                titleRow(title, wraps: lines >= 4 && !narrow && planTitle == nil)
                if lines >= 2 {
                    // Day and Week: time range, then room, dropped room first as the block shortens; Home: start time.
                    let fullClock = clockLine(time, hasNewMaterial: hasNewMaterial)
                    let clock = ViewThatFits(in: .horizontal) {
                        fullClock.fixedSize(horizontal: true, vertical: false)
                        clockLine(compactTime, hasNewMaterial: hasNewMaterial)
                    }
                    Group {
                        if let room {
                            ViewThatFits(in: .horizontal) {
                                // With a line of its own to take, the room always takes it, so blocks as tall read alike.
                                if !narrow, lines < 3 {
                                    HStack(spacing: 9) {
                                        fullClock
                                        NewScheduleRoom(room: room)
                                    }
                                    .fixedSize()
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    clock
                                    if lines >= 3 { NewScheduleRoom(room: room) }
                                }
                            }
                        } else {
                            clock
                        }
                    }
                    .font(NewUITokens.font(.secondary))
                    .monospacedDigit()
                    .foregroundStyle(secondary)
                    if lines >= (room == nil ? 3 : 4), !narrow, let planTitle {
                        Text(planTitle)
                            .font(NewUITokens.font(.secondary))
                            .foregroundStyle(secondary)
                            .lineLimit(lines >= 5 ? 2 : 1)
                            .scheduleTextBounds()
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }

        /// The new-material glyph follows the time, where it takes no room from the course's name.
        private func clockLine(_ time: String, hasNewMaterial: Bool) -> some View {
            HStack(spacing: Space.s4) {
                Text(time)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .scheduleTextBounds()
                if hasNewMaterial {
                    Image(systemName: Symbol.material)
                        .font(.system(size: GlyphSize.micro))
                        .scheduleTextBounds()
                }
            }
            .frame(height: Metrics.lineHeight)
        }
    }

    /// Only what is drawn fades on Home: the button stays for the keyboard and VoiceOver, which scroll it back in.
    private struct TopEdgeFadeModifier: ViewModifier {
        let clip: NewScheduleEventClip?
        let height: CGFloat

        func body(content: Content) -> some View {
            content.opacity(Metrics.topEdgeOpacity(height: height, clippedTop: clip?.clippedTop ?? 0))
        }
    }

    private func moveFocus(_ direction: MoveCommandDirection, columns: [[Placement]], widths: [CGFloat]) {
        var frames: [String: CGRect] = [:]
        var x: CGFloat = 0
        for (events, width) in zip(columns, widths) {
            for event in events { frames[event.id] = event.frame.offsetBy(dx: x, dy: 0) }
            x += width + 4
        }
        guard let focusedEvent, let from = frames[focusedEvent],
              let id = Metrics.neighbor(from: from, toward: .init(direction), in: frames),
              let event = columns.joined().first(where: { $0.id == id }) else { return }
        NewHomeInput.animate(nil) {
            self.focusedEvent = id
            select(event.block)
            if let details = calendarPage?.actions.details, details.wrappedValue != nil { details.wrappedValue = .event(id) }
        }
    }
}

/// A block's room, on one line that gives way on the campus and never on the number. Under the time a room needs no pin:
/// one on every block was noise.
struct NewScheduleRoom: View {
    let room: String

    var body: some View {
        Group {
            // The room number survives at any width; the campus or building before it gives way.
            if let split = room.lastIndex(where: \.isWhitespace) {
                let suffix = room[room.index(after: split)...]
                if suffix.contains(where: \.isNumber) {
                    // Each step is measured whole, so a campus cut to "No…" (read as "No") never shows:
                    // the whole room, then four letters of the campus, then the room number alone.
                    let campus = room[..<split]
                    ViewThatFits(in: .horizontal) {
                        Text(room).fixedSize()
                        if campus.count > 5 { Text("\(campus.prefix(4))… \(suffix)").fixedSize() }
                        Text(suffix).fixedSize()
                    }
                } else {
                    Text(room).truncationMode(.middle)
                }
            } else {
                Text(room).truncationMode(.middle)
            }
        }
        .lineLimit(1)
        .frame(height: NewHomeScheduleLayout.lineHeight)
        .scheduleTextBounds()
    }
}

struct NewSchedulePeriodButtons: View {
    @Environment(AppModel.self) private var model
    let actions: NewHomeSchedule.WeekControls
    var mode: NewCalendarMode?
    let isToday: Bool
    /// Home's narrow column steps by day, not by week.
    var dayLabels = false

    var body: some View {
        let labels: (previous: LocalizedStringKey, next: LocalizedStringKey) = switch mode ?? (dayLabels ? .day : .week) {
        case .day: ("Previous day", "Next day")
        case .week: ("Previous week", "Next week")
        case .month: ("Previous month", "Next month")
        }
        let previous = button("chevron.backward", label: labels.previous, action: actions.previous)
        let next = button("chevron.forward", label: labels.next, action: actions.next)
        // Today leads the arrows, so they stay together and its room, when empty, is on the outside.
        return HStack(spacing: 0) {
            todayButton
            if mode != nil {
                previous.shortcut(.previousPeriod)
                next.shortcut(.nextPeriod)
            } else {
                previous
                next
            }
        }
        .background { NewHomeTodayShortcut(isCovered: { [model] in model.pageIsCovered }, action: actions.today) }
    }

    /// The word Today, only away from today. Its room is kept, so the arrows never move.
    private var todayButton: some View {
        NewHomeButton(action: actions.today) {
            Text("Today")
                .font(NewUITokens.font(.secondary, .medium))
                .lineLimit(1)
                .frame(width: Self.todayWidth, height: NewHomeScheduleLayout.minimumTarget)
        }
        .opacity(isToday ? 0 : 1)
        .disabled(isToday)
        .accessibilityHidden(isToday)
        .accessibilityLabel(Text("Today (T)"))
        .help(Text("Today (T)"))
    }

    static let todayWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: TypeScale.caption, weight: .medium)
        let word = (String(localized: "Today") as NSString).size(withAttributes: [.font: font]).width
        return max(NewHomeScheduleLayout.minimumTarget, ceil(word) + Space.s8)
    }()
    /// Today and the two arrows.
    static var width: CGFloat { NewHomeScheduleLayout.minimumTarget * 2 + todayWidth + 4 }

    private func button(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        NewHomeButton(action: action) {
            Image(systemName: symbol)
                .font(NewUITokens.font(.secondary, .medium))
                .frame(width: NewHomeScheduleLayout.minimumTarget, height: NewHomeScheduleLayout.minimumTarget)
        }
        .accessibilityLabel(Text(label))
        .help(Text(label))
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

struct NewHomeScheduleTextBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }

    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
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

private struct AxisWidthKey: Hashable {
    let calendar: Calendar
    let locale: Locale
    let compact: Bool
}

@MainActor
private enum AxisWidthCache {
    static var month: [AxisWidthKey: CGFloat] = [:]
    static var hours: [AxisWidthKey: CGFloat] = [:]
}

@MainActor
@Observable
final class NewScheduleEventClip {
    private(set) var clippedTop: CGFloat
    /// The same value, unobserved: `prepare` compares it inside `NewHomeSchedule.body`, which must not subscribe.
    @ObservationIgnored private(set) var current: CGFloat

    init(clippedTop: CGFloat = 0) {
        self.clippedTop = clippedTop
        current = clippedTop
    }

    func set(_ next: CGFloat) {
        guard next != current else { return }
        current = next
        clippedTop = next
    }
}

/// How long the fades at the grid's edges are: none where no lecture is cut, and growing with the first points cut away.
@MainActor
@Observable
final class NewScheduleEdgeCut {
    private(set) var top: CGFloat = 0
    private(set) var bottom: CGFloat = 0

    func set(top: CGFloat, bottom: CGFloat) {
        let top = min(12, max(0, top.rounded())), bottom = min(16, max(0, bottom.rounded()))
        if top != self.top { self.top = top }
        if bottom != self.bottom { self.bottom = bottom }
    }
}

/// Lectures that go on past the edge of Home's grid fade out there. The hours beside them stay sharp.
private struct NewScheduleEdgeFade: ViewModifier {
    let cut: NewScheduleEdgeCut?
    let hours: CGFloat

    func body(content: Content) -> some View {
        if let cut {
            content.mask {
                HStack(spacing: 0) {
                    Rectangle().frame(width: hours)
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: cut.top)
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: cut.bottom)
                    }
                }
            }
        } else {
            content
        }
    }
}

/// Tracks the vertical scroll offset without invalidating `NewHomeSchedule.body`, updating only the
/// per-event clip boxes for blocks crossing the top edge of the viewport.
@MainActor
final class NewScheduleScrollTracker {
    private(set) var visibleGridTop: CGFloat = 0
    private var clips: [String: NewScheduleEventClip] = [:]
    private var geometry: [String: (top: CGFloat, height: CGFloat)] = [:]
    private var scrolls = false
    /// The grid was asked to scroll to where it opens and has not moved since.
    var isOpening = false
    private var viewport: CGFloat = .infinity
    let cut = NewScheduleEdgeCut()

    /// How much of a lecture the grid's edges cut away. Outside `body`: a view reads what this writes.
    func refreshCut() {
        let top = visibleGridTop, bottom = visibleGridTop + viewport
        var above: CGFloat = 0, below: CGFloat = 0
        if scrolls {
            for rect in geometry.values where rect.top < bottom && rect.top + rect.height > top {
                above = max(above, top - rect.top)
                below = max(below, rect.top + rect.height - bottom)
            }
        }
        cut.set(top: above, bottom: below)
    }

    static func clippedTop(visibleGridTop: CGFloat, blockTop: CGFloat, height: CGFloat) -> CGFloat {
        min(height, max(0, visibleGridTop - blockTop))
    }

    func prepare(blocks: [(id: String, top: CGFloat, height: CGFloat)], scrolls: Bool, viewport: CGFloat = .infinity) {
        self.viewport = viewport
        if !scrolls { visibleGridTop = 0 }
        self.scrolls = scrolls
        var nextGeometry: [String: (top: CGFloat, height: CGFloat)] = Dictionary(minimumCapacity: blocks.count)
        for block in blocks where nextGeometry[block.id] == nil {
            nextGeometry[block.id] = (block.top, block.height)
            let desired = scrolls
                ? Self.clippedTop(visibleGridTop: visibleGridTop, blockTop: block.top, height: block.height)
                : 0
            // Replace rather than mutating an already-observed clip during `body`.
            if clips[block.id]?.current != desired { clips[block.id] = NewScheduleEventClip(clippedTop: desired) }
        }
        geometry = nextGeometry
        if clips.count > nextGeometry.count {
            clips = clips.filter { nextGeometry[$0.key] != nil }
        }
    }

    func clip(for id: String) -> NewScheduleEventClip? {
        clips[id]
    }

    func update(visibleGridTop: CGFloat) {
        self.visibleGridTop = visibleGridTop
        refreshCut()
        guard scrolls else { return }
        for (id, rect) in geometry {
            guard let clip = clips[id] else { continue }
            clip.set(Self.clippedTop(visibleGridTop: visibleGridTop, blockTop: rect.top, height: rect.height))
        }
    }
}

/// Counts schedule body and event-label evaluations in Debug builds so tests can verify
/// scrolling neither rebuilds `NewHomeSchedule` nor untouched event blocks.
@MainActor
enum NewScheduleRenders {
    #if DEBUG
    static var scheduleBodies = 0
    static var eventButtons = 0
    static var eventLabels = 0

    static func reset() {
        scheduleBodies = 0
        eventButtons = 0
        eventLabels = 0
    }
    #endif

    static func noteScheduleBody() {
        #if DEBUG
        scheduleBodies += 1
        #endif
    }

    static func noteEventButton() {
        #if DEBUG
        eventButtons += 1
        #endif
    }

    static func noteEventLabel() {
        #if DEBUG
        eventLabels += 1
        #endif
    }
}
