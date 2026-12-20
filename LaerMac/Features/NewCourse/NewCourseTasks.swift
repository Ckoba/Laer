import Foundation
import LaerCore
import SwiftUI

struct NewCourseTasks {
    struct Row: Identifiable {
        let task: StudyTask
        let isOverdue: Bool

        init(task: StudyTask, isOverdue: Bool) {
            self.task = task
            self.isOverdue = isOverdue
        }

        /// A row outside a course's own list (Go > Assignments): overdue when unfinished and past its deadline.
        init(task: StudyTask, now: Date) {
            self.init(
                task: task,
                isOverdue: realDate(task.deadline).map { $0 < now && !Self.isFinished(task) } ?? false
            )
        }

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

/// One task as the redesigned interface words it: the task glyph, a medium-weight title, and "Overdue · date · status"
/// (or "Due date · status") under it. Course → Updates and Go > Assignments both draw it, so the same task reads alike.
/// A list across courses passes `course`, which leads the line under the title with its colour dot.
struct NewTaskRowLabel: View {
    struct Course {
        let id: Int?
        let title: String
    }

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    let row: NewCourseTasks.Row
    let now: Date
    var course: Course?

    /// The glyph's column; a row's title starts `textLeading` in from the label's leading edge.
    static let glyphWidth: CGFloat = 28
    static let textLeading = glyphWidth + Space.s8

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        HStack(alignment: .top, spacing: Space.s8) {
            Image(systemName: NewHomeNotification.Kind.task.symbol)
                .font(.system(size: GlyphSize.row))
                .foregroundStyle(row.isOverdue ? tokens.courseOverdue : tokens.muted)
                .frame(width: Self.glyphWidth, height: 20)
                .accessibilityHidden(true)
            // Wide: the title (and course) on the left, "Overdue · date · status" at the right edge like a Finder
            // column. Narrower: that line goes under the title, breaking only between its parts.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                    titleBlock(compact: true)
                    Spacer(minLength: Space.s12)
                    detailLine.fixedSize()
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    titleBlock(compact: false)
                    detail
                }
            }
            .font(NewUITokens.font(.caption))
            .multilineTextAlignment(.leading)
        }
        .padding(.vertical, Space.s8)
        .padding(.horizontal, Space.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The title, with the course (when the list spans courses) under it. `compact` keeps both to one line, for
    /// the side-by-side layout, which is used only when they fit.
    private func titleBlock(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(row.task.title)
                .font(NewUITokens.font(.body, .medium))
                .foregroundStyle(tokens.text)
                .lineLimit(compact ? 1 : 2)
                .fixedSize(horizontal: compact, vertical: true)
            if compact, let course {
                HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                    courseDot(course)
                    Text(course.title).foregroundStyle(tokens.muted)
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
    }

    /// "Overdue · date" and the status: whole parts, so a narrow pane breaks between them, never inside one.
    private var detailParts: (due: Text, status: Text) {
        (deadlineLabel.foregroundStyle(row.isOverdue ? tokens.courseOverdue : tokens.muted),
         Text(row.status).foregroundStyle(tokens.muted))
    }

    private var detailLine: some View { detailText(detailParts) }

    private func detailText(_ parts: (due: Text, status: Text)) -> some View {
        Text("\(parts.due) · \(parts.status)").monospacedDigit()
    }

    /// The line under the title when the row is narrow.
    private var detail: some View {
        let parts = detailParts
        let line = detailText(parts)
        // The parts stack as whole lines when the pane cannot hold them on one.
        let flow = ViewThatFits(in: .horizontal) {
            line.fixedSize()
            VStack(alignment: .leading, spacing: 0) {
                parts.due.monospacedDigit()
                parts.status.monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        return Group {
            if let course {
                // One line when it fits; in a narrow pane the course sits over the date and state.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                        courseDot(course)
                        Text("\(Text(course.title).foregroundStyle(tokens.muted)) · \(parts.due) · \(parts.status)")
                            .monospacedDigit()
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: Space.s2) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                            courseDot(course)
                            Text(course.title).foregroundStyle(tokens.muted)
                        }
                        flow
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                flow
            }
        }
    }

    /// The course's dot, in the colour its badge has in the sidebar.
    @ViewBuilder private func courseDot(_ course: Course) -> some View {
        if let id = course.id {
            Circle().fill(model.newUITokens(scheme: scheme).courseColors(for: id).hue)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }

    private var deadlineLabel: Text {
        guard let deadline = row.deadline else { return Text("No deadline") }
        var calendar = calendar
        calendar.timeZone = timeZone
        return Text(NewHomeNotification.dueLine(deadline, overdue: row.isOverdue, now: now, calendar: calendar, locale: locale))
    }
}
