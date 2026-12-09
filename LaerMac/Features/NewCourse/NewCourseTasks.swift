import Foundation
import LaerCore

struct NewCourseTasks {
    struct Row: Identifiable {
        let task: StudyTask
        let isOverdue: Bool

        var id: Int { task.id }
        var deadline: Date? { realDate(task.deadline) }

        var status: String {
            StudyDates.statusText(task.status) ?? String(localized: "Not submitted")
        }

        static func isFinished(_ task: StudyTask) -> Bool {
            switch task.status?.lowercased() {
            case "submitted", "handedin", "completed", "done": true
            default: false
            }
        }
    }

    let rows: [Row]
    var showsFilter: Bool { !rows.isEmpty }

    init(_ tasks: [StudyTask], courseID: Int, now: Date, calendar: Calendar) {
        let courseTasks = tasks.filter { $0.courseId == courseID }
        let sections = UpcomingList.sections(
            courseTasks.filter { !Row.isFinished($0) }, activeCourseIds: [], now: now, calendar: calendar
        )
        let finished = courseTasks.filter(Row.isFinished).sorted {
            let lhs = realDate($0.deadline) ?? .distantPast
            let rhs = realDate($1.deadline) ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        let remaining = sections.today + sections.thisWeek + sections.later + finished + sections.noDeadline
        rows = sections.overdue.map { Row(task: $0, isOverdue: true) } +
            remaining.map { Row(task: $0, isOverdue: false) }
    }
}
