import Foundation
import LaerCore

/// How an event reads in a course's list.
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
        let calendar = Calendar.current
        if calendar.isDate(start, inSameDayAs: end),
           calendar.dateComponents([.hour, .minute], from: start, to: end).hour ?? 0 >= 23 {
            return "All day"
        }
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
