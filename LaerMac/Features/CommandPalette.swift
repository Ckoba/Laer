import LaerCore
import SwiftUI

/// Search over everything Laer has read, opened from the toolbar or ⌘K.
/// Arrow keys move, Return opens, Esc closes, ⌘1 to ⌘6 pick a tab along the bottom.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    /// The query, its results and how they are grouped; this view keeps focus and the selected row.
    @State private var search: SearchSession
    @State private var highlighted: String?
    @State private var contentHeight: CGFloat = 0
    @FocusState private var isFieldFocused: Bool
    // Changed in Settings; read here for the status lines and online search.
    @AppStorage("LaerSearchOnline") private var onlineEnabled = false
    @AppStorage(AppModel.searchOCRPreference) private var recognizesScans = false
    /// Return pressed before the current query's results arrived opens the first of them.
    @State private var opensWhenCurrent = false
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
        if case .course(let id) = model.selection, !model.viewerIsFull { return id }
        return nil
    }

    private var sections: [SearchSession.Section] { search.sections(courses: model.courses) }
    /// Every row in the order shown, which is the order the arrow keys walk.
    private var hits: [SearchHit] { sections.flatMap(\.rows).map(\.hit) }

    var body: some View {
        GeometryReader { geo in
        ZStack(alignment: .top) {
            // Dims the whole window, toolbar included, so no strip of the top bar is left bright.
            Color.scrim.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                field
                Rectangle().fill(Color.border).frame(height: 1)
                // The filters stay under the field whether or not there are results.
                tabBar
                if !search.query.isEmpty || model.searchIndexFailed {
                    Rectangle().fill(Color.border).frame(height: 1)
                    results
                    status
                }
            }
            .frame(width: Size.palette)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Color.borderStrong, lineWidth: 1))
            .floatShadow()
            // The whole panel fits the window with 80pt to spare; the results scroll inside.
            .frame(maxHeight: max(geo.size.height - Self.topOffset - 80, 160), alignment: .top)
            .padding(.top, Self.topOffset)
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
        .task(id: search.localRequest(revision: model.searchRevision)) {
            guard let arrival = await search.runLocal(model) else { return }
            if arrival.isNewQuery { highlighted = nil }
            if highlighted == nil { highlighted = arrival.firstID }
            if opensWhenCurrent {
                opensWhenCurrent = false
                openHighlighted()
            }
        }
        .task(id: search.onlineRequest(model, enabled: onlineEnabled)) {
            await search.runOnline(model, enabled: onlineEnabled)
        }
    }

    private var field: some View {
        @Bindable var search = search
        return HStack(spacing: Space.s8) {
            Image(systemName: Symbol.search)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Color.textMuted)
                .accessibilityHidden(true)
            if let course = search.scopedCourse {
                courseToken(course)
            }
            TextField(search.scopedCourse == nil ? "Search courses, plans, files and messages" : "Search this course", text: $search.text)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Color.text)
                .focused($isFieldFocused)
                .onSubmit(openHighlighted)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onKeyPress(.escape) { close(); return .handled }
                // Backspace in an empty field removes the course token, as in Mail and Finder.
                .onKeyPress(.delete) {
                    guard search.text.isEmpty, search.scopedCourse != nil else { return .ignored }
                    search.scope = .everywhere
                    return .handled
                }
                .accessibilityLabel("Search")
        }
        .padding(.horizontal, Space.s12)
        .frame(height: 48)
    }

    /// The course search is limited to, removable with its button or Backspace.
    private func courseToken(_ course: Int) -> some View {
        HStack(spacing: Space.s4) {
            Circle()
                .fill(Color.course(course))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(courseTitle(course) ?? "This course")
                .font(Type.t12)
                .foregroundStyle(Color.text)
                .lineLimit(1)
            Button {
                search.scope = .everywhere
                isFieldFocused = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.textMuted)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search all courses")
            .accessibilityIdentifier("search.scope.clear")
        }
        .padding(.leading, Space.s6)
        .padding(.trailing, Space.s2)
        .frame(height: 22)
        .frame(maxWidth: 180, alignment: .leading)
        .fixedSize()
        .background(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).fill(Color.selected))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Searching in \(courseTitle(course) ?? "this course")")
        .accessibilityIdentifier("search.scope")
    }

    /// Kinds along the bottom edge; the file type menu joins them under Files.
    private var tabBar: some View {
        HStack(spacing: Space.s2) {
            ForEach(Array(SearchSession.tabs.enumerated()), id: \.offset) { index, item in
                tabButton(item, number: index + 1)
            }
            Spacer(minLength: Space.s8)
            if search.isBusy(model) {
                Spinner()
            }
            if search.kind == .material { fileTypeMenu }
        }
        .padding(.horizontal, Space.s8)
        .padding(.vertical, Space.s6)
    }

    private func tabButton(_ item: SearchKind?, number: Int) -> some View {
        let selected = search.kind == item
        let title = item.map(SearchSession.title(for:)) ?? "All"
        return Button { choose(item) } label: {
            Text(title)
                .font(Type.t12)
                .foregroundStyle(selected ? Color.text : Color.textMuted)
                .padding(.horizontal, Space.s8)
                .frame(height: Size.controlSmall)
                .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(selected ? Color.selected : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
        .help("\(title) (⌘\(number))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("search.tab.\(item?.rawValue ?? "all")")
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
        let selectedID = rows.first(where: { $0.id == highlighted })?.id ?? rows.first?.id
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        emptyState
                            .padding(Space.s8)
                    }
                    ForEach(groups) { group in
                        if let title = group.title {
                            Text(title)
                                .font(Type.t11)
                                .foregroundStyle(Color.textMuted)
                                .padding(.horizontal, Space.s8)
                                .padding(.top, group.id == groups.first?.id ? Space.s4 : Space.s12)
                                .padding(.bottom, Space.s4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(group.rows) { row in
                            self.row(row, selected: row.id == selectedID)
                            if let document = row.document {
                                Button(document.isExpanded ? "Hide other matches" : "Show \(document.count) matches in this document") {
                                    search.toggleDocument(document.key)
                                }
                                .buttonStyle(.plain)
                                .font(Type.t11)
                                .foregroundStyle(Color.accent)
                                .padding(.leading, Size.icon + Space.s12)
                                .padding(.bottom, Space.s4)
                            }
                        }
                        if let more = group.more {
                            Button("All \(SearchSession.title(for: more).lowercased())") { choose(more) }
                                .buttonStyle(.plain)
                                .font(Type.t11)
                                .foregroundStyle(Color.accent)
                                .padding(.leading, Size.icon + Space.s12)
                                .padding(.vertical, Space.s4)
                                .accessibilityIdentifier("search.more.\(more.rawValue)")
                        }
                    }
                    switch search.paging {
                    case .complete:
                        EmptyView()
                    case .more:
                        Button("Show more results") { search.showMore() }
                            .padding(Space.s8)
                    case .capped:
                        EmptyLine("Showing the first 500 matches. Narrow the search to see different matches.")
                            .padding(Space.s8)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            // Hug the rows up to a whole number of rows; past that the scrollbar says there is more.
            .frame(idealHeight: resultsHeight, maxHeight: resultsHeight)
            .scrollIndicators(.visible)
            // Scrolling to a hovered row would fight the trackpad.
            .onChange(of: keyboardTarget, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }

    private func row(_ row: SearchSession.Row, selected: Bool) -> some View {
        let hit = row.hit
        return RowButton(selected: selected, action: { open(hit) }) {
            HitRow(hit: hit, subtitle: row.subtitle, showsCourseDot: search.scopedCourse == nil)
        }
        // The selection is the row's own background, behind its text.
        .environment(\.rowSelectedFill, Color.accent.opacity(0.15))
        .environment(\.rowSurface, .clear)
        .accessibilityIdentifier("search.result.\(hit.id)")
        .id(hit.id)
        // Only a moving pointer selects: a still pointer over the list on open or scroll leaves the selection alone.
        .onContinuousHover(coordinateSpace: .global) { phase in
            if pointer.moved(phase) { highlighted = hit.id }
        }
    }

    /// Nothing found inside one course offers the same search everywhere.
    @ViewBuilder private var emptyState: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if search.showsSearchingSpinner(model) {
                Spinner()
            } else {
                EmptyLine(search.emptyText(model))
            }
            if search.hasSearched, search.scopedCourse != nil, !search.isBusy(model) {
                Button("Search all courses") {
                    search.scope = .everywhere
                    isFieldFocused = true
                }
                .buttonStyle(.plain)
                .font(Type.t12)
                .foregroundStyle(Color.accent)
                .padding(.horizontal, Space.s8)
            }
        }
    }

    /// Capped on a row boundary, so no result is ever cut through its text.
    private var resultsHeight: CGFloat {
        guard contentHeight > Self.maxResultsHeight else { return contentHeight }
        let rows = ((Self.maxResultsHeight - Space.s8) / Self.rowHeight).rounded(.down)
        return rows * Self.rowHeight + Space.s8
    }

    private static let rowHeight: CGFloat = 44
    private static let maxResultsHeight: CGFloat = 400

    @ViewBuilder private var status: some View {
        let lines = search.statusLines(model, recognizesScans: recognizesScans)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: Space.s4) {
                ForEach(lines, id: \.self) { Text($0) }
            }
            .font(Type.t11)
            .foregroundStyle(Color.textMuted)
            .padding(.horizontal, Space.s12)
            .padding(.vertical, Space.s6)
            .accessibilityElement(children: .combine)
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
            opensWhenCurrent = true
            return
        }
        let hits = hits
        if let selected = hits.first(where: { $0.id == highlighted }) ?? hits.first { open(selected) }
    }

    /// One history entry: Back from the result reopens this palette as it is now.
    private func open(_ hit: SearchHit) {
        navigation.openSearchResult(hit, from: search.returnState(selecting: hit.id))
    }

    private func close() {
        navigation.closePalette()
    }

    private static let topOffset: CGFloat = 72

    static func isLink(_ hit: SearchHit) -> Bool {
        guard hit.kind == .material, let resource = hit.resource else { return false }
        return FileOpen.Classification(resource).isSearchLink(fileExtension: hit.fileExtension)
    }

    private func courseTitle(_ id: Int?) -> String? {
        guard let id else { return nil }
        return model.courses.first { $0.courseId == id }?.shortTitle
    }

    static func symbol(for kind: SearchKind) -> String {
        switch kind {
        case .course: Symbol.course
        case .plan: Symbol.plan
        case .material: Symbol.material
        case .task: Symbol.task
        case .message: Symbol.message
        case .event: Symbol.lecture
        case .announcement: Symbol.update
        }
    }
}

private struct HitRow: View {
    let hit: SearchHit
    let subtitle: String?
    var showsCourseDot = true

    /// Folders, links (no file behind them) and files each get their own icon, as in Files.
    private var symbol: String {
        if hit.document != nil { return Symbol.file(extension: hit.fileExtension ?? "") }
        guard hit.kind == .material, let resource = hit.resource else { return CommandPalette.symbol(for: hit.kind) }
        if resource.isFolder { return Symbol.folder }
        if CommandPalette.isLink(hit) { return Symbol.link }
        let ext = hit.fileExtension ?? (hit.title as NSString).pathExtension
        return Symbol.file(extension: ext)
    }

    private func highlightedExcerpt(_ excerpt: String) -> Text {
        guard let match = hit.matchedText, let range = excerpt.range(of: match) else { return Text(verbatim: excerpt) }
        var attributed = AttributedString(excerpt)
        if let span = Range(range, in: attributed) { attributed[span].font = Type.t11.weight(.bold) }
        return Text(attributed)
    }

    var body: some View {
        HStack(spacing: Space.s8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.textMuted)
                .frame(width: Size.icon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(hit.title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                if let subtitle {
                    HStack(spacing: Space.s4) {
                        if showsCourseDot, let course = hit.courseId {
                            Circle()
                                .fill(Color.course(course))
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                        }
                        Text(subtitle)
                            .font(Type.t11)
                            .foregroundStyle(Color.textMuted)
                            .lineLimit(1)
                    }
                }
                if let excerpt = hit.excerpt {
                    highlightedExcerpt(excerpt)
                        .font(Type.t11)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Space.s8)
            // Only when the icon is the generic one and so doesn't show the type.
            if let type = hit.fileExtension, symbol == Symbol.material {
                Text(type.uppercased())
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
            }
        }
        .accessibilityElement(children: .combine)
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
