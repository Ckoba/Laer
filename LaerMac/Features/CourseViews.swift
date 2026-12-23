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
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    let course: Course

    var body: some View {
        if usesNewUI {
            NewCourseView(course: course).id(course.courseId)
        } else {
            CourseDetailContent(course: course).id(course.courseId)
        }
    }
}

private struct CourseDetailContent: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let course: Course
    @State private var visited: Set<CourseTab> = []
    @State private var pending: TabChange?
    private struct TabChange: Equatable {
        private static let shift: CGFloat = 12
        let from: CourseTab
        let to: CourseTab

        var offset: CGFloat {
            let order = CourseTab.allCases
            let movesRight = (order.firstIndex(of: to) ?? 0) > (order.firstIndex(of: from) ?? 0)
            return movesRight ? Self.shift : -Self.shift
        }
    }

    private var tabSelection: Binding<CourseTab> {
        let selection = navigation.tabBinding(for: course.courseId)
        return Binding(
            get: { selection.wrappedValue },
            set: { tab in
                if reduceMotion {
                    pending = nil
                    selection.wrappedValue = tab
                } else {
                    pending = TabChange(from: selection.wrappedValue, to: tab)
                }
            }
        )
    }

    var body: some View {
        let selected = navigation.tab(for: course.courseId)
        let plan = selected == .plans ? openedPlan : nil
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if let plan {
                    planHeader(plan)
                } else {
                    header
                }
                CourseTabBar(
                    selection: tabSelection,
                    tabs: navigation.availableCourseTabs(for: course.courseId),
                    onReselect: showRoot
                )
            }
            // The same full-width column as the tab content below (`PageScroll`): the title row, the
            // tab bar and the rows start 24pt from the leading edge and end 24pt from the trailing one.
            .pageColumn()
            .padding(.top, Space.s24)
            ZStack(alignment: .topLeading) {
                ForEach(CourseTab.allCases, id: \.self) { tab in
                    let staged = pending.flatMap { $0.from == selected && $0.to == tab ? $0 : nil }
                    let isActive = tab == selected
                    if isActive || staged != nil || visited.contains(tab) {
                        page(for: tab)
                            .environment(\.courseTabActive, isActive)
                            .offset(x: staged?.offset ?? 0)
                            .opacity(isActive ? 1 : 0)
                            .zIndex(isActive ? 1 : 0)
                            .allowsHitTesting(isActive)
                            .accessibilityHidden(!isActive)
                            .disabled(!isActive)
                            .task(id: staged) {
                                guard let staged else { return }
                                // Install and lay out a newly visited page with no animation.
                                // Only the layers and tab fill move on the following update.
                                await Task.yield()
                                guard !Task.isCancelled, pending == staged,
                                      navigation.tab(for: course.courseId) == staged.from else { return }
                                visited.formUnion([staged.from, staged.to])
                                withMotion(Motion.base, reduceMotion: reduceMotion) {
                                    pending = nil
                                    navigation.selectCourseTab(staged.to, courseId: course.courseId)
                                }
                            }
                    }
                }
            }
            // One 20pt gap from the tab bar to the first content on every tab.
            .environment(\.pageTopInset, Space.s16 + Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .onChange(of: selected, initial: true) { _, tab in
            visited.insert(tab)
            if pending?.from != tab { pending = nil }
        }
        .navigationTitle(plan?.displayTitle ?? course.shortTitle)
        // The open search palette uses ⌘1–6 for its own tabs, so the course tabs step aside.
        .courseTabAction(isActive: !navigation.isPaletteOpen) { tab in
            navigation.selectCourseTab(tab, courseId: course.courseId)
        }
        .task { await navigation.probeCourseTabs(for: course.courseId) }
    }

    private var openedPlan: PlanPreview? {
        guard let planId = navigation.openedPlanId(in: course.courseId) else { return nil }
        return model.plans[course.courseId]?.first { $0.planId == planId }
    }

    @ViewBuilder
    private func page(for tab: CourseTab) -> some View {
        switch tab {
        case .updates:
            if ParityGate.bulletins { BulletinsView(course: course) } else { UpdatesView(course: course) }
        case .materials: MaterialsView(course: course)
        case .plans: PlansView(course: course)
        case .calendar: CourseCalendarView(course: course)
        case .grades: GradesView(course: course)
        case .participants: ParticipantsView(course: course)
        }
    }

    /// Clicking the tab already shown returns it to its top: the whole list rather than one plan or
    /// update, and Files at its root. Each is a history entry, so Back returns to what was open.
    private func showRoot(_ tab: CourseTab) {
        pending = nil
        navigation.showCourseTabRoot(tab, courseId: course.courseId)
    }

    /// The course's colour and name, with "Open on the website" at the column's trailing edge.
    /// The name truncates before the link gives way.
    private var header: some View {
        PageHeader(title: course.shortTitle, dot: Color.course(course.courseId)) {
            websiteLink
        }
    }

    private func planHeader(_ plan: PlanPreview) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    planTitle(plan).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: Space.s8)
                    websiteLink
                }
                HStack(alignment: .top, spacing: Space.s8) {
                    planTitle(plan)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let url = model.absoluteURL(course.url) {
                        IconLinkButton(label: "Open on the website") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            if let metadata = plan.detailMetadata {
                Text(metadata)
                    .font(Type.t13)
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(2)
                    .accessibilityIdentifier("plan.metadata")
            }
        }
        .padding(.bottom, Space.s16)
    }

    private func planTitle(_ plan: PlanPreview) -> some View {
        Text(plan.displayTitle)
            .font(Type.title)
            .foregroundStyle(Color.text)
            .lineLimit(3)
            .help(plan.displayTitle)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("search.plan.\(plan.planId)")
    }

    @ViewBuilder private var websiteLink: some View {
        if let url = model.absoluteURL(course.url) {
            WebsiteLink("Open on the website") { NSWorkspace.shared.open(url) }.fixedSize()
        }
    }
}

/// The course's tabs as one segmented control on a neutral track: the chosen tab is a lifted
/// white pill, never an accent fill. Each tab keeps the identifier of its English name
/// (`tab.Plans`, `tab.Files`, ...), whatever its visible label says. A segmented `Picker` cannot
/// give each segment its own identifier, so this draws the same control with buttons.
private struct CourseTabBar: View {
    @Binding var selection: CourseTab
    let tabs: [CourseTab]
    /// A click on the tab already selected.
    let onReselect: (CourseTab) -> Void
    @Namespace private var pill

    var body: some View {
        // Icons alone when the labels don't fit, rather than cutting a word.
        ViewThatFits(in: .horizontal) {
            row(showsLabels: true)
            row(showsLabels: false)
        }
        .accessibilityElement(children: .contain)
    }

    private func row(showsLabels: Bool) -> some View {
        HStack(spacing: Space.s2) {
            ForEach(tabs, id: \.self) { tab in
                CourseTabButton(
                    tab: tab, showsLabel: showsLabels, isSelected: tab == selection,
                    pill: pill, pillID: showsLabels ? "labels" : "icons"
                ) {
                    // The selection binding stages the page and moves the pill with it.
                    if tab == selection { onReselect(tab) } else { selection = tab }
                }
            }
        }
        .padding(Space.s2)
        .background(RoundedRectangle(cornerRadius: Radius.m + Space.s2, style: .continuous).fill(Color.accentTint))
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct CourseTabButton: View {
    let tab: CourseTab
    let showsLabel: Bool
    let isSelected: Bool
    let pill: Namespace.ID
    let pillID: String
    let action: () -> Void
    @State private var isHovering = false
    // The button's own focus: `\.isFocused` read here, outside the button, is always false.
    @FocusState private var isFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.s6) {
                if !showsLabel {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 12, weight: .regular))
                        .accessibilityHidden(true)
                } else {
                    Text(tab.title)
                        .font(Type.t13)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isSelected || isHovering ? Color.text : Color.textMuted)
            .padding(.horizontal, Space.s12)
            .frame(height: Size.controlSmall)
            .background {
                if isSelected {
                    shape.fill(Color.segmentSelected).shadow(color: Color.shadowPopup, radius: 1, y: 0.5)
                        .matchedGeometryEffect(id: pillID, in: pill)
                } else if isHovering {
                    shape.fill(Color.hover)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay(isFocused ? shape.strokeBorder(Color.accent, lineWidth: 2).padding(-Space.s2) : nil)
        .highlightOnHover { isHovering = $0 }
        .help(showsLabel ? "" : tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(tab.identifier)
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

struct UpdatesView: View {
    @Environment(AppModel.self) private var model
    let course: Course

    var body: some View {
        let items = model.updates[course.courseId] ?? []
        let state = model.updatesState[course.courseId] ?? CollectionState()
        PageScroll(spacing: 0, lazy: true) {
            FreshnessLine(state: state)
            if items.isEmpty {
                EmptyState(state: state, empty: "No recent updates")
            }
            ForEach(items) { update in
                UpdateRow(update: update, courseNames: [course.title, course.displayTitle])
            }
        }
        .dividedRows()
        .accessibilityIdentifier("course.updates")
        .task { await model.loadUpdates(courseId: course.courseId) }
    }
}

/// One update: author, a line of it and the date; the chevron opens the whole text.
struct UpdateRow: View {
    @Environment(AppModel.self) private var model
    let update: CourseUpdate
    /// The course this list belongs to, so a line never repeats it.
    let courseNames: [String]
    @State private var isExpanded = false

    private var html: String {
        update.lightBulletin?.text.flatMap { $0.isEmpty ? nil : $0 } ?? update.text ?? ""
    }

    /// One line beside the author's name: a post's own text, or the website's sentence
    /// without the author and course the row already shows.
    private var preview: String {
        if update.lightBulletin?.text?.isEmpty == false { return RichTextCache.preview(html) }
        let names = [update.locationTitle].compactMap { $0 } + courseNames
        return update.droppingAuthor(from: update.text(withoutCourse: names))
    }

    var body: some View {
        DisclosureRow(isExpanded: $isExpanded, showsChevron: false) {
            HStack(alignment: .center, spacing: Space.s8) {
                Avatar(name: update.publishedBy?.fullName, imageURL: update.publishedBy?.imageURLString, size: 28)
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    Text(update.publishedBy?.fullName ?? "Unknown author")
                        .font(Type.t13.weight(.semibold))
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !isExpanded {
                        Text(preview)
                            .font(Type.t13)
                            .foregroundStyle(Color.textMuted)
                            .lineLimit(1)
                    }
                }
            }
        } trailing: {
            if let date = update.published {
                Text(date.formatted(.relative(presentation: .named)))
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .monospacedDigit()
                    .help("\(date.formatted(date: .abbreviated, time: .omitted)) \(StudyDates.time(date))")
            }
        } children: {
            RichTextView(html: html)
                .readingWidth()
                .padding(.horizontal, Space.s8)
        }
        .contextMenu {
            if let url = model.absoluteURL(update.url) {
                Button("Open on the website") { NSWorkspace.shared.open(url) }
            }
        }
    }
}

/// A course's plans. The current plan leads its topic, in the open topic; below it, plans group
/// under their topics when the course has any, otherwise later ones list first and earlier ones collapse.
struct PlansView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    let course: Course
    @State private var showsPrevious = false
    /// Dotless key so SwiftUI `@AppStorage` observes it via KVO instead of process-wide
    /// `UserDefaults.didChangeNotification`.
    static let showsTopicsKey = "plansShowsTopics"
    static let legacyShowsTopicsKey = "plans.showsTopics"

    /// Courses with topics show them by default; the person can list the plans on their own instead.
    @AppStorage(Self.showsTopicsKey) private var showsTopics = true
    /// Topic groups the person opened or closed; the others follow the current plan.
    @State private var topicExpansion: [String: Bool] = [:]
    @State private var listMemo = Memo<ListKey, ListContent>()

    /// How far plans sit in from their topic's leading edge: the one chevron column's width and gap.
    private static let topicIndent: CGFloat = 20

    private struct ListKey: Equatable {
        var plans: [PlanPreview]
        var topics: [Topic]
        var minute: Date
        var locale: Locale
        var timeZone: TimeZone
    }

    private struct ListContent {
        var sections: PlanSections
        var groups: [PlanTopicGroup]?
        var planRanges: [Int: String]
        var topicRanges: [String: String]
    }

    private func listContent(for plans: [PlanPreview]) -> ListContent {
        let key = ListKey(
            plans: plans, topics: model.topics[course.courseId] ?? [], minute: currentMinute(),
            locale: .current, timeZone: .current
        )
        return listMemo.value(for: key) {
            let now = Date()
            let groups = PlanTopics.groups(plans, topics: key.topics, now: now)
            var planRanges: [Int: String] = [:]
            for plan in plans { planRanges[plan.id] = plan.rangeText }
            var topicRanges: [String: String] = [:]
            for group in groups ?? [] { topicRanges[group.id] = group.rangeText }
            return ListContent(
                sections: PlanOrder.sections(plans, now: now), groups: groups,
                planRanges: planRanges, topicRanges: topicRanges
            )
        }
    }

    var body: some View {
        let items = model.plans[course.courseId] ?? []
        let state = model.plansState[course.courseId] ?? CollectionState()
        // Rich descriptions and expanded rows change height when the reader narrows this pane.
        // Keep the stack eager: lazy scroll offset correction repeatedly repositioned those rows
        // during the split layout and could freeze the window.
        PageScroll(spacing: 0) {
            FreshnessLine(state: state)
            if let planId = navigation.openedPlanId(in: course.courseId) {
                let plan = items.first { $0.planId == planId }
                HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                    if plan != nil {
                        Text(course.shortTitle)
                            .font(Type.t13)
                            .foregroundStyle(Color.textMuted)
                            .lineLimit(1)
                            .help(course.shortTitle)
                    }
                    InlineLink("All plans") { navigation.showCourseTabRoot(.plans, courseId: course.courseId) }
                        .fixedSize()
                }
                .padding(.bottom, Space.s8)
                if let plan {
                    PlanContents(
                        plan: plan, courseId: course.courseId, note: model.lectureNote(for: plan, course: course),
                        flushLeading: true
                    )
                } else {
                    EmptyState(state: state, empty: "This plan is unavailable")
                }
            } else {
                let list = listContent(for: items)
                if items.isEmpty { EmptyState(state: state, empty: "No plans") }
                if list.groups != nil { showSwitch }
                if let groups = list.groups, showsTopics {
                    topicGroups(groups, list: list)
                } else {
                    if let next = list.sections.next {
                        CurrentPlan(
                            plan: next, courseId: course.courseId, note: model.lectureNote(for: next, course: course),
                            timeZone: model.profileTimeZone
                        )
                        .padding(.bottom, Space.s8)
                    }
                    flatSections(list)
                }
            }
        }
        .accessibilityIdentifier("course.plans")
        .dividedRows()
        .task {
            async let plans: Void = model.loadPlans(courseId: course.courseId)
            async let topics: Void = model.loadTopics(courseId: course.courseId)
            _ = await (plans, topics)
        }
        .courseRefresh { [courseId = course.courseId] in
            async let plans: Void = model.loadPlans(courseId: courseId, force: true)
            async let topics: Void = model.loadTopics(courseId: courseId, force: true)
            _ = await (plans, topics)
        }
    }

    /// Topics or plans alone, for a course that has topics.
    private var showSwitch: some View {
        SectionTabs(
            selection: $showsTopics,
            items: [(true, "Topics", Symbol.folder), (false, "Plans", Symbol.brief)],
            identifier: { $0 ? "plans.mode.topics" : "plans.mode.plans" }
        )
        .accessibilityLabel("Show")
        .padding(.bottom, Space.s12)
    }

    /// Each topic as a group that opens in place, in the course's topic order, then plans without one.
    /// The topic holding the current plan is open, with that plan first.
    @ViewBuilder private func topicGroups(_ groups: [PlanTopicGroup], list: ListContent) -> some View {
        let current = list.sections.next
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            let holdsCurrent = current.map { next in group.plans.contains { $0.planId == next.planId } } ?? false
            let isExpanded = Binding(
                get: { topicExpansion[group.id] ?? holdsCurrent },
                set: { topicExpansion[group.id] = $0 }
            )
            Disclosure(
                title: group.name ?? "Other plans", count: group.plans.count,
                isExpanded: isExpanded, isTopic: true, trailing: list.topicRanges[group.id]
            )
            .padding(.horizontal, -Space.s8)
            .padding(.top, index == 0 ? 0 : Space.s8)
            if isExpanded.wrappedValue {
                // Everything starts under the topic's label, 20pt in from its chevron, so the nesting reads.
                let lead = holdsCurrent ? current : nil
                let rest = group.plans.filter { $0.planId != lead?.planId }
                if let lead {
                    CurrentPlan(
                        plan: lead, courseId: course.courseId, note: model.lectureNote(for: lead, course: course),
                        timeZone: model.profileTimeZone
                    )
                    .padding(.leading, Self.topicIndent)
                    .padding(.bottom, rest.isEmpty ? 0 : Space.s8)
                }
                ForEach(rest) { plan in
                    PlanRow(
                        plan: plan, courseId: course.courseId, note: model.lectureNote(for: plan, course: course),
                        range: list.planRanges[plan.id], isLast: plan.id == rest.last?.id
                    )
                    .padding(.leading, Self.topicIndent - Space.s8)
                    .padding(.trailing, -Space.s8)
                }
            }
        }
    }

    @ViewBuilder private func flatSections(_ list: ListContent) -> some View {
        let sections = list.sections
        // Row text starts at the page's inset, like the title: the rows reach 8pt into the gutter.
        let startsPage = sections.next == nil && list.groups == nil
        if !sections.upcoming.isEmpty {
            PlanSectionHeader(title: "Later", count: sections.upcoming.count, first: startsPage)
            ForEach(sections.upcoming) { plan in
                PlanRow(
                    plan: plan, courseId: course.courseId, note: model.lectureNote(for: plan, course: course),
                    range: list.planRanges[plan.id], isLast: plan.id == sections.upcoming.last?.id
                )
                .padding(.horizontal, -Space.s8)
            }
        }
        if !sections.undated.isEmpty {
            PlanSectionHeader(title: "Without dates", count: sections.undated.count, first: startsPage && sections.upcoming.isEmpty)
            ForEach(sections.undated) { plan in
                PlanRow(
                    plan: plan, courseId: course.courseId, note: nil,
                    range: list.planRanges[plan.id], isLast: plan.id == sections.undated.last?.id
                )
                .padding(.horizontal, -Space.s8)
            }
        }
        if !sections.previous.isEmpty {
            Disclosure(title: "Previous lectures", count: sections.previous.count, isExpanded: $showsPrevious)
                .padding(.horizontal, -Space.s8)
                .padding(.top, Space.s16)
            if showsPrevious {
                ForEach(sections.previous) { plan in
                    PlanRow(
                        plan: plan, courseId: course.courseId, note: model.lectureNote(for: plan, course: course),
                        range: list.planRanges[plan.id], isLast: plan.id == sections.previous.last?.id
                    )
                    .padding(.horizontal, -Space.s8)
                }
            }
        }
    }
}

extension PlanPreview {
    fileprivate var displayTitle: String {
        name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Untitled plan"
    }

    fileprivate var detailMetadata: String? {
        let topicName = topic?.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let distinctTopic = topicName.flatMap { $0.compare(displayTitle, options: .caseInsensitive) == .orderedSame ? nil : $0 }
        let date = start != nil || stop != nil ? rangeText : nil
        return [distinctTopic, date].compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    /// The plan's dates in the one week-range format Plans and Calendar share; "From" or "Until"
    /// when only one end is known, "No dates" when neither is.
    fileprivate var rangeText: String {
        if let start, let stop {
            return StudyDates.weekRange(start, stop)
        }
        return StudyDates.planRange(start: start, stop: stop)
    }
}

extension PlanTopicGroup {
    /// The span of the topic's dated plans, in the plans' own range format, or nil when none has dates.
    fileprivate var rangeText: String? {
        let dates = plans.flatMap { [$0.start, $0.stop] }.compactMap { $0 }
        guard let first = dates.min(), let last = dates.max() else { return nil }
        return first < last ? StudyDates.weekRange(first, last) : first.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// A section heading inside a course page: the shared `SectionHeader`, without its space above
/// when it is the first thing on the page.
private struct PlanSectionHeader: View {
    let title: String
    let count: Int
    let first: Bool

    var body: some View {
        SectionHeader(title: title, count: count)
            .padding(.top, first ? -(Space.s16 + Space.s4) : 0)
    }
}

/// A row that shows or hides a group, with a count.
struct Disclosure: View {
    let title: String
    var count: Int? = nil
    @Binding var isExpanded: Bool
    /// A topic heading over plans: a 15pt group header, its chevron 14pt wide so the
    /// plans below can start 20pt in, under its label.
    var isTopic = false
    /// Quiet text at the trailing edge, such as a topic's dates.
    var trailing: String? = nil

    var body: some View {
        RowButton(action: { isExpanded.toggle() }) {
            // Expands in place: a leading triangle that turns, the count after the title.
            HStack(spacing: Space.s6) {
                Image(systemName: Symbol.disclosure)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.textMuted)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .motion(Motion.fast, value: isExpanded)
                    .frame(width: isTopic ? 14 : Size.iconSmall)
                    .accessibilityHidden(true)
                Text(title)
                    .font(isTopic ? Type.group : Type.t12)
                    .foregroundStyle(Color.text)
                if let count {
                    Text(count.formatted()).font(isTopic ? Type.groupCount : Type.t11).monospacedDigit().foregroundStyle(Color.textMuted)
                }
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing)
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .undividedRows()
        .accessibilityLabel(isExpanded ? "Hide \(title.lowercased())" : "Show \(title.lowercased())")
    }
}

/// The current plan, leading its topic with no card behind it: its title (13pt semibold, under the 15pt topic header) with
/// its time trailing on the same line, its files 16pt in below it, then its brief.
private struct CurrentPlan: View {
    let plan: PlanPreview
    let courseId: Int
    let note: LectureNote?
    let timeZone: TimeZone?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                Text(plan.name ?? "Untitled plan")
                    .font(Type.t13.weight(.semibold))
                    .foregroundStyle(Color.text)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.s8)
                Text(StudyDates.lecture(plan, timeZone: timeZone) ?? plan.rangeText)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            if let text = plan.planDescription, !text.isEmpty {
                RichTextView(html: text)
                    .readingWidth()
            }
            PlanColumnsText(plan: plan)
            if let elements = plan.elements, !elements.isEmpty {
                // Rows carry their own 8pt, so 8 more puts the files' icons 16pt in from the title.
                VStack(alignment: .leading, spacing: Space.s2) {
                    ForEach(elements) { element in
                        PlanElementRow(element: element, courseId: courseId)
                            .accessibilityIdentifier("plan.resource.\(element.id)")
                    }
                }
                .looksUpFilesAhead(plan: plan, courseId: courseId)
                .undividedRows()
                .padding(.leading, Space.s8)
                .padding(.trailing, -Space.s8)
            }
            if let note, note.brief != nil || note.status == .noTeaching {
                BriefBlock(note: note)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Any other plan: a divided row that opens its description and files in place. The week range
/// and the chevron sit together at the trailing edge, never right after the title.
private struct PlanRow: View {
    let plan: PlanPreview
    let courseId: Int
    let note: LectureNote?
    let range: String?
    /// The last row of its group draws no hairline.
    var isLast = false
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RowButton(action: { isExpanded.toggle() }) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    Text(plan.name ?? "Untitled plan")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .lineLimit(2)
                    Spacer(minLength: Space.s8)
                    indicators
                    RowTrailing(date: range)
                }
            }
            .environment(\.rowDividerHidden, isExpanded || isLast)
            .accessibilityIdentifier("plan.row.\(plan.planId)")
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
            if isExpanded {
                PlanContents(plan: plan, courseId: courseId, note: note)
                    .padding(.leading, Space.s16)
                if !isLast { RowDivider() }
            }
        }
    }

    /// A brief and the file count, quiet marks before the date.
    @ViewBuilder private var indicators: some View {
        HStack(spacing: Space.s12) {
            if note?.brief != nil {
                Image(systemName: Symbol.brief)
                    .font(.system(size: 11, weight: .regular))
                    .help("Brief")
                    .accessibilityLabel("Brief")
            }
            if let count = plan.elements?.count, count > 0 {
                HStack(spacing: Space.s4) {
                    Image(systemName: Symbol.material)
                        .font(.system(size: 11, weight: .regular))
                    Text(count.formatted()).monospacedDigit()
                }
                .help(count == 1 ? "1 file" : "\(count) files")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(count == 1 ? "1 file" : "\(count) files")
            }
        }
        .font(Type.t11)
        .foregroundStyle(Color.textMuted)
    }
}

private struct PlanContents: View {
    let plan: PlanPreview
    let courseId: Int
    let note: LectureNote?
    var flushLeading = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if let text = plan.planDescription, !text.isEmpty {
                RichTextView(html: text)
                    .readingWidth()
                    .padding(.horizontal, Space.s8)
                    .padding(.bottom, Space.s4)
            }
            if plan.columns?.isEmpty == false {
                PlanColumnsText(plan: plan)
                    .padding(.horizontal, Space.s8)
                    .padding(.bottom, Space.s4)
            }
            ForEach(plan.elements ?? []) { element in
                PlanElementRow(
                    element: element, courseId: courseId, iconAlignment: flushLeading ? .leading : .center
                )
                .accessibilityIdentifier("plan.resource.\(element.id)")
            }
            .looksUpFilesAhead(plan: plan, courseId: courseId)
            if let note, note.brief != nil || note.status == .noTeaching {
                BriefBlock(note: note)
                    .padding(.horizontal, Space.s8)
                    .padding(.top, Space.s8)
            }
        }
        .undividedRows()
        // Prose and file labels share the row's 8pt inset. In a single plan, start both at the page gutter.
        .padding(.horizontal, flushLeading ? -Space.s8 : 0)
        .padding(.bottom, Space.s8)
    }
}

extension View {
    /// The unsaved files on screen are looked up ahead of a click while this is shown. Decision 0020.
    func looksUpFilesAhead(_ resources: [Resource], place: String) -> some View {
        modifier(FilesAhead(resources: resources, place: place))
    }

    fileprivate func looksUpFilesAhead(plan: PlanPreview, courseId: Int) -> some View {
        let files = (plan.elements ?? []).filter { $0.isFolder != true && $0.isResource != false }
            .map { Resource(planElement: $0, courseId: courseId) }
        return looksUpFilesAhead(files, place: "plan.\(courseId).\(plan.id)")
    }
}

private struct FilesAhead: ViewModifier {
    @Environment(AppModel.self) private var model
    let resources: [Resource]
    let place: String

    func body(content: Content) -> some View {
        content
            .task(id: [place] + resources.map(\.id)) { model.links.open(place, showing: resources) }
            .onDisappear { model.links.leave(place) }
    }
}

/// A file in a plan opens in the right panel; supported links open in Laer.
private struct PlanElementRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    let element: PlanPreview.Element
    let courseId: Int
    var iconAlignment: Alignment = .center

    private var opensInApp: Bool { element.isFolder != true && element.isResource != false }
    private var resource: Resource { Resource(planElement: element, courseId: courseId) }

    /// The symbol Files gives the same kind of item: folder, link, or the one glyph for the file's type.
    private var symbol: String {
        if element.isFolder == true { return Symbol.folder }
        if element.isResource == false { return Symbol.link }
        return Symbol.file(extension: ((element.title ?? "") as NSString).pathExtension)
    }

    var body: some View {
        RowButton(action: open) {
            HStack(spacing: Space.s6) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: Size.icon, height: Size.icon, alignment: iconAlignment)
                    .foregroundStyle(Color.textMuted)
                    .accessibilityHidden(true)
                Text(element.title ?? "Untitled")
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                if element.isHomework == true {
                    Text("Homework")
                        .font(Type.t11)
                        .foregroundStyle(Color.textMuted)
                }
                Spacer(minLength: Space.s8)
                if model.downloadStates[resource.id] == .downloading {
                    Spinner()
                } else if case .failed(let message)? = model.downloadStates[resource.id] {
                    ErrorLine(message)
                } else if model.savedAssets[resource.id] != nil {
                    SavedMark()
                }
            }
        }
        .accessibilityElement(children: .combine)
        .onHover { if opensInApp { model.links.pointer(resource, isOver: $0) } }
        .contextMenu {
            MaterialActions(resource: resource, allowsSaving: allowsSaving, openSaved: open, openUnsaved: open)
        }
    }

    private var allowsSaving: Bool { opensInApp && model.downloadStates[resource.id] != .websiteOnly }

    private func open() {
        navigation.openPlanElement(element, courseId: courseId)
    }
}

struct UpcomingView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var onlyActive = true
    @State private var memo = Memo<UpcomingKey, UpcomingSections>()
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    @Environment(\.colorScheme) private var scheme

    /// In `Navigation`, so the open assignment is a history entry.
    private var openAssignment: StudyTask? { navigation.openTask }

    var body: some View {
        Group {
            if let task = openAssignment, let elementId = task.elementId {
                if task.opensAssignment {
                    AssignmentView(
                        elementId: elementId, title: task.title, draft: navigation.assignmentDraft(for: elementId)
                    ) { navigation.leaveTask(inNewInterface: usesNewUI) }
                        .id(elementId)
                } else {
                    PageReaderView(resource: task.pageResource(elementId: elementId)) { navigation.leaveTask(inNewInterface: usesNewUI) }
                }
            } else if case .task(let id) = navigation.searchTarget?.destination {
                PageScroll {
                    // A task opened on its own from Search keeps a way to the whole list.
                    InlineLink("All assignments") { navigation.clearSearchTarget() }
                        .padding(.bottom, Space.s8)
                    if let task = model.tasks.first(where: { $0.taskId == id }) {
                        TaskRow(task: task)
                    } else {
                        EmptyState(state: model.tasksState, empty: "This task is unavailable")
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
        let state = model.tasksState
        let activeIds = onlyActive ? Set(model.activeCourses.map(\.courseId)) : []
        let tasks = model.tasks
        let now = currentMinute()
        let sections = memo.value(for: UpcomingKey(tasks: tasks, activeIds: activeIds, minute: now)) {
            UpcomingList.sections(tasks, activeCourseIds: activeIds, now: now, calendar: .current)
        }
        let groups: [(String, [StudyTask])] = [
            ("Overdue", sections.overdue), ("Today", sections.today),
            ("This week", sections.thisWeek), ("Later", sections.later),
        ]
        let firstGroup = groups.first { !$0.1.isEmpty }?.0 ?? (sections.noDeadline.isEmpty ? nil : "No deadline")
        // The header scrolls with the list, inside the one page inset, so nothing is reserved
        // between the title and the first heading: the first heading drops its space above.
        return PageScroll(spacing: 0, lazy: true) {
            PageHeader(title: "Assignments") {
                if model.archivedCourses.isEmpty == false {
                    if usesNewUI {
                        NewSegmentSwitch(
                            tokens: NewUITokens(scheme: scheme), selection: $onlyActive,
                            items: [(true, String(localized: "Active courses")), (false, String(localized: "All courses"))],
                            identifier: { "tab.\($0)" }
                        )
                    } else {
                        SectionTabs(
                            selection: $onlyActive,
                            items: [(true, "Active courses", Symbol.star), (false, "All courses", Symbol.course)]
                        )
                    }
                }
            }
            FreshnessLine(state: state)
            if groups.allSatisfy({ $0.1.isEmpty }), sections.noDeadline.isEmpty {
                EmptyState(state: state, empty: "No upcoming tasks")
            }
            ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { title, tasks in
                ListGroup(title: title, count: tasks.count) {
                    ForEach(tasks) { task in
                        TaskRow(
                            task: task,
                            isOverdue: StudyDates.usable(task.deadline).map { $0 < now } ?? false,
                            now: now
                        )
                    }
                }
                .padding(.top, Self.groupTopAdjustment(isFirst: title == firstGroup))
            }
            if !sections.noDeadline.isEmpty {
                // A plain heading like the others; its rows are always shown.
                ListGroup(title: "No deadline", count: sections.noDeadline.count) {
                    ForEach(sections.noDeadline) { task in
                        TaskRow(task: task, now: now, underNoDeadline: true)
                    }
                }
                .padding(.top, Self.groupTopAdjustment(isFirst: firstGroup == "No deadline"))
            }
        }
        .dividedRows(on: usesNewUI ? NewUITokens(scheme: scheme).canvas : .stage)
        // Beside a file at the narrowest window, a date moves under its title instead of crushing it.
        .environment(\.stacksListRowMeta, usesNewUI)
        // The new interface's pages share one canvas: Calendar and Messages beside it are not white.
        .environment(\.pageBackground, usesNewUI ? NewUITokens(scheme: scheme).canvas : .stage)
        .navigationTitle("Assignments")
        .task { await model.loadTasks() }
    }
}

/// An assignment: title and course on the left, the status and deadline on one line on the right.
struct TaskRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    let task: StudyTask
    /// Draws the date in `Color.danger`. There is no "Overdue" word or badge.
    var isOverdue = false
    /// The clock for the new interface's "Overdue" wording; the list passes its minute.
    var now: Date = .now
    /// The row is listed under "No deadline", which the new interface's row then leaves unsaid.
    var underNoDeadline = false
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    @Environment(\.colorScheme) private var scheme
    @State private var action = WriteAction()

    private var isAssignment: Bool { task.opensAssignment }

    private var destination: Navigation.TaskDestination { navigation.taskDestination(for: task) }

    private var canComplete: Bool { ParityGate.writes && task.elementId != nil }

    private var opens: (() -> Void)? {
        if case .unavailable = destination { return nil }
        return { navigation.openTask(task) }
    }

    var body: some View {
        if usesNewUI { redesignedBody } else { classicBody }
    }

    /// The same task row as Course → Updates (glyph, bold title, "Overdue · date · status"), with the course named
    /// and dotted first on the line under the title, because this list spans courses.
    private var redesignedBody: some View {
        let tokens = NewUITokens(scheme: scheme)
        let name = model.courses.first(where: { $0.courseId == task.courseId })?.shortTitle ?? task.courseTitle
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

    @ViewBuilder private var classicBody: some View {
        // A title may take two lines, so a long one never truncates beside its deadline.
        let course = model.courses.first(where: { $0.courseId == task.courseId })?.shortTitle ?? task.courseTitle
        ListRow(
            title: task.title,
            subtitle: StudyDates.taskSubtitle(course: course, status: task.status),
            subtitleDot: task.courseId.map { Color.course($0) },
            action: opens,
            meta: { meta }
        )
        .accessibilityIdentifier("assignment.task.\(task.taskId)")
        .contextMenu { menu }
    }

    /// The date on one line, red when overdue. The submission state is on the subtitle line.
    /// No chevron: rows that open an item show it by hover; rows that leave for the website end in the arrow.
    @ViewBuilder private var meta: some View {
        let deadline = StudyDates.usable(task.deadline)
        let date = deadline.map { StudyDates.relative($0) }
        let leavesApp: Bool = { if case .website = destination { return true } else { return false } }()
        if date != nil || leavesApp {
            HStack(spacing: Space.s8) {
                RowTrailing(date: date, isOverdue: isOverdue)
                if leavesApp { WebsiteMark() }
            }
            .help(StudyDates.deadline(task.deadline))
        }
        if action.isRunning { Spinner() }
        if case .failed(let message) = action.phase { ErrorLine(message) }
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
        let assignment = isAssignment
        if await action.run({
            try await model.write {
                try await $0.setTaskStatus(elementId: elementId, personId: person.personId, status: .completed, isAssignment: assignment)
            }
        }) {
            await model.refreshTasks()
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

/// A plan's own text columns, such as a reading list, each under its heading.
private struct PlanColumnsText: View {
    let plan: PlanPreview

    var body: some View {
        let columns = plan.columns ?? []
        if !columns.isEmpty {
            VStack(alignment: .leading, spacing: Space.s8) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    VStack(alignment: .leading, spacing: Space.s2) {
                        if let heading = column.heading, !heading.isEmpty {
                            Text(heading)
                                .font(Type.t11.weight(.semibold))
                                .foregroundStyle(Color.textMuted)
                        }
                        Text(column.plainText)
                            .font(Type.t13)
                            .foregroundStyle(Color.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .readingWidth()
        }
    }
}
