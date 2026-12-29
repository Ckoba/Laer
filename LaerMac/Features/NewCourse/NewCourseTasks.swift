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
                isOverdue: realDate(task.deadline).map { $0 < now && !task.isFinished } ?? false
            )
        }

        var id: Int { task.id }
        var deadline: Date? { realDate(task.deadline) }

        var status: String {
            StudyDates.statusText(task.status) ?? String(localized: "Not submitted")
        }
    }

    let rows: [Row]
    var showsFilter: Bool { !rows.isEmpty }

    init(_ tasks: [StudyTask], courseID: Int, now: Date, calendar: Calendar) {
        let sections = UpcomingList.sections(
            tasks.filter { $0.courseId == courseID }, activeCourseIds: [], now: now, calendar: calendar
        )
        let remaining = sections.today + sections.thisWeek + sections.later + sections.done + sections.noDeadline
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
    /// The row sits under a "No deadline" heading, which already says so: it repeats neither that nor the
    /// default "Not submitted".
    var underNoDeadline = false
    /// In a course's Updates the glyph stands on a disc as large as the people's circles above it, and the deadline
    /// under the title.
    var onDisc = false

    /// The glyph's column; a row's title starts `textLeading` in from the label's leading edge.
    static let glyphWidth: CGFloat = 28
    static let textLeading = glyphWidth + Space.s8

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        HStack(alignment: .top, spacing: onDisc ? Space.s12 : Space.s8) {
            Image(systemName: NewHomeNotification.Kind.task.symbol)
                .font(.system(size: onDisc ? GlyphSize.control : GlyphSize.row))
                .foregroundStyle(row.isOverdue ? tokens.courseOverdue : tokens.muted)
                .frame(width: Self.glyphWidth, height: onDisc ? Self.glyphWidth : 20)
                .background { if onDisc { Circle().fill(tokens.tint) } }
                .accessibilityHidden(true)
            // In Updates that line is always under the title. In a list across courses, wide: the title (and course) on the left, "Overdue · date · status" at the right edge like a Finder
            // column. Narrower: that line goes under the title, breaking only between its parts.
            ViewThatFits(in: .horizontal) {
                if !onDisc {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                        titleBlock(compact: true)
                        Spacer(minLength: Space.s12)
                        if let parts = detailParts { detailText(parts).fixedSize() }
                    }
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    titleBlock(compact: false)
                    detail
                }
            }
            .font(NewUITokens.font(.caption))
            .multilineTextAlignment(.leading)
        }
        .padding(.vertical, onDisc ? NewCourseBulletinRow.vertical : Space.s8)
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
                courseLine(course)
                .lineLimit(1)
                .fixedSize()
            }
        }
    }

    /// "Overdue · date" and the status: whole parts, so a narrow pane breaks between them, never inside one.
    /// Nil where the "No deadline" heading leaves the line nothing to add.
    private var detailParts: (due: Text?, status: Text)? {
        let status = Text(row.status).foregroundStyle(tokens.muted)
        if underNoDeadline, row.deadline == nil {
            return StudyDates.statusText(row.task.status) == nil ? nil : (nil, status)
        }
        return (deadlineLabel.foregroundStyle(row.isOverdue ? tokens.courseOverdue : tokens.muted), status)
    }

    private func detailText(_ parts: (due: Text?, status: Text)) -> some View {
        detailJoined(parts).monospacedDigit()
    }

    private func detailJoined(_ parts: (due: Text?, status: Text)) -> Text {
        if let due = parts.due { Text("\(due) · \(parts.status)") } else { parts.status }
    }

    @ViewBuilder private var flow: some View {
        if let parts = detailParts {
            // The parts stack as whole lines when the pane cannot hold them on one.
            ViewThatFits(in: .horizontal) {
                detailText(parts).fixedSize()
                VStack(alignment: .leading, spacing: 0) {
                    parts.due?.monospacedDigit()
                    parts.status.monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The line under the title when the row is narrow.
    private var detail: some View {
        Group {
            if let course {
                // One line when it fits; in a narrow pane the course sits over the date and state.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                        courseDot(course)
                        if let parts = detailParts {
                            Text("\(Text(course.title).foregroundStyle(tokens.muted)) · \(detailJoined(parts))")
                                .monospacedDigit()
                        } else {
                            Text(course.title).foregroundStyle(tokens.muted)
                        }
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: Space.s2) {
                        courseLine(course)
                        flow
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                flow
            }
        }
    }

    private func courseLine(_ course: Course) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
            courseDot(course)
            Text(course.title).foregroundStyle(tokens.muted)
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
