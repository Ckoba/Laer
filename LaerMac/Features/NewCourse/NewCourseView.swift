import LaerCore
import SwiftUI

/// A course in the redesigned interface: one head (name, tabs, Today, search, ⋯) floating over the
/// tab's content.
struct NewCourseView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @State private var query: String
    @State private var searchEndings = 0
    @State private var visited: Set<CourseTab> = []
    @State private var todayRequests = 0
    @AppStorage private var showDescriptions: Bool
    @State private var headLayout = NewCourseHeadLayout()

    let course: Course
    /// Where a snapshot starts; a person starts with an empty field and no folder open.
    let initialOpenFolders: Set<String>
    let initialUpdatesShowTasks: Bool

    init(
        course: Course, initialQuery: String = "", initialOpenFolders: Set<String> = [],
        initialUpdatesShowTasks: Bool = false, initialDescriptionsExpanded: Bool = false
    ) {
        self.course = course
        self.initialOpenFolders = initialOpenFolders
        self.initialUpdatesShowTasks = initialUpdatesShowTasks
        _showDescriptions = AppStorage(wrappedValue: initialDescriptionsExpanded, Self.showDescriptionsKey)
        _query = State(initialValue: initialQuery)
    }

    static let showDescriptionsKey = "coursePlansShowDescriptions"

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    /// The plans are read, or failed, and there is nothing for Today to go to.
    private var hasNoPlans: Bool {
        guard (model.account?.content.plans[course.courseId] ?? []).isEmpty, let state = model.account?.content.plansState[course.courseId] else { return false }
        if case .failed = state.phase { return true }
        return state.lastSuccess != nil
    }

    private var isFinished: Bool {
        let plans = model.account?.content.localPlans(courseId: course.courseId) ?? []
        guard !plans.isEmpty, model.account?.content.plansState[course.courseId]?.lastSuccess != nil else { return false }
        return !PlanOrder.hasPlanAhead(plans, now: Date())
    }

    var body: some View {
        let selected = navigation.tab(for: course.courseId)
        let available = navigation.availableCourseTabs(for: course.courseId)
        let tabs = CourseTab.redesigned.filter { available.contains($0) }
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .top) {
                tokens.canvas
                ForEach(CourseTab.allCases, id: \.self) { tab in
                    let isActive = tab == selected
                    if isActive || visited.contains(tab) {
                        page(for: tab, width: width, height: geometry.size.height)
                            .environment(\.courseTabActive, isActive)
                            .opacity(isActive ? 1 : 0)
                            .zIndex(isActive ? 1 : 0)
                            .allowsHitTesting(isActive)
                            .accessibilityHidden(!isActive)
                            .disabled(!isActive)
                    }
                }
                // Plans has a cover of its own, inside its list, so a pinned topic can sit in the head's row
                // (`NewCourseHeadCover`).
                if selected != .plans { scrim }
                NewCourseHead(
                    title: course.shortTitle, tabs: tabs, selection: selected,
                    select: { navigation.selectCourseTab($0, courseId: course.courseId) },
                    query: $query, searchEndings: searchEndings, searchLabel: searchLabel(for: selected),
                    showsToday: selected == .plans && !isSearching && !hasNoPlans, today: { todayRequests += 1 },
                    hasToday: !isFinished,
                    hasWebsite: model.absoluteURL(course.url) != nil,
                    openWebsite: { if let url = model.absoluteURL(course.url) { NSWorkspace.shared.open(url) } },
                    findsOnCommandF: selected == .plans,
                    searchInMenu: selected == .plans, showDescriptions: selected == .plans ? $showDescriptions : nil,
                    paletteIsOpen: navigation.isPaletteOpen, paletteDismissals: navigation.paletteDismissals,
                    layout: selected == .plans ? headLayout : nil, margins: .head(in: width)
                )
                .zIndex(3)
            }
        }
        .onChange(of: selected, initial: true) { _, tab in visited.insert(tab) }
        // A tab with no search field cannot show or clear its text, so it never carries over to Plans or Resources.
        .onChange(of: selected) { _, tab in
            if searchLabel(for: tab) == nil { query = "" }
        }
        // A page covers the files, but the course's search field still searches those files.
        .onChange(of: query) {
            if selected == .materials, isSearching, navigation.folder(for: course.id).reading != nil {
                navigation.closePage(courseId: course.id)
            }
        }
        .navigationTitle(course.shortTitle)
        // The open search palette uses ⌘1–6 for its own tabs, so the course tabs step aside.
        .courseTabAction(isActive: !navigation.isPaletteOpen) { tab in
            navigation.selectCourseTab(tab, courseId: course.courseId)
        }
        .task { await navigation.probeCourseTabs(for: course.courseId) }
        .accessibilityIdentifier("course.redesigned")
    }

    private var isSearching: Bool { !NewCourseText.words(query).isEmpty }

    /// The one search field filters Plans and Resources.
    private func searchLabel(for tab: CourseTab) -> String? {
        switch tab {
        case .plans: String(localized: "Search Plans")
        case .materials: String(localized: "Search Resources")
        default: nil
        }
    }

    /// The head's soft edge: content scrolls under the head and shows between its controls, softened
    /// toward the top so it never competes with them. There is no solid band (owner, 8 Dec 2026: the
    /// controls are the only objects, like Music's floating bar).
    private var scrim: some View {
        LinearGradient(
            stops: [
                .init(color: tokens.canvas.opacity(0.85), location: 0),
                .init(color: tokens.canvas.opacity(0.55), location: 0.6),
                .init(color: tokens.canvas.opacity(0), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: NewCourseHead.band + NewCourseHead.fade)
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .zIndex(2)
    }

    @ViewBuilder private func page(for tab: CourseTab, width: CGFloat, height: CGFloat) -> some View {
        switch tab {
        case .plans:
            NewCoursePlansView(
                course: course, query: query, width: width, height: height, todayRequests: todayRequests,
                showDescriptions: showDescriptions, headLayout: headLayout,
                endSearch: { query = ""; searchEndings += 1 }, search: { query = $0 }
            )
        case .materials:
            let reading = navigation.folder(for: course.id).reading
            NewCourseResourcesView(course: course, account: model.accountKey, query: query, width: width, openFolders: initialOpenFolders,
                                   endSearch: { if isSearching { query = ""; searchEndings += 1 } })
                .opacity(reading == nil ? 1 : 0)
                .allowsHitTesting(reading == nil)
                .accessibilityHidden(reading != nil)
                .disabled(reading != nil)
                // The page open over the list takes the window's Refresh, as an open task does in Updates.
                .environment(\.courseTabActive, reading == nil && navigation.tab(for: course.courseId) == .materials)
                .overlay {
                    if let reading {
                        PageReaderView(resource: reading) { navigation.closePage(courseId: course.id) }
                            .id(reading.id)
                            .padding(.top, NewCourseHead.band)
                    }
                }
                .accessibilityElement(children: .contain)
        case .updates:
            NewCourseUpdatesView(course: course, showTasks: initialUpdatesShowTasks)
        case .calendar:
            NewCourseCalendarView(course: course)
        case .grades:
            legacy { GradesView(course: course) }
        case .participants:
            legacy { ParticipantsView(course: course) }
        }
    }

    /// A tab not yet redesigned, below the head.
    private func legacy<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .environment(\.pageBackground, tokens.canvas)
            .padding(.top, NewCourseHead.band)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// What a course tab shows in place of its rows, the same on every tab (lead, 10 Dec 2026): the shared empty-state
/// glyph and title at one position, one wording pattern ("No plans", "Plans couldn’t be loaded"), a spinner only
/// while a first load runs, and Retry on every failed first load, as the Updates feed has. Retry is a read.
/// A failed refresh over a saved copy keeps the saved rows and the freshness line instead.
struct NewCourseTabState: View {
    enum Content {
        case message(LocalizedStringKey)
        case collection(CollectionState, empty: LocalizedStringKey, failed: LocalizedStringKey)
    }

    let icon: String
    let content: Content
    var retry: (() async -> Void)? = nil
    @State private var retrying = false

    var body: some View {
        Group {
            switch content {
            case .message(let title):
                NewUIEmptyState(icon: icon, title: title, titleSize: .content) {}
            case .collection(let state, let empty, let failed):
                if state.isWhole {
                    NewUIEmptyState(icon: icon, title: empty, titleSize: .content) {}
                } else {
                    switch state.phase {
                    case .loading:
                        ProgressView().controlSize(.small)
                    case .failed(AppModel.signedOutMessage):
                        // The session banner says it, with its own Sign in.
                        EmptyView()
                    case .idle where state.lastSuccess == nil:
                        NewUIEmptyState(icon: icon, title: "Unavailable until the next refresh", titleSize: .content) {}
                    // Idle after a read that stopped before the first row: whether there are any is not known.
                    case .failed, .idle:
                        NewUIEmptyState(icon: icon, title: failed, titleSize: .content) {
                            if let retry {
                                NewUIEmptyAction(title: "Retry") {
                                    retrying = true
                                    Task { await retry(); retrying = false }
                                }
                                .disabled(retrying)
                                .accessibilityIdentifier("course.retry")
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("course.failed")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}
