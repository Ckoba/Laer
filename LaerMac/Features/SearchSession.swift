import Foundation
import LaerCore
import Observation

/// One palette's search: the query and filters, the local and online results for it, and how they
/// are shown, as titled sections of rows with their second lines, a page at a time.
///
/// The palette draws what this returns and keeps only focus and the selected row. Back from a
/// result rebuilds a session from `returnState(selecting:)`, so the same results come back.
@MainActor
@Observable
final class SearchSession {
    /// Everywhere, or one course shown as a token in the field.
    enum Scope: Hashable {
        case everywhere
        case course(Int)
    }

    /// What the results are for: the trimmed text and the filters.
    struct Query: Equatable {
        var text: String
        var scope: SearchScope
        var kind: SearchKind?
        var fileType: String?

        var isEmpty: Bool { text.isEmpty && fileType == nil }
    }

    /// What a local search depends on; a change to any of it runs the search again.
    struct LocalRequest: Equatable {
        var query: Query
        var limit: Int
        var revision: Int
    }

    /// What an online search depends on.
    struct OnlineRequest: Equatable {
        var query: Query
        var enabled: Bool
        var courses: [Int]
    }

    /// One titled group of rows. Under a tab there is one untitled group.
    struct Section: Identifiable {
        var id: String
        var title: String?
        var rows: [Row]
        /// The tab with every match of this kind, when the section shows only the first few.
        var more: SearchKind?
    }

    /// One result as the palette shows it.
    struct Row: Identifiable {
        var hit: SearchHit
        /// A second line that adds to the title, or nothing.
        var subtitle: String?
        /// Set on the first row of a document with more matching pages folded under it, in an untitled group.
        var document: DocumentMatches?

        var id: String { hit.id }
    }

    struct DocumentMatches: Equatable {
        var key: String
        var count: Int
        var isExpanded: Bool
    }

    /// What follows the last row under a tab.
    enum Paging: Equatable {
        case complete
        case more
        /// The cap is reached; narrowing the search is the only way to see other matches.
        case capped
    }

    /// Local results for a query arrived and are shown.
    struct Arrival: Equatable {
        /// The results belong to a different query than those shown before.
        var isNewQuery: Bool
        var firstID: String?
    }

    static let fileTypes = ["pdf", "txt", "png", "jpg", "jpeg", "pptx", "docx", "xlsx"]
    /// The order of the sections under All, after the best match.
    static let sectionOrder: [SearchKind] = [.material, .plan, .task, .announcement, .message, .event, .course]
    /// Rows per section under All; the rest are one tab away.
    static let sectionLimit = 4
    static let pageSize = 60
    static let maxResults = 500

    /// The kind tabs under the field, in order; `nil` is All. Courses and calendar entries appear under All only.
    static var tabs: [SearchKind?] {
        var kinds: [SearchKind?] = [nil, .material, .plan, .task]
        if ParityGate.messages { kinds.append(.message) }
        kinds.append(.announcement)
        return kinds
    }

    private struct Input {
        var text = ""
        var scope = Scope.everywhere
        var kind: SearchKind?
        var fileType: String?
    }

    private var input = Input()
    private(set) var localHits: [SearchHit] = []
    private(set) var onlineHits: [SearchHit] = []
    private(set) var onlineSummary: OnlineSearchSummary?
    private(set) var searchingOnline = false
    /// Nil until the saved listings were read.
    private(set) var unsearched: UnsearchedFiles?
    private var onlineOverride: Bool?
    private(set) var hasSearched = false
    private(set) var visibleCount = pageSize
    private(set) var expandedDocuments: Set<String> = []
    /// Return pressed before the current query's results arrived opens the first of them.
    /// Any change of query drops it, so a stale Return never opens a later query's hit.
    var opensWhenCurrent = false
    /// The query the shown local results belong to.
    private var localQuery: Query?
    /// How many results the shown local lookup asked for, so Show more is not mistaken for an index write.
    private var localLimit = 0
    /// Back restored online results; the first online run keeps them instead of asking again.
    private var keepsRestoredOnline = false
    /// Restored from history, so opening inside a course keeps the scope it was left with.
    let isRestored: Bool

    /// How long a search waits before it runs; specs shorten these, the app never does.
    struct Pauses {
        /// Before a changed query reads the local index.
        var newQuery: Duration = .milliseconds(60)
        /// Before the same query re-runs after an index write, so the list doesn't shuffle as it fills.
        var sameQuery: Duration = .milliseconds(1_000)
        /// Before an online search starts.
        var online: Duration = .milliseconds(400)
        /// Before the files not searched inside are counted again after an index write.
        var recount: Duration = .milliseconds(1_000)
    }

    private let pauses: Pauses

    init(restoring state: SearchReturnState? = nil, pauses: Pauses = Pauses()) {
        self.pauses = pauses
        isRestored = state != nil
        guard let state else { return }
        input = Input(text: state.text, scope: state.scope, kind: state.kind, fileType: state.fileType)
        visibleCount = state.visibleCount
        localHits = state.localHits
        onlineHits = state.onlineHits
        onlineSummary = state.onlineSummary
        onlineOverride = state.onlineOverride
        expandedDocuments = state.expandedDocuments
        if state.selectedID != nil || !state.localHits.isEmpty || !state.onlineHits.isEmpty {
            localQuery = query
            localLimit = state.visibleCount
        }
        hasSearched = true
        // Without a summary the search was left before every course had answered, so it runs again.
        keepsRestoredOnline = state.onlineSummary != nil
    }

    // MARK: Query

    var text: String {
        get { input.text }
        set { change { $0.text = newValue } }
    }

    var scope: Scope {
        get { input.scope }
        set { change { $0.scope = newValue } }
    }

    var kind: SearchKind? {
        get { input.kind }
        set { change { $0.kind = newValue } }
    }

    /// Only under Files.
    var fileType: String? {
        get { input.fileType }
        set { change { $0.fileType = newValue } }
    }

    var scopedCourse: Int? {
        if case .course(let id) = input.scope { return id }
        return nil
    }

    var query: Query {
        let scope: SearchScope = switch input.scope {
        case .everywhere: .everywhere
        case .course(let id): .course(id)
        }
        return Query(text: input.text.trimmingCharacters(in: .whitespacesAndNewlines), scope: scope,
                     kind: input.kind, fileType: input.fileType)
    }

    /// The shown local results are for the current query.
    var isCurrent: Bool { localQuery == query }

    /// A new query starts at the first page with documents folded. Local results stay until the
    /// next local lookup finishes.
    private func change(_ edit: (inout Input) -> Void) {
        let before = query
        edit(&input)
        if input.kind != .material { input.fileType = nil }
        guard query != before else { return }
        opensWhenCurrent = false
        keepsRestoredOnline = false
        visibleCount = Self.pageSize
        expandedDocuments = []
        onlineHits = []
        onlineSummary = nil
        if query.isEmpty {
            localHits = []
            hasSearched = false
        }
    }

    // MARK: Results

    /// Local and online results in rank order, each object once.
    var allHits: [SearchHit] { SearchHit.unique(localHits + onlineHits) }

    /// Under All: the best match, then a few rows of each kind. Under a tab: every row.
    func sections(courses: [Course], forNewPalette: Bool = false) -> [Section] {
        let matches = allHits
        // A newly selected scope applies immediately, while the local index catches up.
        let scoped = if forNewPalette, let course = scopedCourse {
            matches.filter { $0.courseId == course }
        } else {
            matches
        }
        let key = Self.resultKey(in: scoped)
        let page = page(scoped, key: key)
        let visible = shownHits(page, key: key)
        func row(_ hit: SearchHit, document: DocumentMatches? = nil) -> Row {
            Row(hit: hit, subtitle: subtitle(for: hit, courses: courses, includesDocumentPosition: !forNewPalette,
                                             includesDeadline: !forNewPalette),
                document: document)
        }
        func singleSection() -> [Section] {
            let documents = Dictionary(grouping: page, by: key)
            let rows = visible.map { hit in
                let result = key(hit)
                guard let matches = documents[result], matches.count > 1, matches[0].id == hit.id else { return row(hit) }
                return row(hit, document: DocumentMatches(
                    key: result, count: matches.count { $0.document != nil }, isExpanded: expandedDocuments.contains(result)))
            }
            return [Section(id: "all", title: nil, rows: rows, more: nil)]
        }
        guard input.kind == nil, let best = visible.first else { return singleSection() }
        let grouped = Dictionary(grouping: visible, by: \.kind)
        let present = Self.sectionOrder.filter { grouped[$0] != nil }
        guard present.count > 1 else { return singleSection() }
        var result = [Section(id: "best", title: "Best match", rows: [row(best)], more: nil)]
        for item in present {
            let hits = grouped[item, default: []].filter { $0.id != best.id }
            guard !hits.isEmpty else { continue }
            let hasTab = Self.tabs.contains(item)
            let shown = hasTab ? Array(hits.prefix(Self.sectionLimit)) : hits
            result.append(Section(id: item.rawValue, title: Self.title(for: item), rows: shown.map { row($0) },
                                  more: hasTab && hits.count > shown.count ? item : nil))
        }
        return result
    }

    /// Under a tab, whether more results follow the shown page.
    var paging: Paging {
        guard input.kind != nil, Self.resultCount(allHits) > visibleCount else { return .complete }
        return visibleCount < Self.maxResults ? .more : .capped
    }

    func showMore() {
        visibleCount = min(visibleCount + Self.pageSize, Self.maxResults)
    }

    func toggleDocument(_ key: String) {
        if expandedDocuments.contains(key) { expandedDocuments.remove(key) } else { expandedDocuments.insert(key) }
    }

    /// Every matching page of one document counts as one result, and so does the saved file itself when its
    /// name matched too.
    private static func resultKey(in matches: [SearchHit]) -> (SearchHit) -> String {
        let documents = Set(matches.compactMap(\.document?.resourceKey))
        return { hit in
            if let key = hit.document?.resourceKey { return key }
            guard let key = hit.resource?.id, documents.contains(key) else { return hit.id }
            return key
        }
    }

    private static func resultCount(_ matches: [SearchHit]) -> Int { Set(matches.map(resultKey(in: matches))).count }

    private func page(_ matches: [SearchHit], key: (SearchHit) -> String) -> [SearchHit] {
        var keys = Set<String>()
        return matches.filter { hit in
            let result = key(hit)
            // Under a page of its own text, the plain file row adds nothing.
            if keys.contains(result) { return hit.document != nil }
            guard keys.count < visibleCount else { return false }
            keys.insert(result)
            return true
        }
    }

    private func shownHits(_ page: [SearchHit], key: (SearchHit) -> String) -> [SearchHit] {
        var seen = Set<String>()
        return page.filter { hit in
            let result = key(hit)
            return seen.insert(result).inserted || expandedDocuments.contains(result)
        }
    }

    // MARK: Second lines

    /// A second line that adds to the title, or nothing.
    func subtitle(for hit: SearchHit, courses: [Course], includesDocumentPosition: Bool = true,
                  includesDeadline: Bool = true) -> String? {
        let courseTitle = hit.courseId.flatMap { id in courses.first { $0.courseId == id }?.shortTitle }
        var parts: [String] = []
        // With a course token in the field every result is in that course; it is not repeated.
        let course = scopedCourse == nil ? courseTitle : nil
        let detail = trimmedDetail(hit, course: courseTitle)
        switch hit.kind {
        case .event:
            if let date = hit.date { parts.append(StudyDates.relative(date)) }
            // The course dot and title row already name the course; only add detail that says more.
            if let detail, !Self.sameText(detail, courseTitle), !Self.sameText(detail, hit.title) {
                parts.append(detail)
            }
        case .task:
            // The detail is the course's full title with term and code; the short one names it everywhere else.
            if let name = courseTitle == nil ? detail : course, !name.isEmpty { parts.append(name) }
            // The new palette's trailing column already holds the deadline.
            if includesDeadline, let date = hit.date { parts.append(StudyDates.relative(date)) }
        case .material:
            if includesDocumentPosition, let position = hit.document {
                if let page = position.page { parts.append("Page \(page + 1)") }
                parts.append("Saved copy")
                if position.recognizedText == true { parts.append("OCR · may contain errors") }
            }
            let path = materialPath(hit, in: courses.first { $0.courseId == hit.courseId })
            if !path.isEmpty { parts.append(path) }
        case .announcement:
            // Who, where and when; the text itself is already the title.
            if let author = hit.author, !author.isEmpty { parts.append(author) }
            if let course { parts.append(course) }
            if let date = hit.date { parts.append(StudyDates.relative(date)) }
        default:
            if let detail = detail ?? course, !detail.isEmpty { parts.append(detail) }
        }
        let line = parts.joined(separator: " · ")
        return line.isEmpty || Self.sameText(line, hit.title) ? nil : line
    }

    /// The folders a file sits in, the course named once at the start (not at all while the search is limited to
    /// it). The site begins the path with the course's full title, whose term follows a comma, so that title is
    /// taken off whole before the rest is split into folders.
    private func materialPath(_ hit: SearchHit, in course: Course?) -> String {
        // The site's paths and course titles differ in spacing, and a path may open with a separator.
        func evenly(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        var rest = evenly(hit.detail ?? "").drop { " /›".contains($0) }
        let names = [course?.title, course?.displayTitle, course?.shortTitle].compactMap { $0.map(evenly) }
            .filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        for name in names {
            guard let found = rest.range(of: name, options: [.anchored, .caseInsensitive, .diacriticInsensitive]),
                  rest[found.upperBound...].first.map({ " /,›".contains($0) }) ?? true else { continue }
            rest = rest[found.upperBound...].drop { " /,›·-–".contains($0) }
            break
        }
        let folders = String(rest).replacingOccurrences(of: " / ", with: " › ").replacingOccurrences(of: ", ", with: " › ")
            .split(separator: "›").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " /")) }
            .filter { !$0.isEmpty }
        let short = scopedCourse == nil ? course?.shortTitle : nil
        return ([short].compactMap { $0?.nonEmpty } + folders).joined(separator: " › ")
    }

    /// The hit's detail without a leading name of the course the search is limited to.
    private func trimmedDetail(_ hit: SearchHit, course: String?) -> String? {
        guard let detail = hit.detail, !detail.isEmpty else { return nil }
        guard scopedCourse != nil, let course, !course.isEmpty,
              let match = detail.range(of: course, options: [.anchored, .caseInsensitive, .diacriticInsensitive])
        else { return detail }
        let suffix = detail[match.upperBound...]
        let separators = " ›/,·-–"
        guard suffix.first.map({ separators.contains($0) }) ?? true else { return detail }
        let rest = suffix.drop(while: { separators.contains($0) })
        return rest.isEmpty ? nil : String(rest)
    }

    private static func sameText(_ a: String, _ b: String?) -> Bool {
        guard let b else { return false }
        return a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    static func title(for kind: SearchKind) -> String {
        switch kind {
        case .course: "Courses"
        case .plan: "Plans"
        case .material: "Files"
        case .task: "Assignments"
        case .message: "Messages"
        case .event: "Calendar"
        case .announcement: "Updates"
        }
    }

    // MARK: Status

    func isSearching(_ model: AppModel) -> Bool { searchingOnline || model.isIndexing || model.searchOCRIsRunning }

    /// Work is still running for a typed query.
    func isBusy(_ model: AppModel) -> Bool { !query.text.isEmpty && isSearching(model) }

    /// A file type alone is still being looked up, with nothing to show yet.
    func showsSearchingSpinner(_ model: AppModel) -> Bool {
        query.text.isEmpty && query.fileType != nil && !model.searchIndexFailed && isSearching(model)
    }

    /// What the list says when it has no rows. The new interface names the query, as every other search there
    /// does ("No results for “x”"; lead, 10 Dec 2026); the classic palette keeps its own words.
    func emptyText(_ model: AppModel, quotingQuery: Bool = false) -> String {
        if query.isEmpty { return "Type to search" }
        if model.searchIndexFailed { return "Local search is unavailable" }
        if isSearching(model) || !hasSearched { return "" }
        let partial = onlineSummary?.error != nil || model.searchCoverageIncomplete
        guard quotingQuery else { return partial ? "No matches in the sources searched" : "Nothing matches" }
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A file type alone has no text to quote.
        if text.isEmpty { return partial ? "No results in the sources searched" : "No results" }
        return partial ? String(localized: "No results for “\(text)” in the sources searched")
            : String(localized: "No results for “\(text)”")
    }

    /// Only what changes how far to trust the list: a broken index, work still running, or partial coverage.
    func statusLines(_ model: AppModel, recognizesScans: Bool) -> [String] {
        guard !query.isEmpty || model.searchIndexFailed else { return [] }
        if model.searchIndexFailed { return ["The local index could not be read. Rebuild it in Settings."] }
        var lines: [String] = []
        if recognizesScans && model.searchOCRPowerPaused {
            lines.append("Text recognition paused in Low Power Mode")
        } else if model.isIndexing || model.searchOCRIsRunning {
            lines.append("Indexing in progress, more results may appear")
        } else if model.searchCoverageIncomplete {
            lines.append("Some courses aren't fully indexed yet")
        }
        // The spinner already says a search is running; the line reports only how it ended.
        if !searchingOnline, let summary = onlineSummary {
            if let error = summary.error {
                lines.append("itslearning: \(error)")
            } else if summary.incomplete {
                lines.append("itslearning searched \(summary.searched) of \(summary.total) courses")
            }
        }
        return lines
    }

    /// What the count of files not searched inside depends on. Typing is no part of it. Saving or removing a file
    /// changes the index, and so the revision.
    struct UnsearchedRequest: Equatable {
        var revision: Int
        var recognizesScans: Bool
        var courses: [Int]
        var active: [Int]
    }

    func unsearchedRequest(_ model: AppModel, recognizesScans: Bool) -> UnsearchedRequest {
        UnsearchedRequest(revision: model.searchRevision, recognizesScans: recognizesScans,
                          courses: model.courses.map(\.courseId), active: model.activeCourses.map(\.courseId))
    }

    func countUnsearched(_ model: AppModel, recognizesScans: Bool) async {
        // Files arriving one after another are counted once they pause.
        if unsearched != nil { try? await Task.sleep(for: pauses.recount) }
        guard !Task.isCancelled else { return }
        let files = await model.unsearchedFiles(recognizesScans: recognizesScans)
        guard !Task.isCancelled, let files else { return }
        if unsearched != files { unsearched = files }
    }

    /// How many files in the scope a typed query was not looked for inside. Only a search that shows files says so.
    func unsearchedCount(_ model: AppModel) -> Int {
        guard !query.text.isEmpty, query.kind == nil || query.kind == .material, !model.searchIndexFailed else { return 0 }
        return unsearched?.count(in: query.scope) ?? 0
    }

    /// The courses in the scope with such files, for choosing which one to save.
    func unsearchedCourses(_ model: AppModel) -> [(course: Course, count: Int)] {
        onlineCourses(model).compactMap { course in
            let count = unsearched?.count(in: .course(course.courseId)) ?? 0
            return count > 0 ? (course, count) : nil
        }
    }

    // MARK: Searching

    func localRequest(revision: Int) -> LocalRequest {
        LocalRequest(query: query, limit: visibleCount, revision: revision)
    }

    /// The courses itslearning is asked to search for the current scope.
    func onlineCourses(_ model: AppModel) -> [Course] {
        switch query.scope {
        case .everywhere: model.activeCourses + model.archivedCourses
        case .activeCourses: model.activeCourses
        case .course(let id): model.courses.filter { $0.courseId == id }
        }
    }

    func onlineRequest(_ model: AppModel, enabled: Bool) -> OnlineRequest {
        OnlineRequest(query: query, enabled: enabled, courses: onlineCourses(model).map(\.courseId))
    }

    /// Searches the local index after a short pause. Returns what arrived, or nil when the query
    /// changed or the search was cancelled first.
    func runLocal(_ model: AppModel) async -> Arrival? {
        let current = query
        guard !current.isEmpty else { return nil }
        let limit = visibleCount
        // Show more asks the same query for a longer page: a click, so it runs at once.
        if current != localQuery {
            try? await Task.sleep(for: pauses.newQuery)
        } else if limit <= localLimit {
            // A background index write re-runs the same query; wait longer so the list doesn't shuffle as it fills.
            try? await Task.sleep(for: pauses.sameQuery)
        }
        guard !Task.isCancelled else { return nil }
        let kinds: Set<SearchKind> = current.kind.map { [$0] } ?? []
        let found = await model.search(current.text, scope: current.scope, kinds: kinds,
                                       fileExtension: current.fileType, limit: limit + 1)
        guard !Task.isCancelled, current == query else { return nil }
        let arrival = Arrival(isNewQuery: localQuery != current, firstID: found.first?.id)
        localHits = found
        localQuery = current
        localLimit = limit
        hasSearched = true
        return arrival
    }

    func offersTryOnline(_ model: AppModel, enabled: Bool) -> Bool {
        !enabled && isCurrent && hasSearched && localHits.isEmpty && !isSearching(model)
            && model.searchIndex != nil && !model.searchIndexFailed
            && canSearchOnline && !onlineCourses(model).isEmpty
    }

    func onlineEnabled(default preference: Bool) -> Bool { onlineOverride ?? preference }

    func setOnlineEnabled(_ enabled: Bool) {
        onlineOverride = enabled
        keepsRestoredOnline = false
        if !enabled { clearOnlineResults() }
    }

    private var canSearchOnline: Bool {
        query.text.count >= 3 && (query.kind == nil || query.kind == .material)
    }

    private func clearOnlineResults() {
        onlineHits = []
        onlineSummary = nil
        searchingOnline = false
    }

    /// Searches itslearning when online search is on, merging each course's answer as it arrives.
    func runOnline(_ model: AppModel, enabled: Bool) async {
        if keepsRestoredOnline { keepsRestoredOnline = false; return }
        let current = query
        let targets = onlineCourses(model)
        guard enabled, canSearchOnline, !targets.isEmpty else {
            clearOnlineResults()
            return
        }
        searchingOnline = true
        try? await Task.sleep(for: pauses.online)
        guard !Task.isCancelled, current == query else { return }
        // A rerun of the same query replaces its online rows with the first fresh batch.
        var replaced = false
        let summary = await model.onlineSearch(current.text, courses: targets, fileExtension: current.fileType) { newHits in
            guard !Task.isCancelled, onlineOverride != false, current == query else { return }
            onlineHits = replaced ? SearchHit.unique(onlineHits + newHits) : newHits
            replaced = true
        }
        guard !Task.isCancelled, onlineOverride != false, current == query else { return }
        if !replaced { onlineHits = [] }
        onlineSummary = summary
        searchingOnline = false
    }

    // MARK: History

    /// The session as it is now with `id` selected, for Back to put back.
    func returnState(selecting id: String?) -> SearchReturnState {
        SearchReturnState(
            text: input.text, scope: input.scope, kind: input.kind, fileType: input.fileType, selectedID: id,
            visibleCount: visibleCount, localHits: localHits, onlineHits: onlineHits, onlineSummary: onlineSummary,
            expandedDocuments: expandedDocuments, onlineOverride: onlineOverride
        )
    }
}
