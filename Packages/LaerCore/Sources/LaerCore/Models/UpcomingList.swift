import Foundation

public struct UpcomingSections: Sendable, Equatable {
    public var overdue: [StudyTask] = []
    public var today: [StudyTask] = []
    public var thisWeek: [StudyTask] = []
    public var later: [StudyTask] = []
    public var noDeadline: [StudyTask] = []

    public init() {}
}

public enum UpcomingList {
    /// An empty active set means no filter, so a person with no starred courses still sees tasks.
    public static func sections(_ tasks: [StudyTask], activeCourseIds: Set<Int>, now: Date, calendar: Calendar) -> UpcomingSections {
        var result = UpcomingSections()
        let weekEnd = WeekSchedule.upcomingEnd(now: now, calendar: calendar)
        let visible = tasks.filter { task in
            guard !activeCourseIds.isEmpty, let course = task.courseId else { return true }
            return activeCourseIds.contains(course)
        }
        for task in visible {
            guard let deadline = realDate(task.deadline) else {
                result.noDeadline.append(task)
                continue
            }
            if deadline < now {
                result.overdue.append(task)
            } else if calendar.isDate(deadline, inSameDayAs: now) {
                result.today.append(task)
            } else if deadline < weekEnd {
                result.thisWeek.append(task)
            } else {
                result.later.append(task)
            }
        }
        let byDeadline: (StudyTask, StudyTask) -> Bool = { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
        result.overdue.sort { ($0.deadline ?? .distantPast) > ($1.deadline ?? .distantPast) }
        result.today.sort(by: byDeadline)
        result.thisWeek.sort(by: byDeadline)
        result.later.sort(by: byDeadline)
        result.noDeadline.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return result
    }
}
