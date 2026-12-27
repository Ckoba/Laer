import LaerCore
import SwiftUI

struct NewCourseUpdatesView: View {
    private enum Filter: Hashable { case all, tasks }

    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.courseTabActive) private var courseTabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: Filter
    @State private var bulletins: CollectionLoader<Bulletin>
    @State private var openComments: Set<Int> = []
    @State private var files = UpdatesFeedLoader()
    @FocusState private var focusedFilter: Filter?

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
                        if !showOnlyTasks, tasks.showsFilter, !hasNoUpdates { postsTasksBoundary }
                        taskFreshness(updatesFailedFirstLoad: !showOnlyTasks && hasNoUpdates)
                        ForEach(tasks.rows) { row in
                            // Bleed like an update row, so the glyph and title share its columns.
                            taskRow(row, now: context.date)
                                .padding(.horizontal, -Space.rowInset)
                            if row.id != tasks.rows.last?.id {
                                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                                    .padding(.leading, 28 + Space.s8)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                .dividedRows(on: tokens.canvas)
                // Under the course name, like Resources, so every tab of one head shares a leading edge.
                .newCourseListColumn(width: width)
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
        .task(id: session) { await load() }
        .onChange(of: model.staleChecks) { Task { await loadUpdates() } }
        .refreshAction(active: courseTabActive && openTask == nil) {
            await load(refreshing: true)
        }
        .accessibilityIdentifier("course.updates")
    }

    /// Where posts end and tasks begin in All: one full-width line a step stronger than the row dividers, with a
    /// little air above it. Task rows keep their own flat layout and due text.
    private var postsTasksBoundary: some View {
        Rectangle().fill(tokens.scheduleLine).frame(height: 0.5)
            .padding(.top, Space.s8)
            .padding(.bottom, Space.s4)
            .padding(.horizontal, -Space.rowInset)
            .accessibilityHidden(true)
    }

    /// Under a failed first load of updates, whose Retry reads tasks too, a second failure line would only repeat it.
    @ViewBuilder private func taskFreshness(updatesFailedFirstLoad: Bool) -> some View {
        let state = model.tasksState
        if failedFirstLoad(state) {
            if !(updatesFailedFirstLoad && failedFirstLoad(updatesState)) {
                inlineFailure("Tasks couldn’t be loaded", identifier: "course.tasks.retry") { await model.refreshTasks() }
            }
        } else {
            FreshnessLine(state: state)
        }
    }

    /// Updates that failed their first read while the course's tasks show: said above the tasks, with Retry,
    /// rather than an empty state the tasks would push away.
    private var updatesFailedAboveTasks: some View {
        inlineFailure("Updates couldn’t be loaded", identifier: "course.updates.retry") { await loadUpdates(refreshing: true) }
    }

    private func inlineFailure(_ title: LocalizedStringKey, identifier: String, retry: @escaping () async -> Void) -> some View {
        HStack(spacing: Space.s8) {
            Text(title)
                .font(NewUITokens.font(.secondary))
                .foregroundStyle(tokens.muted)
            NewUIEmptyAction(title: "Retry", small: true) { Task { await retry() } }
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, Space.s8)
    }

    private var updatesState: CollectionState {
        ParityGate.bulletins ? bulletins.state : model.updatesState[course.courseId] ?? CollectionState()
    }

    private var hasNoUpdates: Bool {
        ParityGate.bulletins ? bulletins.records.isEmpty : (model.updates[course.courseId] ?? []).isEmpty
    }

    private func failedFirstLoad(_ state: CollectionState) -> Bool {
        guard state.lastSuccess == nil, case .failed(let reason) = state.phase else { return false }
        return reason != AppModel.signedOutMessage
    }

    private var updateTarget: Int? {
        guard case .announcement(let courseID, let id) = navigation.searchTarget?.destination,
              courseID == course.courseId else { return nil }
        return id
    }

    private var filters: some View {
        HStack(spacing: Space.s2) {
            filterButton(.all, title: String(localized: "All"), symbol: filter == .all ? Symbol.trayFilled : Symbol.tray)
            filterButton(.tasks, title: NewHomeNotification.Kind.task.label,
                         symbol: NewHomeNotification.Kind.task.filterSymbol(selected: filter == .tasks))
        }
        .segmentPill(selection: filter) {
            FilterSegmentPill(tokens: tokens, focused: focusedFilter == filter)
        }
        .padding(Space.s2)
        .frame(height: NewCourseHead.controlHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background(Capsule().fill(tokens.tint))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter course updates")
    }

    private func filterButton(_ option: Filter, title: String, symbol: String) -> some View {
        let selected = option == filter
        return Button {
            SegmentSlide.change(reduceMotion: reduceMotion) { filter = option }
        } label: {
            Label(title, systemImage: symbol)
                .font(NewUITokens.font(.control, .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, Space.s12)
                .frame(height: Size.controlSmall)
        }
        .buttonStyle(FilterSegmentStyle(tokens: tokens, selected: selected, focused: focusedFilter == option))
        .segmentPillAnchor(selected)
        .focused($focusedFilter, equals: option)
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    // Still loading shows the spinner and a failed load its Retry; only a read list without it is "unavailable".
                    NewCourseTabState(
                        icon: Symbol.announcements,
                        content: .collection(bulletins.state, empty: "This update is unavailable",
                                             failed: "Updates couldn’t be loaded")
                    ) { await loadUpdates(refreshing: true) }
                }
            } else {
                let posts = bulletins.records.sorted { lhs, rhs in
                    if (lhs.pinned == true) != (rhs.pinned == true) { return lhs.pinned == true }
                    return (lhs.published ?? .distantPast) > (rhs.published ?? .distantPast)
                }
                noUpdatesNotice(bulletins.state, isEmpty: posts.isEmpty, hasTasks: hasTasks)
                // The last post leaves its divider to the boundary above the tasks.
                ForEach(posts) { bulletin in
                    bulletinRow(bulletin, isLast: bulletin.id == posts.last?.id)
                }
            }
        } else {
            let items = model.updates[course.courseId] ?? []
            let state = model.updatesState[course.courseId] ?? CollectionState()
            FreshnessLine(state: state)
            noUpdatesNotice(state, isEmpty: items.isEmpty, hasTasks: hasTasks)
            ForEach(items) { update in
                UpdateRow(update: update, courseNames: [course.title, course.displayTitle])
                    .padding(.horizontal, -Space.s8)
            }
        }
    }

    private func bulletinRow(_ bulletin: Bulletin, isLast: Bool, isExpanded: Bool = false) -> some View {
        NewCourseBulletinRow(
            bulletin: bulletin, courseID: course.courseId, isLast: isLast, files: files,
            showsComments: Binding(
                get: { openComments.contains(bulletin.id) },
                set: { if $0 { openComments.insert(bulletin.id) } else { openComments.remove(bulletin.id) } }
            ),
            isExpanded: isExpanded
        )
        .padding(.horizontal, -Space.rowInset)
    }

    /// With no updates: the empty or failed state, or, above the course's tasks, only a failed first load's Retry.
    @ViewBuilder private func noUpdatesNotice(_ state: CollectionState, isEmpty: Bool, hasTasks: Bool) -> some View {
        if isEmpty, !hasTasks {
            emptyUpdates(state)
        } else if isEmpty, failedFirstLoad(state) {
            updatesFailedAboveTasks
        }
    }

    private func emptyUpdates(_ state: CollectionState) -> some View {
        NewCourseTabState(
            icon: Symbol.announcements,
            content: .collection(state, empty: "No updates", failed: "Updates couldn’t be loaded")
        ) {
            await load(refreshing: true)
        }
    }

    /// The tab's updates and tasks together.
    private func load(refreshing: Bool = false) async {
        async let tasks: Void = refreshing ? model.refreshTasks() : model.loadTasks()
        await loadUpdates(refreshing: refreshing)
        await tasks
    }

    private func loadUpdates(refreshing: Bool = false) async {
        if ParityGate.bulletins {
            let store = model.snapshots
            if refreshing { await bulletins.refresh(using: model) } else { await bulletins.load(using: model) }
            await model.indexBulletins(bulletins.records, courseId: course.courseId, complete: bulletins.hasReadAll, store: store)
        } else if refreshing {
            await model.refreshUpdates(courseId: course.courseId)
        } else {
            await model.loadUpdates(courseId: course.courseId)
        }
    }

    @ViewBuilder private func taskRow(_ row: NewCourseTasks.Row, now: Date) -> some View {
        if case .unavailable = navigation.taskDestination(for: row.task) {
            NewTaskRowLabel(row: row, now: now)
                .accessibilityElement(children: .combine)
        } else {
            NewHomeButton(radius: Radius.m, action: { navigation.openTask(row.task) }) {
                NewTaskRowLabel(row: row, now: now)
            }
        }
    }

    @ViewBuilder private func detail(_ task: StudyTask, elementId: Int) -> some View {
        if task.opensAssignment {
            // The shared draft knows of an answer handed in elsewhere before the saved assignment does.
            AssignmentView(
                elementId: elementId, title: task.title, draft: navigation.assignmentDraft(for: elementId), allowsSubmission: false
            ) {
                navigation.closeTask()
            }
        } else {
            PageReaderView(resource: task.pageResource(elementId: elementId)) { navigation.closeTask() }
        }
    }
}

/// Redesigned announcement row for Course → Updates: matches the task rows' 28 pt leading column,
/// 14/12 type ladder, and flat divider-separated list aesthetic.
struct NewCourseBulletinRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    let bulletin: Bulletin
    let courseID: Int
    let isLast: Bool
    /// Keeps what each post's files read, so opening a post again does not read them again.
    let files: UpdatesFeedLoader
    @Binding var showsComments: Bool
    @State var isExpanded = false
    @State private var media: [RichBlock] = []

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var displayCalendar: Calendar {
        var calendar = calendar
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }
    private var preview: String { RichTextCache.preview(bulletin.text ?? "") }
    private static let avatarSize: CGFloat = 28
    private static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: NewUITokens.nativeFont(.body)))
    private static let previewHeight = 2 * lineHeight

    private func toggle() { NewHomeInput.animate(NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)) { isExpanded.toggle() } }

    private var fileCount: Int { bulletin.resourcesCount ?? 0 }
    private func commentsLabel(_ count: Int) -> String {
        count == 1 ? String(localized: "1 comment") : String(localized: "\(count.formatted()) comments")
    }

    var body: some View {
        let count = bulletin.commentsCount ?? 0
        VStack(alignment: .leading, spacing: 0) {
            // Open, the row is the top of a text, so it takes no hover fill.
            NewHomeButton(shaped: isExpanded, radius: Radius.m, clearsHoverOnAction: true, action: { toggle() }) {
                HStack(alignment: .top, spacing: Space.s8) {
                    Avatar(
                        name: bulletin.publishedBy?.fullName, imageURL: bulletin.publishedBy?.imageURLString, size: Self.avatarSize,
                        colors: tokens.messageAvatar(for: Avatar.tintSeed(bulletin.publishedBy?.fullName))
                    )
                    VStack(alignment: .leading, spacing: Space.s2) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                            HStack(spacing: Space.s6) {
                                Text(bulletin.publishedBy?.fullName ?? String(localized: "Unknown author"))
                                    .font(NewUITokens.font(.body, .semibold))
                                    .foregroundStyle(tokens.text)
                                    .lineLimit(1)
                                if bulletin.pinned == true {
                                    Image(systemName: Symbol.pinFilled)
                                        .font(.system(size: GlyphSize.micro))
                                        .foregroundStyle(tokens.courseColors(for: courseID).hue)
                                        .accessibilityLabel("Pinned")
                                }
                            }
                            Spacer(minLength: Space.s8)
                            if let date = bulletin.published {
                                UpdatesPostTimestamp(date: date, calendar: displayCalendar)
                                    .foregroundStyle(tokens.muted)
                            }
                        }
                        if !isExpanded {
                            Text(preview)
                                .font(NewUITokens.font(.body))
                                .foregroundStyle(tokens.text)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                // A post's text keeps a readable line inside the full-width row.
                                .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                            if fileCount > 0 || count > 0 {
                                Text([fileCount > 0 ? fileCountLabel(fileCount) : nil, count > 0 ? commentsLabel(count) : nil]
                                    .compactMap(\.self).joined(separator: " · "))
                                    .font(NewUITokens.font(.caption))
                                    .foregroundStyle(tokens.muted)
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.rowInset)
                .padding(.vertical, Space.s8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
            if isExpanded {
                VStack(alignment: .leading, spacing: Space.s6) {
                    RichTextView(html: bulletin.text ?? "", tone: .updates)
                        // The closed row's two lines of preview: a click there closes the post again.
                        .environment(\.foldClick, FoldClick(height: Self.previewHeight + Space.s8, action: { toggle() }))
                        .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                    if !media.isEmpty {
                        RichTextView(blocks: media, tone: .updates, courseID: courseID)
                            .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                    }
                    if fileCount > 0 {
                        UpdatesPostAttachments(bulletinID: bulletin.id, courseID: courseID, count: fileCount, feed: files)
                    }
                    if count > 0 || (ParityGate.writes && bulletin.allowComments == true) {
                        HStack(spacing: Space.s12) {
                            if count > 0 {
                                NewHomeButton(selected: showsComments, radius: Radius.small, action: {
                                    NewHomeInput.animate(NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)) { showsComments.toggle() }
                                }) {
                                    Text(commentsLabel(count))
                                        .font(NewUITokens.font(.caption, .medium))
                                        .foregroundStyle(tokens.muted)
                                        .padding(.horizontal, Space.s8)
                                        .frame(minHeight: Size.controlSmall)
                                }
                                .accessibilityAddTraits(showsComments ? .isSelected : [])
                            }
                            if ParityGate.writes, bulletin.allowComments == true {
                                NewHomeButton(radius: Radius.small, action: {
                                    NewHomeInput.animate(NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)) { showsComments = true }
                                }) {
                                    Label("Comment", systemImage: Symbol.comment)
                                        .font(NewUITokens.font(.caption, .medium))
                                        .foregroundStyle(tokens.muted)
                                        .padding(.horizontal, Space.s8)
                                        .frame(minHeight: Size.controlSmall)
                                }
                            }
                        }
                    }
                    if showsComments {
                        BulletinComments(bulletin: bulletin)
                            .transition(.opacity)
                    }
                }
                .task(id: bulletin) {
                    let html = bulletin.text ?? ""
                    let blocks = await RichTextCache.loadBlocks(html, key: RichTextCache.key(for: html))
                    if !Task.isCancelled { media = bulletin.media(after: blocks) }
                }
                .padding(.leading, Space.rowInset + Self.avatarSize + Space.s8)
                .padding(.trailing, Space.rowInset)
                .padding(.bottom, Space.s8)
                // The text starts where its preview did, beside the avatar and not under it.
                .padding(.top, Space.s2 + Self.lineHeight - Self.avatarSize - Space.s8)
                .transition(.opacity)
            }
            if !isLast {
                Rectangle().fill(tokens.hairline)
                    .frame(height: 0.5)
                    .padding(.leading, Space.rowInset + Self.avatarSize + Space.s8)
                    .padding(.trailing, Space.rowInset)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
