import Foundation

public struct ScheduleBlock: Identifiable, Sendable, Hashable {
    public var event: CalendarEvent
    public var start: Date
    public var end: Date

    public var id: String { "\(event.eventId)-\(start.timeIntervalSince1970)" }
    public let isAllDay: Bool
}

public struct ScheduleDay: Identifiable, Sendable, Hashable {
    public var date: Date
    public var blocks: [ScheduleBlock]

    public var id: Date { date }
}

public enum WeekSchedule {
    /// The calendar week containing the selected workweek's Monday. Advance on Saturday at noon.
    public static func defaultWeek(now: Date = Date(), calendar: Calendar = .current) -> Date {
        // Foundation weekdays number Sunday as 1 and Monday as 2, independent of firstWeekday.
        let daysSinceMonday = (calendar.component(.weekday, from: now) + 5) % 7
        let advance = daysSinceMonday == 6 || (daysSinceMonday == 5 && calendar.component(.hour, from: now) >= 12)
        let offset = (advance ? 7 : 0) - daysSinceMonday
        let anchor = calendar.date(byAdding: .day, value: offset, to: now) ?? now
        return calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor
    }

    /// Cutoff for upcoming items, including the rest of the weekend after the schedule advances.
    public static func upcomingEnd(now: Date, calendar: Calendar = .current) -> Date {
        let week = defaultWeek(now: now, calendar: calendar)
        return calendar.dateInterval(of: .weekOfYear, for: week)?.end ?? now
    }

    /// Visible hour boundaries, with an empty hour after the last timed event when the day has room.
    public static func hours(for days: [ScheduleDay], calendar: Calendar = .current) -> ClosedRange<Int> {
        var firstHour = 8
        var lastHour: Int?
        for day in days {
            guard let interval = calendar.dateInterval(of: .day, for: day.date) else { continue }
            let dayEndHour = Int(ceil(interval.duration / 3600))
            for block in day.blocks where !block.isAllDay {
                firstHour = min(firstHour, Int(hour(of: block.start, in: interval)))
                let endHour = Int(ceil(hour(of: block.end, in: interval)))
                let padded = min(endHour + 1, dayEndHour)
                lastHour = max(lastHour ?? padded, padded)
            }
        }
        return firstHour...(lastHour ?? 18)
    }

    /// Elapsed hours from the local day start, clamped to the day's actual length.
    public static func hour(of date: Date, on day: Date, calendar: Calendar = .current) -> Double {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return 0 }
        return hour(of: date, in: interval)
    }

    private static func hour(of date: Date, in interval: DateInterval) -> Double {
        return min(max(date, interval.start), interval.end).timeIntervalSince(interval.start) / 3600
    }

    /// Seven days starting on the calendar's first weekday. An event crossing midnight appears on both days.
    public static func days(events: [CalendarEvent], weekContaining date: Date, calendar: Calendar) -> [ScheduleDay] {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return [] }
        return (0..<7).compactMap { offset -> ScheduleDay? in
            guard let day = calendar.date(byAdding: .day, value: offset, to: week.start),
                  let interval = calendar.dateInterval(of: .day, for: day) else { return nil }
            let dayStart = interval.start
            let dayEnd = interval.end
            let blocks = events.compactMap { event -> ScheduleBlock? in
                guard let from = realDate(event.fromDate) else { return nil }
                let to = max(realDate(event.toDate) ?? from, from)
                guard from < dayEnd, to > dayStart || from >= dayStart else { return nil }
                let isAllDay = to > from && from == calendar.startOfDay(for: from) && to == calendar.startOfDay(for: to)
                return ScheduleBlock(event: event, start: max(from, dayStart), end: min(to, dayEnd), isAllDay: isAllDay)
            }
            return ScheduleDay(date: dayStart, blocks: blocks.sorted { ($0.start, $0.event.eventId) < ($1.start, $1.event.eventId) })
        }
    }
}
