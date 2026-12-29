import LaerCore
import SwiftUI

enum CourseTab: Hashable, CaseIterable {
    case plans, updates, materials, calendar, participants, grades

    var title: String {
        switch self {
        case .updates: "Updates"
        case .materials: "Files"
        case .plans: "Plans"
        case .calendar: "Calendar"
        case .grades: "Grades"
        case .participants: "Participants"
        }
    }

    /// The accessibility identifier, from the tab's English name, so it stays when a label changes.
    var identifier: String {
        switch self {
        case .updates: "tab.Updates"
        case .materials: "tab.Files"
        case .plans: "tab.Plans"
        case .calendar: "tab.Calendar"
        case .grades: "tab.Grades"
        case .participants: "tab.Participants"
        }
    }

    var symbol: String { symbol(selected: false) }

    func symbol(selected: Bool) -> String {
        switch self {
        case .updates: selected ? Symbol.updateFilled : Symbol.update
        case .materials: selected ? Symbol.folderFilled : Symbol.folder
        case .plans: selected ? Symbol.plansFilled : Symbol.plans
        case .calendar: Symbol.plan
        case .grades: selected ? Symbol.gradesFilled : Symbol.grades
        case .participants: selected ? Symbol.accountFilled : Symbol.account
        }
    }
}

struct CourseDetailView: View {
    let course: Course

    var body: some View {
        NewCourseView(course: course).id(course.courseId)
    }
}

extension EnvironmentValues {
    @Entry var courseTabActive = true
}

/// Only the selected pane in a course supplies the window's Refresh action.
private struct CourseRefresh: ViewModifier {
    @Environment(\.courseTabActive) private var isActive
    let run: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content.refreshAction(active: isActive, run)
    }
}

extension View {
    func courseRefresh(_ run: @escaping @MainActor () async -> Void) -> some View {
        modifier(CourseRefresh(run: run))
    }
}

struct UpcomingView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var onlyActive = true
    @State private var memo = Memo<UpcomingKey, UpcomingSections>()
    @Environment(\.colorScheme) private var scheme

    /// In `Navigation`, so the open assignment is a history entry.
    private var openAssignment: StudyTask? { navigation.openTask }

    var body: some View {
        Group {
            if let task = openAssignment, let elementId = task.elementId {
                if task.opensAssignment {
                    AssignmentView(
                        elementId: elementId, title: task.title, draft: model.account?.drafts.assignmentDraft(for: elementId) ?? AssignmentDraft()
                    ) { navigation.leaveTask() }
                        .id(elementId)
                } else {
                    PageReaderView(resource: task.pageResource(elementId: elementId)) { navigation.leaveTask() }
                        .id(elementId)
                }
            } else if case .task(let id) = navigation.searchTarget?.destination {
                PageScroll {
                    // A task opened on its own from Search keeps a way to the whole list.
                    InlineLink("All assignments") { navigation.clearSearchTarget() }
                        .padding(.bottom, Space.s8)
                    if let task = model.account?.tasks.all.first(where: { $0.taskId == id }) {
                        TaskRow(task: task)
                    } else {
                        EmptyState(state: model.account?.tasks.state ?? CollectionState(), empty: "This task is unavailable")
                    }
                }
            } else {
                list
            }
        }
        // Only for a result just opened from search, never one Back returns to, which keeps its own state.
        .task(id: navigation.searchArrival) {
            await navigation.finishOpeningSearchTask()
        }
    }

    /// `SectionHeader` carries 20pt above its title. The first group sits 20pt under the page
    /// header (whose own 16pt bottom space plus 4); later groups sit 24pt under the last row's
    /// text, which already has about 12pt of row padding below it.
    private static func groupTopAdjustment(isFirst: Bool) -> CGFloat {
        isFirst ? -Space.s16 : -Space.s8
    }

    private var list: some View {
        let state = model.account?.tasks.state ?? CollectionState()
        let activeIds = onlyActive ? Set((model.account?.courses.active ?? []).map(\.courseId)) : []
        let tasks = model.account?.tasks.all ?? []
        let now = currentMinute()
        let sections = memo.value(for: UpcomingKey(tasks: tasks, activeIds: activeIds, minute: now)) {
            UpcomingList.sections(tasks, activeCourseIds: activeIds, now: now, calendar: .current)
        }
        let groups: [(String, [StudyTask])] = [
            ("Overdue", sections.overdue), ("Today", sections.today),
            ("This week", sections.thisWeek), ("Later", sections.later),
            ("No deadline", sections.noDeadline), ("Done", sections.done),
        ].filter { !$0.1.isEmpty }
        // The header scrolls with the list, inside the one page inset, so nothing is reserved
        // between the title and the first heading: the first heading drops its space above.
        return PageScroll(spacing: 0, lazy: true) {
            PageHeader(title: "Assignments") {
                if (model.account?.courses.archived ?? []).isEmpty == false {
                    NewSegmentSwitch(
                        tokens: NewUITokens(scheme: scheme), selection: $onlyActive,
                        items: [(true, String(localized: "Active courses")), (false, String(localized: "All courses"))],
                        identifier: { "tab.\($0)" }
                    )
                }
            }
            if case .failed(let reason) = state.phase, reason != AppModel.signedOutMessage {
                HStack(spacing: Space.s8) {
                    ErrorLine(state.lastSuccess == nil ? reason : "\(reason) Showing the saved copy.")
                    NewUIEmptyAction(title: "Retry", small: true) {
                        Task { await model.account?.tasks.refresh() }
                    }
                }
                .padding(.vertical, Space.s8)
            } else {
                FreshnessLine(state: state)
                if groups.isEmpty {
                    EmptyState(state: state, empty: "No upcoming tasks")
                }
            }
            ForEach(groups, id: \.0) { title, tasks in
                ListGroup(title: title, count: tasks.count) {
                    ForEach(tasks) { task in
                        TaskRow(
                            task: task,
                            now: now,
                            underNoDeadline: title == "No deadline"
                        )
                    }
                }
                .padding(.top, Self.groupTopAdjustment(isFirst: title == groups.first?.0))
            }
        }
        // The pages share one canvas: Calendar and Messages beside it are not white.
        .environment(\.pageBackground, NewUITokens(scheme: scheme).canvas)
        .navigationTitle("Assignments")
        .task { await model.account?.tasks.load() }
    }
}

/// An assignment: title and course on the left, the status and deadline on one line on the right.
struct TaskRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    let task: StudyTask
    /// The clock for the "Overdue" wording; the list passes its minute.
    var now: Date = .now
    /// The row is listed under "No deadline", which the row then leaves unsaid.
    var underNoDeadline = false
    @Environment(\.colorScheme) private var scheme
    @State private var action = WriteAction()

    private var destination: Navigation.TaskDestination { navigation.taskDestination(for: task) }

    private var canComplete: Bool { task.elementId != nil }

    private var opens: (() -> Void)? {
        if case .unavailable = destination { return nil }
        return { navigation.openTask(task) }
    }

    /// The same task row as Course → Updates (glyph, bold title, "Overdue · date · status"), with the course named
    /// and dotted first on the line under the title, because this list spans courses.
    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let name = model.account?.courses.all.first(where: { $0.courseId == task.courseId })?.shortTitle ?? task.courseTitle
        let label = NewTaskRowLabel(
            row: NewCourseTasks.Row(task: task, now: now), now: now,
            course: name.map { NewTaskRowLabel.Course(id: task.courseId, title: $0) },
            underNoDeadline: underNoDeadline
        )
        let leavesApp: Bool = { if case .website = destination { return true } else { return false } }()
        let content = HStack(alignment: .top, spacing: Space.s8) {
            label
            if leavesApp { WebsiteMark().padding(.top, Space.s8 + Space.s2) }
            if action.isRunning { Spinner().padding(.top, Space.s8) }
        }
        return VStack(alignment: .leading, spacing: 0) {
            if let opens {
                NewHomeButton(radius: Radius.m, action: opens) { content }
            } else {
                content
            }
            if case .failed(let message) = action.phase {
                ErrorLine(message).padding(.leading, NewTaskRowLabel.textLeading + Space.rowInset)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                .padding(.leading, NewTaskRowLabel.textLeading + Space.rowInset)
                .padding(.trailing, Space.rowInset)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("assignment.task.\(task.taskId)")
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        if case .native = destination {
            Button("Open") { navigation.openTask(task) }
        }
        if canComplete {
            Button("Mark complete") { Task { await markComplete() } }
        }
        if let url = model.absoluteURL(task.url) {
            Button("Open on the website") { NSWorkspace.shared.open(url) }
        }
    }

    private func markComplete() async {
        guard let elementId = task.elementId, case .ready(let person) = model.authState else { return }
        let assignment = task.opensAssignment
        if await action.run({
            try await model.write {
                try await $0.setTaskStatus(elementId: elementId, personId: person.personId, status: .completed, isAssignment: assignment)
            }
        }) {
            await model.account?.tasks.refresh(afterChange: true)
        }
    }
}

/// What the task groups depend on.
struct UpcomingKey: Equatable {
    var tasks: [StudyTask]
    var activeIds: Set<Int>
    var minute: Date
}

extension StudyTask {
    /// Assignment details read for LearningToolElement tasks and refuse CustomActivity ones with 403,
    /// so CustomActivity tasks such as reading lists open as a page and use the generic task route.
    var opensAssignment: Bool {
        guard let type = elementType else { return false }
        return ["Assignment", "LearningToolElement"].contains { type.caseInsensitiveCompare($0) == .orderedSame }
    }

    func pageResource(elementId: Int) -> Resource {
        Resource(elementId: elementId, elementType: elementType ?? "CustomActivity", title: title, courseId: courseId, url: url)
    }
}
