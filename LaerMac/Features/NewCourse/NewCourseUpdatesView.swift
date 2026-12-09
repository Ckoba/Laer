import LaerCore
import SwiftUI

struct NewCourseUpdatesView: View {
    private enum Filter: Hashable { case all, tasks }

    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.courseTabActive) private var courseTabActive
    @State private var filter: Filter
    @State private var bulletins: CollectionLoader<Bulletin>
    @State private var openComments: Set<Int> = []

    let course: Course
    let width: CGFloat

    init(course: Course, width: CGFloat, showTasks: Bool = false) {
        self.course = course
        self.width = width
        _filter = State(initialValue: showTasks ? .tasks : .all)
        _bulletins = State(initialValue: CollectionLoader(.bulletins(courseId: course.courseId)))
    }

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let session = CollectionSession(model)
        let openTask = navigation.openTask.flatMap { $0.courseId == course.courseId ? $0 : nil }
        return TimelineView(.everyMinute) { context in
            let tasks = NewCourseTasks(model.tasks, courseID: course.courseId, now: context.date, calendar: calendar)
            let targetedUpdate = updateTarget
            let showOnlyTasks = filter == .tasks && tasks.showsFilter && targetedUpdate == nil

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if tasks.showsFilter, targetedUpdate == nil {
                        filters
                            .padding(.bottom, Space.s8)
                    }
                    if !showOnlyTasks { updates(target: targetedUpdate, hasTasks: tasks.showsFilter) }
                    if targetedUpdate == nil {
                        taskFreshness
                        ForEach(tasks.rows) { row in
                            // Bleed like an update row, so the glyph and title share its columns.
                            taskRow(row)
                                .padding(.horizontal, -Space.s8)
                            if row.id != tasks.rows.last?.id {
                                Rectangle().fill(tokens.hairline).frame(height: 0.5).accessibilityHidden(true)
                            }
                        }
                    }
                }
                .dividedRows(on: tokens.canvas)
                .frame(maxWidth: NewCourseMetrics.resourcesMax, alignment: .leading)
                .padding(.leading, NewCourseMetrics.edge(for: width))
                .padding(.trailing, NewCourseMetrics.trailingInset(for: width))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Space.s16)
            }
            .contentMargins(.top, NewCourseHead.band + NewCourseHead.fade, for: .scrollContent)
            .opacity(openTask == nil ? 1 : 0)
            .allowsHitTesting(openTask == nil)
            .accessibilityHidden(openTask != nil)
            .disabled(openTask != nil)
            .overlay {
                if let openTask, let elementId = openTask.elementId {
                    detail(openTask, elementId: elementId)
                        .padding(.top, NewCourseHead.band)
                        .id(elementId)
                }
            }
            .onChange(of: tasks.showsFilter) { _, visible in
                if !visible { filter = .all }
            }
        }
        .task(id: session) {
            async let tasks: Void = model.loadTasks()
            await loadUpdates()
            await tasks
        }
        .refreshAction(active: courseTabActive && openTask == nil) {
            async let tasks: Void = model.refreshTasks()
            await loadUpdates(refreshing: true)
            await tasks
        }
        .accessibilityIdentifier("course.updates")
    }

    @ViewBuilder private var taskFreshness: some View {
        let state = model.tasksState
        if state.lastSuccess == nil, case .failed(let reason) = state.phase, reason != AppModel.signedOutMessage {
            ErrorLine("Tasks couldn’t be loaded")
        } else {
            FreshnessLine(state: state)
        }
    }

    private var updateTarget: Int? {
        guard case .announcement(let courseID, let id) = navigation.searchTarget?.destination,
              courseID == course.courseId else { return nil }
        return id
    }

    private var filters: some View {
        HStack(spacing: Space.s4) {
            filterButton(.all, title: String(localized: "All"), symbol: filter == .all ? Symbol.trayFilled : Symbol.tray)
            filterButton(.tasks, title: NewHomeNotification.Kind.task.label,
                         symbol: NewHomeNotification.Kind.task.filterSymbol(selected: filter == .tasks))
        }
        .accessibilityLabel("Filter course updates")
    }

    private func filterButton(_ option: Filter, title: String, symbol: String) -> some View {
        let selected = option == filter
        return NewHomeButton(selected: selected, radius: 14, action: { filter = option }) {
            Label(title, systemImage: symbol)
                .font(NewUITokens.font(.menu, .medium))
                .foregroundStyle(selected ? tokens.text : tokens.muted)
                .padding(.horizontal, Space.s12)
                .frame(minHeight: 28)
        }
        .accessibilityIdentifier(option == .tasks ? "course.updates.filter.tasks" : "course.updates.filter.all")
    }

    @ViewBuilder private func updates(target: Int?, hasTasks: Bool) -> some View {
        if ParityGate.bulletins {
            FreshnessLine(state: bulletins.state)
            if let target {
                InlineLink("All updates") { navigation.clearSearchTarget() }.padding(.bottom, Space.s8)
                if let bulletin = bulletins.records.first(where: { $0.id == target }) {
                    bulletinRow(bulletin, isLast: true, isExpanded: true).id(target)
                } else {
                    EmptyState(state: bulletins.state, empty: "This update is unavailable")
                }
            } else {
                let posts = bulletins.records.sorted { lhs, rhs in
                    if (lhs.pinned == true) != (rhs.pinned == true) { return lhs.pinned == true }
                    return (lhs.published ?? .distantPast) > (rhs.published ?? .distantPast)
                }
                if posts.isEmpty, !hasTasks { EmptyState(state: bulletins.state, empty: "No recent updates") }
                ForEach(posts) { bulletin in
                    bulletinRow(bulletin, isLast: bulletin.id == posts.last?.id && !hasTasks)
                }
            }
        } else {
            let items = model.updates[course.courseId] ?? []
            let state = model.updatesState[course.courseId] ?? CollectionState()
            FreshnessLine(state: state)
            if items.isEmpty, !hasTasks { EmptyState(state: state, empty: "No recent updates") }
            ForEach(items) { update in
                UpdateRow(update: update, courseNames: [course.title, course.displayTitle])
                    .padding(.horizontal, -Space.s8)
            }
        }
    }

    private func bulletinRow(_ bulletin: Bulletin, isLast: Bool, isExpanded: Bool = false) -> some View {
        BulletinRow(bulletin: bulletin, isLast: isLast, showsComments: Binding(
            get: { openComments.contains(bulletin.id) },
            set: { if $0 { openComments.insert(bulletin.id) } else { openComments.remove(bulletin.id) } }
        ), isExpanded: isExpanded, usesNewUI: true)
        .padding(.horizontal, -Space.s8)
    }

    private func loadUpdates(refreshing: Bool = false) async {
        if ParityGate.bulletins {
            let store = model.snapshots
            if refreshing { await bulletins.refresh(using: model) } else { await bulletins.load(using: model) }
            await model.indexBulletins(bulletins.records, courseId: course.courseId, store: store)
        } else if refreshing {
            await model.refreshUpdates(courseId: course.courseId)
        } else {
            await model.loadUpdates(courseId: course.courseId)
        }
    }

    @ViewBuilder private func taskRow(_ row: NewCourseTasks.Row) -> some View {
        if case .unavailable = navigation.taskDestination(for: row.task) {
            taskLabel(row)
                .accessibilityElement(children: .combine)
        } else {
            NewHomeButton(radius: 8, action: { navigation.openTask(row.task) }) {
                taskLabel(row)
            }
        }
    }

    private func taskLabel(_ row: NewCourseTasks.Row) -> some View {
        HStack(alignment: .top, spacing: Space.s8) {
            Image(systemName: NewHomeNotification.Kind.task.symbol)
                .foregroundStyle(row.isOverdue ? tokens.courseOverdue : tokens.muted)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(row.task.title)
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(tokens.text)
                    .lineLimit(2)
                let due = deadlineLabel(row)
                    .foregroundStyle(row.isOverdue ? tokens.courseOverdue : tokens.muted)
                let status = Text(row.status).foregroundStyle(tokens.muted)
                Text("\(due) · \(status)")
                    .monospacedDigit()
            }
            .font(NewUITokens.font(.secondary))
            .multilineTextAlignment(.leading)
        }
        .padding(.vertical, Space.s8)
        .padding(.horizontal, Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deadlineLabel(_ row: NewCourseTasks.Row) -> Text {
        guard let deadline = row.deadline else { return Text("No deadline") }
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale,
                                     calendar: calendar, timeZone: timeZone)
        let date = deadline.formatted(style)
        return Text(row.isOverdue ? "Overdue · \(date)" : "Due \(date)")
    }

    @ViewBuilder private func detail(_ task: StudyTask, elementId: Int) -> some View {
        if task.opensAssignment {
            AssignmentView(elementId: elementId, title: task.title, draft: AssignmentDraft(), allowsSubmission: false) {
                navigation.closeTask()
            }
        } else {
            PageReaderView(resource: task.pageResource(elementId: elementId)) { navigation.closeTask() }
        }
    }
}
