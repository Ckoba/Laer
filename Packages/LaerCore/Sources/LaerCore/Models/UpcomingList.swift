import Foundation

public struct UpcomingSections: Sendable, Equatable {
    public var overdue: [StudyTask] = []
    public var today: [StudyTask] = []
    public var thisWeek: [StudyTask] = []
    public var later: [StudyTask] = []
    public var noDeadline: [StudyTask] = []
    /// Finished tasks, whatever their deadline: the newest deadline first, those without one last.
    public var done: [StudyTask] = []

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
            guard !task.isFinished else {
                result.done.append(task)
                continue
            }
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
        result.done.sort {
            let lhs = realDate($0.deadline) ?? .distantPast
            let rhs = realDate($1.deadline) ?? .distantPast
            return lhs != rhs ? lhs > rhs : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        return result
    }
}

extension StudyTask {
    /// How far a task is, from the status itslearning gives it. A status it does not name, such as not started, is nil.
    public enum Progress: Sendable {
        case inProgress, submitted, done

        public init?(_ status: String?) {
            switch status?.lowercased() {
            case "completed", "done": self = .done
            case "inprogress", "started": self = .inProgress
            case "submitted", "handedin": self = .submitted
            default: return nil
            }
        }
    }

    /// The one rule for a finished task: it is never overdue or due. The student can set the status, so finished
    /// does not mean handed in.
    public var isFinished: Bool {
        switch Progress(status) {
        case .done, .submitted: true
        case .inProgress, nil: false
        }
    }
}
