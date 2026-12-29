import LaerCore
import SwiftUI

/// Search over everything Laer has read, opened from the toolbar or ⌘K.
/// Arrow keys move, Return opens, Esc closes, ⌘1 to ⌘6 pick a tab under the field.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    /// The query, its results and how they are grouped; this view keeps focus and the selected row.
    @State private var search: SearchSession
    @State private var highlighted: String?
    @State private var contentHeight: CGFloat = 0
    @State private var resultsViewportHeight: CGFloat = .infinity
    @State private var scrollEdges = NewPaletteScrollEdges.Visibility()
    @FocusState private var isFieldFocused: Bool
    @Environment(\.colorScheme) private var scheme
    // Changed in Settings; read here for the status lines and online search.
    @AppStorage("LaerSearchOnline") private var onlinePreference = false
    @AppStorage(AccountSearch.ocrPreference) private var recognizesScans = false
    /// Tracks the pointer so only an actual movement selects a row; a stationary pointer over
    /// the list when the palette opens or returns from Back leaves the selection alone.
    @State private var pointer = PalettePointer()
    /// The row to scroll into view after keyboard navigation or Back.
    @State private var keyboardTarget: String?

    init(restoring state: SearchReturnState? = nil) {
        _search = State(initialValue: SearchSession(restoring: state))
        _highlighted = State(initialValue: state?.selectedID)
        _keyboardTarget = State(initialValue: state?.selectedID)
    }

    private var currentCourseId: Int? {
        // A full-width reader hides the course, so search starts everywhere.
        if case .course(let id) = model.selection, !model.reader.isFull { return id }
        return nil
    }

    private var onlineEnabled: Bool {
        search.onlineEnabled(default: onlinePreference)
    }

    private var sections: [SearchSession.Section] { search.sections(courses: model.account?.courses.all ?? []) }

    /// Every row in the order shown, which is the order the arrow keys walk.
    private var hits: [SearchHit] { sections.flatMap(\.rows).map(\.hit) }

    var body: some View {
        GeometryReader { geo in
        ZStack(alignment: .top) {
            // Dims the whole window, toolbar included, so no strip of the top bar is left bright.
            NewUITokens(scheme: scheme).paletteScrim
                .ignoresSafeArea()
                .onTapGesture(perform: navigation.dismissPalette)
                .accessibilityHidden(true)
            panel(in: geo.size)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Search")
                .accessibilityIdentifier("palette")
        }
        .onContinuousHover(coordinateSpace: .global) { pointer.seed($0) }
        }
        // Focus after the overlay is in the window, or the field never takes it.
        .task {
            if let preset = navigation.takePaletteKind() {
                search.kind = preset
            }
            // Opened inside a course, search starts there; the token in the field widens it.
            if !search.isRestored, let course = currentCourseId { search.scope = .course(course) }
            try? await Task.sleep(for: .milliseconds(50))
            isFieldFocused = true
        }
        .onChange(of: search.query) { highlighted = nil }
        .task(id: search.localRequest(revision: model.account?.search.revision ?? 0)) {
            guard let arrival = await search.runLocal(model) else { return }
            if arrival.isNewQuery { highlighted = nil }
            if highlighted == nil { highlighted = arrival.firstID }
            if search.opensWhenCurrent {
                search.opensWhenCurrent = false
                openHighlighted()
            }
        }
        .task(id: search.unsearchedRequest(model, recognizesScans: recognizesScans)) {
            await search.countUnsearched(model, recognizesScans: recognizesScans)
        }
        .task(id: search.onlineRequest(model, enabled: onlineEnabled)) {
            await search.runOnline(model, enabled: onlineEnabled)
        }
    }

    @ViewBuilder private func panel(in size: CGSize) -> some View {
        let showsResults = !search.query.isEmpty || model.account?.search.indexFailed == true
        let tokens = NewUITokens(scheme: scheme)
        VStack(alignment: .leading, spacing: 0) {
            field
            tabs
            // The field and filters stay put; results and errors grow downward from here.
            if showsResults {
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                results
                status
            }
        }
        .frame(width: min(NewSearchPalette.width, max(size.width - 32, 320)))
        .modifier(NewPaletteSurface())
        .frame(maxHeight: max(size.height - NewSearchPalette.topOffset - 36, 160), alignment: .top)
        .padding(.top, NewSearchPalette.topOffset)
    }

    private var field: some View {
        @Bindable var search = search
        return NewPaletteField(
            text: $search.text,
            placeholder: search.scopedCourse == nil ? String(localized: "Search courses, plans, files and messages") : String(localized: "Search this course"),
            scope: search.scopedCourse.map { ($0, courseTitle($0) ?? String(localized: "This course")) },
            isBusy: search.isBusy(model),
            focus: $isFieldFocused,
            onSubmit: openHighlighted,
            onMove: move,
            onEscape: navigation.dismissPalette,
            onClearScope: { chooseScope(.everywhere) }
        )
    }

    private var tabs: some View {
        NewPaletteTabs(tabs: SearchSession.tabs, selected: search.kind, select: choose) {
            if search.kind == .material { fileTypeMenu }
            scopeMenu
            onlineToggle
        }
    }

    private var onlineToggle: some View {
        let tokens = NewUITokens(scheme: scheme)
        return NewHomeButton(selected: onlineEnabled, radius: 13, action: { setOnline(!onlineEnabled) }) {
            Image(systemName: Symbol.schoolLinks)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(onlineEnabled ? NewSearchPalette.glyphColor(.folder) : tokens.muted)
                .frame(width: 30, height: 26)
        }
        .help("Also search your institution’s itslearning site")
        .accessibilityLabel("Search itslearning online")
        .accessibilityValue(onlineEnabled ? Text("On") : Text("Off"))
        .accessibilityIdentifier("search.online")
    }

    private func setOnline(_ enabled: Bool) {
        search.setOnlineEnabled(enabled)
        isFieldFocused = true
    }

    private var scopeMenu: some View {
        let tokens = NewUITokens(scheme: scheme)
        let scoped = search.scopedCourse != nil
        return Menu {
            Picker("Course scope", selection: Binding(get: { search.scope }, set: { chooseScope($0) })) {
                Text("All courses").tag(SearchSession.Scope.everywhere)
                Divider()
                ForEach(model.account?.courses.all ?? [], id: \.courseId) { course in
                    Text(course.displayTitle).tag(SearchSession.Scope.course(course.courseId))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: scoped ? Symbol.coursesFilled : Symbol.courses)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(scoped ? NewSearchPalette.glyphColor(.folder) : tokens.muted)
                .frame(width: 30, height: 26)
                .background(scoped ? tokens.tint : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .help("Limit search to one course")
        .accessibilityLabel("Course scope")
        .accessibilityValue(courseTitle(search.scopedCourse) ?? String(localized: "All courses"))
        .accessibilityIdentifier("search.scope.menu")
    }

    private func chooseScope(_ scope: SearchSession.Scope) {
        search.scope = scope
        isFieldFocused = true
    }

    private var fileTypeMenu: some View {
        Menu {
            Button("Any type") { search.fileType = nil }
            Divider()
            ForEach(SearchSession.fileTypes, id: \.self) { type in
                Button(type.uppercased()) { search.fileType = type }
            }
        } label: {
            Text(search.fileType?.uppercased() ?? "Any type")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .font(Type.t12)
        .fixedSize()
        .accessibilityLabel("File type")
    }

    private func choose(_ item: SearchKind?) {
        search.kind = item
        isFieldFocused = true
    }

    @ViewBuilder private var results: some View {
        let groups = sections
        let rows = groups.flatMap(\.rows)
        let height = min(contentHeight, NewSearchPalette.maxResultsHeight)
        let selectedID = rows.first(where: { $0.id == highlighted })?.id ?? rows.first?.id
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        emptyState
                    }
                    ForEach(Self.lines(of: groups)) { line in
                        switch line.content {
                        case .title(let title):
                            NewPaletteSectionHeader(title: title)
                        case .result(let row):
                            self.row(row, selected: row.id == selectedID)
                        case .matches(let document):
                            NewPaletteLink(title: Self.matchesLabel(document),
                                           symbol: document.isExpanded ? "chevron.up" : "chevron.down") {
                                search.toggleDocument(document.key)
                            }
                        case .more(let more):
                            NewPaletteLink(title: String(localized: "All \(SearchSession.title(for: more).lowercased())"), symbol: "chevron.right") { choose(more) }
                                .accessibilityIdentifier("search.more.\(more.rawValue)")
                        }
                    }
                    switch search.paging {
                    case .complete:
                        EmptyView()
                    case .more:
                        NewPaletteLink(title: String(localized: "Show more results"), symbol: "chevron.down") { search.showMore() }
                    case .capped:
                        EmptyLine("Showing the first 500 matches. Narrow the search to see different matches.")
                            .padding(Space.s8)
                    }
                }
                .padding(.horizontal, NewSearchPalette.inset)
                .padding(.top, 6)
                .padding(.bottom, Self.resultsBottomPadding)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .onGeometryChange(for: NewPaletteScrollEdges.Visibility.self) { [resultsViewportHeight] proxy in
                    let bounds = proxy.frame(in: .named(Self.resultsSpace))
                    // Padding after the last row can scroll into view without hiding another result.
                    let lastRowBottom = bounds.maxY - Self.resultsBottomPadding
                    return .init(top: bounds.minY < -3, bottom: lastRowBottom > resultsViewportHeight + 4)
                } action: { scrollEdges = $0 }
            }
            .coordinateSpace(name: Self.resultsSpace)
            .frame(idealHeight: height, maxHeight: height)
            .scrollIndicators(.automatic)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                resultsViewportHeight = $0
            }
            .modifier(NewPaletteScrollEdges(edges: scrollEdges))
            // Scrolling to a hovered row would fight the trackpad.
            .onChange(of: keyboardTarget, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }

    /// One line of the list. All sections share one flat list: a result that moved from one section's own list to
    /// another's, as a kind was chosen, kept the highlight it had there.
    private struct Line: Identifiable {
        enum Content {
            case title(String)
            case result(SearchSession.Row)
            case matches(SearchSession.DocumentMatches)
            case more(SearchKind)
        }

        let id: String
        let content: Content
    }

    private static func lines(of sections: [SearchSession.Section]) -> [Line] {
        sections.flatMap { section -> [Line] in
            var lines = section.title.map { [Line(id: "title-\(section.id)", content: .title($0))] } ?? []
            for row in section.rows {
                lines.append(Line(id: row.id, content: .result(row)))
                if let document = row.document { lines.append(Line(id: "matches-\(row.id)", content: .matches(document))) }
            }
            if let more = section.more { lines.append(Line(id: "more-\(section.id)", content: .more(more))) }
            return lines
        }
    }

    private static func matchesLabel(_ document: SearchSession.DocumentMatches) -> String {
        if document.isExpanded { return String(localized: "Hide other matches") }
        return document.count == 1 ? String(localized: "Show 1 match in this document")
            : String(localized: "Show \(document.count) matches in this document")
    }

    private func row(_ row: SearchSession.Row, selected: Bool) -> some View {
        let hit = row.hit
        return NewPaletteRow(hit: hit, subtitle: row.subtitle, showsCourseDot: search.scopedCourse == nil,
                      selected: selected) { open(hit) }
        .accessibilityIdentifier("search.result.\(hit.id)")
        // Only a moving pointer selects: a still pointer over the list on open or scroll leaves the selection alone.
        .onContinuousHover(coordinateSpace: .global) { phase in
            if pointer.moved(phase) { highlighted = hit.id }
        }
    }

    /// Nothing found inside one course offers the same search everywhere.
    @ViewBuilder private var emptyState: some View {
        let offersEverywhere = search.hasSearched && search.scopedCourse != nil && !search.isBusy(model)
        NewPaletteEmpty(
            line: search.isCurrent || model.account?.search.indexFailed == true ? search.emptyText(model) : "",
            showsSpinner: search.showsSearchingSpinner(model),
            action: offersEverywhere && search.isCurrent ? (String(localized: "Search all courses"), {
                chooseScope(.everywhere)
            }) : nil,
            tryOnline: search.offersTryOnline(model, enabled: onlineEnabled) ? { setOnline(true) } : nil
        )
    }

    private nonisolated static let resultsBottomPadding: CGFloat = Space.s12
    private nonisolated static let resultsSpace = "commandPaletteResults"

    @ViewBuilder private var status: some View {
        let lines = search.statusLines(model, recognizesScans: recognizesScans)
        let unsearched = search.unsearchedCount(model)
        if !lines.isEmpty || unsearched > 0 {
            VStack(alignment: .leading, spacing: Space.s4) {
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        ForEach(lines, id: \.self) { Text($0) }
                    }
                    .accessibilityElement(children: .combine)
                }
                if unsearched > 0 {
                    NewPaletteUnsearched(
                        count: unsearched, course: search.scopedCourse,
                        courses: search.scopedCourse == nil ? search.unsearchedCourses(model) : [],
                        closed: { isFieldFocused = true }
                    )
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(NewUITokens(scheme: scheme).muted)
            .padding(.horizontal, NewSearchPalette.inset * 2)
            .padding(.vertical, Space.s6)
        }
    }

    private func move(_ offset: Int) {
        let hits = hits
        guard !hits.isEmpty else { return }
        let index = hits.firstIndex { $0.id == highlighted } ?? 0
        highlighted = hits[min(max(index + offset, 0), hits.count - 1)].id
        keyboardTarget = highlighted
    }

    /// Return on results from an earlier keystroke waits for the current query's results.
    private func openHighlighted() {
        guard search.isCurrent else {
            search.opensWhenCurrent = true
            return
        }
        let hits = hits
        if let selected = hits.first(where: { $0.id == highlighted }) ?? hits.first { open(selected) }
    }

    /// One history entry: Back from the result reopens this palette as it is now.
    private func open(_ hit: SearchHit) {
        navigation.openSearchResult(hit, from: search.returnState(selecting: hit.id))
    }

    private func courseTitle(_ id: Int?) -> String? {
        guard let id else { return nil }
        return model.account?.courses.all.first { $0.courseId == id }?.shortTitle
    }
}

/// Tracks the command palette's pointer so only actual pointer motion changes the selected row.
struct PalettePointer {
    private var location: CGPoint?

    /// Records the pointer's initial position before any row hover arrives.
    mutating func seed(_ phase: HoverPhase) {
        if location == nil, case .active(let point) = phase {
            location = point
        }
    }

    /// Returns true only when the pointer moved from a previously observed position.
    mutating func moved(_ phase: HoverPhase) -> Bool {
        guard case .active(let point) = phase else { return false }
        guard let previous = location else {
            location = point
            return false
        }
        guard point != previous else { return false }
        location = point
        return true
    }
}
