import Foundation
import LaerCore

/// An exam date the student set on Home, as Calendar shows it: a whole day in the course's colour.
struct OwnExamDay: Identifiable, Equatable {
    let courseId: Int
    let title: String
    let date: Date
    /// Below zero, where itslearning has no events.
    var id: Int { -courseId }

    static func isOwn(_ event: CalendarEvent) -> Bool { event.eventId < 0 && isExam(event) }

    static func isExam(_ event: CalendarEvent) -> Bool { event.eventType?.lowercased() == "exam" }

    func event(calendar: Calendar) -> CalendarEvent {
        var event = CalendarEvent(eventId: id, title: title, fromDate: date,
                                  toDate: calendar.dateInterval(of: .day, for: date)?.end, courseId: courseId)
        event.eventType = "Exam"
        event.eventDescription = String(localized: "You added this date yourself, on Home.")
        return event
    }
}

extension AppModel {
    /// Soonest first.
    func ownExamDays(calendar: Calendar) -> [OwnExamDay] {
        let days = account?.study.examDays ?? [:]
        return (account?.courses.all ?? []).compactMap { course in
            days[course.courseId]?.date(in: calendar).map {
                OwnExamDay(courseId: course.courseId, title: String(localized: "\(course.shortTitle) exam"), date: calendar.startOfDay(for: $0))
            }
        }
        .sorted { ($0.date, $0.courseId) < ($1.date, $1.courseId) }
    }
}

private extension ScheduleDay {
    func holdsExam(of courseId: Int, courses: [Course]) -> Bool {
        blocks.contains {
            OwnExamDay.isExam($0.event) && ScheduledEventText(event: $0.event, courses: courses).courseId == courseId
        }
    }
}

extension ScheduleWeek {
    /// itslearning has that course's exam on the day the student set.
    func holds(_ exam: OwnExamDay, courses: [Course]) -> Bool {
        days.contains { $0.date == exam.date && $0.holdsExam(of: exam.courseId, courses: courses) }
    }

    /// The week with the student's own exam dates in it, except where itslearning has that course's exam on the day.
    func adding(_ exams: [OwnExamDay], courses: [Course], calendar: Calendar) -> ScheduleWeek {
        guard exams.contains(where: { exam in days.contains { $0.date == exam.date } }) else { return self }
        return ScheduleWeek(start: start, days: days.map { day in
            let own = exams.filter { exam in
                exam.date == day.date && !day.holdsExam(of: exam.courseId, courses: courses)
            }.map { $0.event(calendar: calendar) }
            guard !own.isEmpty else { return day }
            var day = day
            day.blocks = (WeekSchedule.days(events: own, weekContaining: day.date, calendar: calendar)
                .first { $0.date == day.date }?.blocks ?? []) + day.blocks
            return day
        }, state: state, hasResult: hasResult)
    }
}
