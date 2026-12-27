import AppKit
import LaerCore
import Observation
import Quartz
import SwiftUI
import WebKit

/// The palette as it was when a result opened, so Back shows the same query, filters, results and row.
struct SearchReturnState {
    var text: String
    var scope: SearchSession.Scope
    var kind: SearchKind?
    var fileType: String?
    var selectedID: String?
    var visibleCount: Int
    var localHits: [SearchHit]
    var onlineHits: [SearchHit]
    var onlineSummary: OnlineSearchSummary?
    var expandedDocuments: Set<String>
    var onlineOverride: Bool? = nil

    mutating func forgetRecognizedText() {
        if localHits.contains(where: { $0.id == selectedID && $0.document?.recognizedText == true }) {
            selectedID = nil
        }
        localHits.removeAll { $0.document?.recognizedText == true }
    }
}

/// Where someone is inside a course's Materials: the folders they opened and the page they read.
struct FolderPlace: Equatable {
    var path: [Resource] = []
    var reading: Resource?
    /// New each time a folder is opened from elsewhere, so Resources brings it into view once for that.
    var opening: UUID?

    /// The folder itself, whichever time it was opened.
    var folder: Self { Self(path: path, reading: reading) }
}

/// What Back and Forward compare and put back. Changing any of it, other than a file's bytes
/// arriving, is a move worth remembering.
private struct Place: Equatable {
    var selection: AppModel.Selection?
    var courseTabs: [Int: CourseTab]
    var folders: [Int: FolderPlace]
    var openTask: StudyTask?
    var thread: Int?
    var searchTarget: SearchHit?
    var plan: PlanDestination?
    var file: ViewerItem?

    /// The screen without what was opened inside it.
    var screen: AppModel.Selection? { selection ?? .home }

    var tab: CourseTab? {
        if case .course(let id) = selection { return courseTabs[id] ?? .plans }
        return nil
    }

    static func == (a: Place, b: Place) -> Bool {
        a.selection == b.selection && a.courseTabs == b.courseTabs
            && a.folders.mapValues(\.folder) == b.folders.mapValues(\.folder)
            && a.openTask == b.openTask && a.thread == b.thread
            && a.searchTarget?.id == b.searchTarget?.id && a.plan == b.plan
            // A file is the same place while its bytes arrive; only another file or page is a move.
            && a.file?.id == b.file?.id && a.file?.startPage == b.file?.startPage
    }
}

private struct PlanDestination: Equatable {
    let courseId: Int
    let planId: Int
}

/// Where a course's Plans list is scrolled: a plan on screen and how far its start sits below the list's top edge.
struct PlansPlace: Equatable {
    var planID: Int
    var top: CGFloat
}

/// How Home stands: how far it is scrolled, and whether every earlier exam shows.
struct NewHomePlace: Equatable {
    var scrolled: CGFloat = 0
    var showsAllSets = false
}

/// One step of history: the place, plus what is put back with it but never counts as a move.
private struct HistoryEntry {
    var place: Place
    var expandedCourses: Set<Int>
    /// Where Plans was scrolled when it was left.
    var plans: PlansPlace?
    /// How Home was left.
    var home: NewHomePlace?
    /// Set when a search result was opened from here; going back reopens the palette as it was.
    var search: SearchReturnState?
}

enum HistoryMove {
    case back, forward
}

/// Live progress of a two-finger trackpad history swipe, for the edge chevron indicator.
struct SwipeFeedback: Equatable {
    var direction: HistoryMove
    /// 0 at rest, 1 at full commit.
    var progress: CGFloat
}

/// Window-level view state that several screens share: the open course tab per course, what is
/// open inside a screen, which sidebar rows are expanded, the command palette, and Back and Forward.
///
/// Moves record history here. Changes that finish a move already underway, such as a search
/// result's file arriving, fold into that entry.
@MainActor
@Observable
final class Navigation {
    private(set) var selection: AppModel.Selection? = .home {
        // Another screen shows, so the reader stops filling the window.
        didSet { if selection != oldValue { model?.setReaderFocused(false) } }
    }
    private var courseTabs: [Int: CourseTab] = [:]
    var expandedCourses: Set<Int> = []
    private var folders: [Int: FolderPlace] = [:]
    /// The folders left open in each course's Resources, by the folder's id, until Laer quits or the account changes.
    /// Opening one is no step in the history.
    var openResourceFolders: [Int: Set<String>] = [:]
    /// The last `FolderPlace.opening` each course's Resources has shown, so coming back leaves a folder closed since closed.
    @ObservationIgnored var shownFolderOpenings: [Int: UUID] = [:]
    /// The assignment or page open in Assignments or Course Updates.
    private(set) var openTask: StudyTask?
    private(set) var selectedThread: Int?
    /// The classic window's reply text.
    var replyDrafts: [Int: String] = [:]
    /// The classic window's new message, kept as its replies are until it is sent or closed.
    private(set) var classicNewMessage = NewMessageDraft()
    private(set) var redesignedReplyDrafts: [Int: String] = [:]
    private(set) var replyDraftSaveFailed = false
    @ObservationIgnored private var replyDraftsURL: URL?
    @ObservationIgnored private var assignmentDrafts: [Int: AssignmentDraft] = [:]
    /// Each conversation's reply files and send, kept for the session (never on disk) so a send in
    /// flight, its failure and the attached files outlive the open conversation view.
    @ObservationIgnored private var replyComposes: [Int: NewMessagesCompose] = [:]

    func replyCompose(for threadId: Int) -> NewMessagesCompose {
        if let compose = replyComposes[threadId] { return compose }
        let compose = NewMessagesCompose()
        compose.replyText = redesignedReplyDrafts[threadId] ?? ""
        replyComposes[threadId] = compose
        return compose
    }

    /// The classic window's reply files and sends, which last as long as its reply text.
    @ObservationIgnored private var classicReplyComposes: [Int: NewMessagesCompose] = [:]

    func classicReplyCompose(for threadId: Int) -> NewMessagesCompose {
        if let compose = classicReplyComposes[threadId] { return compose }
        let compose = NewMessagesCompose()
        classicReplyComposes[threadId] = compose
        return compose
    }

    /// The new message being written, kept wherever the person goes meanwhile, as a reply is. Only sending it or
    /// discarding it empties it. Its people and text are saved with the reply drafts; its files last the session.
    private(set) var newMessage = NewMessageDraft()
    @ObservationIgnored private var savedNewMessage: NewMessageDraft.Saved?
    private var newMessageURL: URL? {
        replyDraftsURL?.deletingLastPathComponent().appending(path: "new-message.json")
    }
    /// Messages shows the new message in the conversation's place.
    private(set) var isWritingNewMessage = false
    /// Goes up each time a new message is asked for, also while one is open.
    private(set) var newMessageRequests = 0
    private(set) var newMessageSaveFailed = false

    func writeNewMessage() {
        newMessageRequests += 1
        selectThread(nil)
        isWritingNewMessage = true
    }

    /// Leaves the new message as it is: with something in it, it waits in the list.
    func closeNewMessage() { isWritingNewMessage = false }

    /// How a draft file is written; a spec swaps it to count writes.
    @ObservationIgnored var replyDraftWriter: (Data, URL) throws -> Void = { data, url in
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
    @ObservationIgnored var replyDraftSaveDelay: Duration = .seconds(1)
    @ObservationIgnored private var replyDraftSaveTask: Task<Void, Never>?
    @ObservationIgnored private var replyDraftsDirty = false

    func restoreRedesignedReplyDrafts(from url: URL?) {
        replyDraftSaveTask?.cancel()
        replyDraftsDirty = false
        if url != replyDraftsURL {
            replyDraftsURL = url
            savedNewMessage = newMessageURL.flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode(NewMessageDraft.Saved.self, from: $0) }
            newMessage = NewMessageDraft(savedNewMessage, file: newMessageURL)
            newMessageSaveFailed = false
        }
        let data = url.flatMap { try? Data(contentsOf: $0) }
        redesignedReplyDrafts = data.flatMap { try? JSONDecoder().decode([Int: String].self, from: $0) } ?? [:]
        for (id, compose) in replyComposes { compose.replyText = redesignedReplyDrafts[id] ?? "" }
        replyDraftSaveFailed = false
    }

    /// Records the live text on the conversation's own compose. The shared drafts dictionary, which the
    /// thread list reads, changes only when a draft appears or disappears; the file is written after a
    /// short idle, when the conversation changes and when the app resigns active.
    func setRedesignedReplyDraft(_ text: String, threadId: Int) {
        let compose = replyCompose(for: threadId)
        let hadDraft = redesignedReplyDrafts[threadId] != nil
        if compose.replyText == text, hadDraft == !text.isEmpty, !replyDraftSaveFailed { return }
        compose.replyText = text
        replyDraftsDirty = true
        if text.isEmpty {
            redesignedReplyDrafts[threadId] = nil
            flushReplyDrafts()
            return
        }
        if !hadDraft { redesignedReplyDrafts[threadId] = text }
        flushReplyDraftsSoon()
    }

    /// Writes the live drafts after a pause in typing.
    func flushReplyDraftsSoon() {
        replyDraftSaveTask?.cancel()
        let delay = replyDraftSaveDelay
        replyDraftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushReplyDrafts()
        }
    }

    /// Writes the live drafts now, if anything changed since the last write.
    func flushReplyDrafts() {
        replyDraftSaveTask?.cancel()
        replyDraftSaveTask = nil
        saveNewMessage()
        guard replyDraftsDirty || replyDraftSaveFailed else { return }
        replyDraftsDirty = false
        var current: [Int: String] = [:]
        for id in redesignedReplyDrafts.keys {
            let text = replyComposes[id]?.replyText ?? redesignedReplyDrafts[id] ?? ""
            if !text.isEmpty { current[id] = text }
        }
        if current != redesignedReplyDrafts { redesignedReplyDrafts = current }
        guard let url = replyDraftsURL else { return }
        do {
            try replyDraftWriter(JSONEncoder().encode(current), url)
            replyDraftSaveFailed = false
        } catch {
            replyDraftSaveFailed = true
        }
    }

    /// The site has the message, so no copy of it is kept as unsent: not the one still showing, not one its account
    /// left when it signed out meanwhile, and not that copy restored since. A newer message is not touched.
    func forgetSentMessage(_ sent: NewMessageDraft.Saved, keptAt file: URL?) {
        if file == newMessageURL {
            if newMessage.saved == sent { newMessage.reset() }
            flushReplyDrafts()
        } else if let file, let data = try? Data(contentsOf: file),
                  (try? JSONDecoder().decode(NewMessageDraft.Saved.self, from: data)) == sent {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func saveNewMessage() {
        let current = newMessage.saved
        guard current != savedNewMessage, let url = newMessageURL else { return }
        do {
            if let current {
                try replyDraftWriter(JSONEncoder().encode(current), url)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            savedNewMessage = current
            newMessageSaveFailed = false
        } catch {
            newMessageSaveFailed = true
        }
    }

    func assignmentDraft(for elementId: Int) -> AssignmentDraft {
        if let draft = assignmentDrafts[elementId] { return draft }
        let draft = AssignmentDraft()
        assignmentDrafts[elementId] = draft
        return draft
    }

    func discardAssignmentDraft(for elementId: Int) {
        assignmentDrafts[elementId] = nil
    }

    var isSubmittingOpenAssignment: Bool {
        guard let task = openTask, task.opensAssignment, let elementId = task.elementId else { return false }
        return assignmentDrafts[elementId]?.submit.isRunning == true || model?.submittingAssignments.contains(elementId) == true
    }

    var requestsHomeUpdates = false
    var isArchiveOpen = false
    private(set) var isPaletteOpen = false
    /// Counts the times the palette was dismissed without opening a result (see `dismissPalette`).
    private(set) var paletteDismissals = 0
    /// A kind the palette starts filtered to, such as materials from the New tab's Resources. Read once.
    private var paletteKind: SearchKind?
    private(set) var searchTarget: SearchHit?
    private var openedPlan: PlanDestination? {
        didSet { if openedPlan != nil { planOpenCount += 1 } }
    }
    /// Counts each time a plan is opened, so opening the plan already open still reads as a new request.
    private var planOpenCount = 0
    /// New each time a search result opens. Screens that finish opening a result themselves, such
    /// as Assignments, wait for it; history never restores it, so Back never reopens anything.
    private(set) var searchArrival: UUID?
    /// The palette state to show when the palette opens from history. Nil for a fresh search.
    private(set) var paletteRestore: SearchReturnState?
    /// New for each palette history shows, so one already open is rebuilt with the entry's state.
    private(set) var paletteID = UUID()
    /// A compose view on screen holds unsent text or files.
    var hasDraft = false
    /// A move waiting for the person to confirm leaving their draft.
    var pendingMove: HistoryMove?
    /// Active two-finger trackpad swipe progress, nil at rest.
    var swipeFeedback: SwipeFeedback?

    private var history = NavigationHistory<HistoryEntry>(limit: 50)
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var current: HistoryEntry?
    @ObservationIgnored private var settlesUntil = Date.distantPast
    /// A search result's file may take a while to arrive; the first file to open by then is the result's.
    @ObservationIgnored private var resultFileUntil = Date.distantPast
    @ObservationIgnored private var scheduledEventRequest: UUID?
    @ObservationIgnored private var isArrivingFromSearch = false
    /// The Plans list on screen, asked where it is scrolled only as the person leaves it.
    @ObservationIgnored private weak var plansOnScreen: NewCoursePlanPositions?
    @ObservationIgnored private var plansOnScreenCourse: Int?
    /// Where the Plans list Back or Forward is about to build opens. Any other move drops it.
    @ObservationIgnored private var returningPlans: (courseId: Int, place: PlansPlace)?
    /// Where each course's Plans was last left. It counts for that day: the next one opens on its own lecture.
    @ObservationIgnored private var leftPlans: [Int: (place: PlansPlace, at: Date)] = [:]
    /// How Home stands now; Home writes it, and it is read only as the person leaves.
    @ObservationIgnored var homeOnScreen: NewHomePlace?
    /// How the Home that Back or Forward is about to build opens. Any other move drops it.
    @ObservationIgnored private var returningHome: NewHomePlace?

    init(model: AppModel? = nil) {
        self.model = model
        reset()
    }

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    func tab(for courseId: Int) -> CourseTab { courseTabs[courseId] ?? .plans }

    /// The Go menu has a fixed set of shortcuts. Course screens additionally show grades when available.
    /// The course tabs ⌃⌘1, ⌃⌘2… choose, in the order and with the names of the head on screen.
    func menuCourseTabs(redesigned: Bool) -> [(tab: CourseTab, title: String)] {
        let available = availableCourseTabs()
        guard redesigned else { return available.map { ($0, $0.title) } }
        return CourseTab.redesigned.filter(available.contains).map { ($0, $0.redesignedTitle) }
    }

    func availableCourseTabs(for courseId: Int? = nil) -> [CourseTab] {
        let grades = if let courseId, let model {
            GradesAvailability.shared.isAvailable(courseId: courseId, model: model)
        } else {
            false
        }
        return CourseTab.allCases.filter { tab in
            switch tab {
            case .calendar: ParityGate.courseCalendar
            case .participants: ParityGate.participants
            case .grades: ParityGate.grades && grades
            default: true
            }
        }
    }

    func probeCourseTabs(for courseId: Int) async {
        guard let model else { return }
        await GradesAvailability.shared.probe(courseId: courseId, using: model)
    }

    /// Shell destinations keep the file open and remember each course's last tab. A maximised reader
    /// steps back to the split, so the destination shows.
    func show(_ destination: AppModel.Selection, tab: CourseTab? = nil) {
        if case .course(let courseId) = destination, let tab { courseTabs[courseId] = tab }
        model?.setReaderFull(false)
        selection = destination
        record()
    }

    /// A history entry for the opt-in feed can be restored after the setting is turned off.
    func showClassicUpdatesFromFeed() {
        guard selection == .updates else { return }
        settle { selection = .home }
        requestsHomeUpdates = true
    }

    func moveCourse(by offset: Int, redesigned: Bool) {
        guard let model else { return }
        let active = Set(model.activeCourses.map(\.courseId))
        let archived = Set(model.archivedCourses.map(\.courseId))
        let visible = model.activeCourses + model.courses.filter { !active.contains($0.courseId) && !archived.contains($0.courseId) }
        let order = AppModel.Selection.sidebarOrder(courses: visible, redesigned: redesigned)
        let index = selection.flatMap { order.firstIndex(of: $0) } ?? 0
        show(order[min(max(index + offset, 0), order.count - 1)])
    }

    func openFromNewTab(_ destination: AppModel.Selection) {
        guard let model else { return }
        selection = destination
        model.closeNewTab()
        model.viewerIsFull = false
        record()
    }

    func selectCourseTab(_ tab: CourseTab, courseId: Int) {
        courseTabs[courseId] = tab
        record()
    }

    func showCourseTabRoot(_ tab: CourseTab, courseId: Int) {
        if searchTarget?.courseId == courseId { searchTarget = nil }
        if openedPlan?.courseId == courseId { openedPlan = nil }
        if tab == .materials { folders[courseId] = nil }
        record()
    }

    func openedPlanId(in courseId: Int) -> Int? {
        openedPlan.flatMap { $0.courseId == courseId ? $0.planId : nil }
    }

    /// The plan opened in a course, with a count that changes each time it is opened, also for the same plan.
    func planRequest(in courseId: Int) -> PlanRequest? {
        openedPlanId(in: courseId).map { PlanRequest(planId: $0, count: planOpenCount) }
    }

    struct PlanRequest: Equatable {
        let planId: Int
        let count: Int
    }

    /// Drops search results that came from recognized text once that text is removed, so going back to search
    /// can't reopen them.
    func forgetRecognizedText() {
        func purge(_ entry: inout HistoryEntry) {
            entry.search?.forgetRecognizedText()
            if entry.place.searchTarget?.document?.recognizedText == true { entry.place.searchTarget = nil }
        }
        if var entry = current {
            purge(&entry)
            current = entry
        }
        history.update(purge)
        paletteRestore?.forgetRecognizedText()
        if searchTarget?.document?.recognizedText == true { searchTarget = nil }
    }

    func tabBinding(for courseId: Int) -> Binding<CourseTab> {
        Binding(
            get: { [weak self] in self?.tab(for: courseId) ?? .plans },
            set: { [weak self] in self?.selectCourseTab($0, courseId: courseId) }
        )
    }

    func folder(for courseId: Int) -> FolderPlace { folders[courseId] ?? FolderPlace() }

    func showFolderLevel(_ depth: Int, courseId: Int) {
        let path = folder(for: courseId).path
        folders[courseId, default: FolderPlace()].path = Array(path.prefix(depth))
        record()
    }

    func closePage(courseId: Int) {
        folders[courseId, default: FolderPlace()].reading = nil
        record()
    }

    func openThread(_ threadId: Int) {
        selection = .messages
        selectThread(threadId)
    }

    func selectThread(_ threadId: Int?) {
        selectedThread = threadId
        isWritingNewMessage = false
        record()
    }

    func clearSearchTarget() {
        searchTarget = nil
        record()
    }

    private func place(_ model: AppModel) -> Place {
        Place(
            selection: selection, courseTabs: courseTabs, folders: folders.filter { $0.value != FolderPlace() },
            openTask: openTask, thread: selectedThread, searchTarget: searchTarget, plan: openedPlan, file: model.viewerItem
        )
    }

    // MARK: Recording

    /// Nothing from another account stays open or reachable with Back.
    func resetForAccount() {
        // Typed text still belongs to the account it was typed in, so it is saved there first.
        flushReplyDrafts()
        assignmentDrafts = [:]
        replyComposes = [:]
        restoreRedesignedReplyDrafts(from: nil)
        selection = .home
        courseTabs = [:]
        expandedCourses = []
        openResourceFolders = [:]
        shownFolderOpenings = [:]
        resetWindow()
    }

    func resetWindow() {
        folders = [:]
        openTask = nil
        selectedThread = nil
        isWritingNewMessage = false
        replyDrafts = [:]
        classicReplyComposes = [:]
        classicNewMessage = NewMessageDraft()
        searchTarget = nil
        openedPlan = nil
        searchArrival = nil
        scheduledEventRequest = nil
        isArchiveOpen = false
        isPaletteOpen = false
        paletteKind = nil
        hasDraft = false
        reset()
    }

    func viewerDidChange(at now: Date = .now) { record(at: now) }

    /// The tabs brought back at launch belong to the place it starts on.
    func tabsRestored() { settle {} }

    /// A jump inside the open file (a contents row, Go to Page, Find) is a move too: Back returns to the page it left.
    /// Page history holds the open tab's pages, not those of a reading beside it.
    func leavesPage(in controller: PDFController, for next: Int) {
        guard let model, var leaving = current, let file = model.viewerItem, let page = model.viewerPage(for: file),
              model.shownURL(for: file).flatMap(PDFControllers.controller(for:)) === controller, page != next else { return }
        leaving.place = place(model)
        leaving = asLeft(leaving)
        leaving.place.file?.startPage = page
        history.push(leaving)
    }

    private func record(at now: Date = .now) {
        guard let model else { return }
        let place = place(model)
        guard var leaving = current else {
            reset()
            return
        }
        guard place != leaving.place, now >= settlesUntil, !isResultFile(place, after: leaving.place, at: now) else {
            current?.place = place
            return
        }
        leaving = asLeft(leaving)
        returningPlans = nil
        returningHome = nil
        history.push(leaving)
        if place.screen != leaving.place.screen || place.tab != leaving.place.tab {
            leave(leaving.place)
        }
        current = HistoryEntry(place: self.place(model), expandedCourses: expandedCourses)
    }

    /// For changes that finish a move already recorded, such as a search result opening its assignment.
    private func settle(_ change: () -> Void) {
        change()
        if let model { current?.place = place(model) }
    }

    /// Opens a search result as one entry. Back from it reopens the palette in `search`.
    private func arrive(at hit: SearchHit?, from search: SearchReturnState, _ change: () -> Void) {
        if var leaving = current {
            leaving = asLeft(leaving)
            leaving.search = search
            history.push(leaving)
        }
        searchTarget = hit
        openedPlan = nil
        searchArrival = UUID()
        isArrivingFromSearch = true
        resultFileUntil = .distantPast
        change()
        isArrivingFromSearch = false
        if let model { current = HistoryEntry(place: place(model), expandedCourses: expandedCourses) }
        settlesUntil = Date().addingTimeInterval(1.5)
    }

    /// Opens a course on its Plans tab, showing the list rather than a plan opened earlier.
    func openPlans(courseId: Int) {
        visit(.course(courseId), tab: .plans) {}
    }

    /// Opens a course on its Resources tab, at the top.
    func openResources(courseId: Int) {
        visit(.course(courseId), tab: .materials) { folders[courseId] = nil }
    }

    /// Opens one plan on its course's Plans tab.
    func open(_ plan: PlanPreview, courseId: Int) {
        visit(.course(courseId), tab: .plans, planId: plan.planId) {}
    }

    func openCalendarEvent(_ event: CalendarEvent, courseId: Int?) {
        cancelScheduledEventOpening()
        visit(.calendar, target: calendarEventTarget(event, courseId: courseId)) {}
    }

    private func calendarEventTarget(_ event: CalendarEvent, courseId: Int?) -> SearchHit {
        var target = SearchHit(
            id: "event-\(event.eventId)", kind: .event, title: event.title ?? "Event",
            courseId: courseId, date: event.fromDate, destination: .event(event.eventId)
        )
        target.calendarEvent = event
        return target
    }

    @discardableResult
    func selectScheduledEvent(_ event: CalendarEvent, showDetails: () -> Void) -> Task<Void, Never>? {
        cancelScheduledEventOpening()
        guard let model, let courseId = ScheduledEventText(event: event, courses: model.courses).courseId else {
            showDetails()
            return nil
        }
        let request = UUID()
        scheduledEventRequest = request
        let origin = place(model)
        return Task {
            await openScheduledEvent(event, courseId: courseId, request: request, origin: origin)
        }
    }

    /// A calendar control takes precedence over an event whose plan is still loading.
    func cancelScheduledEventOpening() {
        scheduledEventRequest = nil
    }

    /// Opens a matching plan, the course's Plans list when the match is ambiguous, or the calendar event.
    func openScheduledEvent(_ event: CalendarEvent, courseId: Int? = nil, calendar: Calendar? = nil) async {
        guard let model else { return }
        let request = UUID()
        scheduledEventRequest = request
        await openScheduledEvent(event, courseId: courseId, request: request, origin: place(model), calendar: calendar)
    }

    private func openScheduledEvent(
        _ event: CalendarEvent, courseId: Int?, request: UUID, origin: Place, search: SearchReturnState? = nil,
        calendar: Calendar? = nil
    ) async {
        guard let model else { return }
        let course = courseId ?? ScheduledEventText(event: event, courses: model.courses).courseId
        let session = CollectionSession(model)
        func isCurrent() -> Bool {
            !Task.isCancelled && scheduledEventRequest == request && session.isCurrent(model) && place(model) == origin
                && (search == nil || !isPaletteOpen)
        }
        guard isCurrent() else { return }
        var resolution = model.planMatch(for: event, courseId: course, calendar: calendar)
        if let course, case .none = resolution {
            // Returns once the course's plans have settled, even when a course tab or Home's batch owns the read.
            await model.loadPlans(courseId: course)
            resolution = model.planMatch(for: event, courseId: course, calendar: calendar)
        }
        guard isCurrent() else { return }

        let selection: AppModel.Selection
        let tab: CourseTab?
        let hit: SearchHit?
        let planId: Int?
        switch (course, resolution) {
        case (.some(let course), .plan(let plan)):
            selection = .course(course)
            tab = .plans
            hit = nil
            planId = plan.planId
        case (.some(let course), .ambiguous):
            selection = .course(course)
            tab = .plans
            hit = nil
            planId = nil
        default:
            selection = .calendar
            tab = nil
            planId = nil
            hit = calendarEventTarget(event, courseId: course)
        }
        if let search {
            arrive(at: hit, from: search) {
                visit(selection, tab: tab, target: hit, planId: planId) {}
            }
        } else {
            visit(selection, tab: tab, target: hit, planId: planId) {}
        }
    }

    @discardableResult
    func openSearchResult(_ hit: SearchHit, from search: SearchReturnState) -> Task<Void, Never>? {
        guard let model else { return nil }
        closePalette()
        let request = UUID()
        scheduledEventRequest = request
        if let event = calendarEvent(from: hit) {
            let origin = place(model)
            let session = CollectionSession(model)
            return Task {
                var exact = event
                // Older indexes already have the start and title. Use the fuller event when saved.
                if hit.calendarEvent == nil, let date = event.fromDate,
                   let cached = await model.cachedEvents(weekContaining: date).first(where: { $0.eventId == event.eventId }) {
                    exact = cached
                }
                guard session.isCurrent(model), !isPaletteOpen else { return }
                await openScheduledEvent(exact, courseId: hit.courseId, request: request, origin: origin, search: search)
            }
        }
        var opening: Task<Void, Never>?
        arrive(at: hit, from: search) {
            if hit.document != nil {
                resultFileUntil = Date().addingTimeInterval(10)
                model.openSearchDocument(hit)
                return
            }
            switch hit.kind {
            case .material:
                if var resource = hit.resource {
                    resource.url = hit.url ?? resource.url
                    opening = openMaterial(resource, courseId: hit.courseId ?? resource.courseId, appendFolder: false)
                } else if case .folder(let course, let id, let title) = hit.destination {
                    let folder = Resource(elementId: id, elementType: "Folder", title: title, courseId: course)
                    openMaterial(folder, courseId: course, appendFolder: false)
                } else if let course = hit.courseId {
                    selection = .course(course)
                }
            case .course, .plan, .announcement:
                if let course = hit.courseId {
                    if hit.kind == .plan {
                        courseTabs[course] = .plans
                        if case .plan(let planCourse, let planId) = hit.destination {
                            openedPlan = PlanDestination(courseId: planCourse, planId: planId)
                            searchTarget = nil
                        }
                    }
                    if hit.kind == .announcement { courseTabs[course] = .updates }
                    selection = .course(course)
                }
            case .task:
                selection = .upcoming
            case .message:
                if case .thread(let id) = hit.destination {
                    selectedThread = id
                    isWritingNewMessage = false
                }
                selection = .messages
            case .event:
                selection = .calendar
            }
            model.viewerIsFull = false
        }
        return opening
    }

    var selectedCalendarEvent: CalendarEvent? {
        searchTarget.flatMap(calendarEvent(from:))
    }

    private func calendarEvent(from hit: SearchHit) -> CalendarEvent? {
        guard case .event(let id) = hit.destination else { return nil }
        return hit.calendarEvent ?? CalendarEvent(eventId: id, title: hit.title, fromDate: hit.date, courseId: hit.courseId)
    }

    func openNotification(_ notification: ParityNotification) -> URL? {
        // "… added Slides.pptx in …" links to the course alone. Its Updates list only posts, its Resources the file.
        let addedFile = notification.text.map(PlainText.from).map(Self.namesFile) == true
        return openUpdateLinks([notification.url, notification.contentUrl], courseId: nil, tab: addedFile ? .materials : .updates)
    }

    func openUpdate(_ update: CourseUpdate, courseId: Int) {
        _ = openUpdateLinks([update.url, update.contentUrl], courseId: courseId)
    }

    static func namesFile(_ text: String) -> Bool {
        text.range(of: #"\S\.(pdf|pptx?|ppsx?|docx?|xlsx?|csv|zip|png|jpe?g|mp4|mp3|key|pages|numbers|odt|odp|ods|rtf|txt)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func openUpdateLinks(_ links: [String?], courseId: Int?, tab: CourseTab = .updates) -> URL? {
        guard let model else { return nil }
        let urls = links.compactMap(model.absoluteURL)
        let course = courseId ?? urls.lazy.compactMap { url -> Int? in
            guard let origin = model.site?.baseURL, ItslearningHosts.sameOrigin(url, origin),
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            let value = Self.linkValue("CourseId", in: parts)
                ?? (Self.linkValue("LocationType", in: parts) == "1" ? Self.linkValue("LocationId", in: parts) : nil)
            return value.flatMap(Int.init)
        }.first { id in model.courses.contains { $0.courseId == id } }
        for url in urls where Self.namesItem(url) {
            if openSiteLink(url, courseId: course, courseTab: tab) { return nil }
        }
        if let course, visitCourse(course, tab: tab) { return nil }
        return urls.first
    }

    private static func linkValue(_ key: String, in parts: URLComponents) -> String? {
        parts.queryItems?.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    private static func namesItem(_ url: URL) -> Bool {
        if url.path.lowercased().hasPrefix("/plans/") { return true }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return ["ElementId", "FolderId", "LightBulletinId", "BulletinId", "LearningToolElementId", "CustomActivityId"]
            .contains { linkValue($0, in: parts) != nil }
    }

    enum MaterialDestination: Equatable {
        case folder, file, reader, website(URL), unavailable
    }

    func materialDestination(
        for resource: Resource, courseId: Int?, permitsFile: Bool = true
    ) -> MaterialDestination {
        guard let model else { return .unavailable }
        if resource.isFolder, courseId != nil { return .folder }
        if !resource.isFolder {
            if model.savedAssets[resource.id] != nil { return .file }
            let classification = FileOpen.Classification(resource)
            let usesWebsiteTab = FileOpen.currentInterface == .redesigned && classification.showsFileActions
                && (model.absoluteURL(resource.url) ?? model.absoluteURL(resource.contentUrl)) != nil
            if permitsFile, classification.opensAsFile, model.downloadStates[resource.id] != .websiteOnly || usesWebsiteTab {
                return .file
            }
            if courseId != nil, ParityGate.pages { return .reader }
        }
        if let url = model.absoluteURL(resource.url) ?? model.absoluteURL(resource.contentUrl) { return .website(url) }
        return .unavailable
    }

    func resource(for element: PlanPreview.Element, courseId: Int?) -> Resource {
        var resource = Resource(planElement: element, courseId: courseId)
        if !resource.isFolder, let model, let courseId,
           let match = linkedResource(element.id, type: resource.elementType.lowercased(), courseId: courseId, model: model) {
            resource = match
            resource.url = element.url ?? match.url
            resource.courseId = courseId
        }
        return resource
    }

    @discardableResult
    func openPlanElement(
        _ element: PlanPreview.Element, courseId: Int, plan: PlanPreview? = nil
    ) -> Task<Void, Never>? {
        let resource = resource(for: element, courseId: courseId)
        let attached = plan?.elements ?? []
        let readings = attached.contains(element) ? attached.compactMap { attachment -> Resource? in
            guard attachment.id != element.id, attachment.isResource != false, attachment.isFolder != true,
                  let title = attachment.title, (title as NSString).pathExtension.lowercased() == "pdf" else { return nil }
            var reading = self.resource(for: attachment, courseId: courseId)
            guard FileOpen.Classification(reading).opensAsFile else { return nil }
            reading.title = title
            return reading
        } : []
        return openMaterial(resource, courseId: courseId, appendFolder: false,
                            permitsFile: element.isResource != false, planReadings: readings)
    }

    @discardableResult
    func openMenuBarLecture(_ lecture: UpcomingLecture, reading: PlanPreview.Element? = nil) -> Task<Void, Never>? {
        let courseId = lecture.course.courseId
        open(lecture.plan, courseId: courseId)
        guard let reading else { return nil }
        return openPlanElement(reading, courseId: courseId, plan: lecture.plan)
    }

    /// A file from Home in the exams, which can lie anywhere in the course.
    @discardableResult
    func openStudyFile(_ resource: Resource, courseId: Int) -> Task<Void, Never>? {
        openMaterial(resource, courseId: courseId, appendFolder: false)
    }

    func openFilesRow(_ resource: Resource, courseId: Int) {
        guard model?.downloadStates[resource.id] != .downloading else { return }
        openMaterial(resource, courseId: courseId, appendFolder: true)
    }

    @discardableResult
    private func openMaterial(
        _ item: Resource, courseId: Int?, appendFolder: Bool, permitsFile: Bool = true, followSiteLink: Bool = true,
        planReadings: [Resource] = []
    ) -> Task<Void, Never>? {
        guard let model else { return nil }
        var resource = item
        resource.courseId = courseId
        switch materialDestination(for: resource, courseId: courseId, permitsFile: permitsFile) {
        case .folder:
            guard let courseId else { return nil }
            let path = appendFolder ? folder(for: courseId).path : []
            visit(.course(courseId), tab: .materials) {
                folders[courseId] = FolderPlace(path: path + [resource], opening: UUID())
            }
        case .file:
            let session = CollectionSession(model)
            let origin = place(model)
            let arrival = isArrivingFromSearch ? searchArrival : nil
            if arrival != nil { resultFileUntil = Date().addingTimeInterval(10) }
            return Task {
                let outcome = await model.open(resource, planReadings: planReadings)
                guard outcome == .websiteOnly, session.isCurrent(model), place(model) == origin else { return }
                if let arrival {
                    guard searchArrival == arrival else { return }
                    isArrivingFromSearch = true
                    defer { isArrivingFromSearch = false }
                    settle {
                        openMaterialFallback(resource, courseId: courseId, appendFolder: appendFolder,
                                             followSiteLink: followSiteLink)
                    }
                } else {
                    openMaterialFallback(resource, courseId: courseId, appendFolder: appendFolder,
                                         followSiteLink: followSiteLink)
                }
            }
        case .reader, .website:
            openMaterialFallback(resource, courseId: courseId, appendFolder: appendFolder, followSiteLink: followSiteLink)
        case .unavailable:
            break
        }
        return nil
    }

    private func openMaterialFallback(_ resource: Resource, courseId: Int?, appendFolder: Bool, followSiteLink: Bool) {
        guard let model else { return }
        let urls = [resource.url, resource.contentUrl].compactMap(model.absoluteURL)
        if followSiteLink {
            for url in urls where Self.namesItem(url) {
                if openSiteLink(url, courseId: courseId, courseTab: .materials, includeResource: false) { return }
            }
        }
        if let courseId, !resource.isFolder, ParityGate.pages {
            let path = appendFolder ? folder(for: courseId).path : []
            visit(.course(courseId), tab: .materials) {
                folders[courseId] = FolderPlace(path: path, reading: resource)
            }
        } else if let url = urls.first {
            NSWorkspace.shared.open(url)
        }
    }

    private func open(_ task: StudyTask) {
        visit(.upcoming) { openTask = task }
    }

    enum TaskDestination {
        case native, website(URL), unavailable
    }

    func taskDestination(for task: StudyTask) -> TaskDestination {
        if opensTaskNatively(task) { return .native }
        if let url = model?.absoluteURL(task.url) { return .website(url) }
        return .unavailable
    }

    func openTask(_ task: StudyTask, fromHome: Bool = false) {
        switch taskDestination(for: task) {
        case .native where fromHome:
            open(task)
        case .native:
            openTask = task
            record()
        case .website(let url):
            if !openSiteLink(url, courseId: task.courseId) { NSWorkspace.shared.open(url) }
        case .unavailable where fromHome:
            show(.upcoming)
        case .unavailable:
            break
        }
    }

    func closeTask() {
        openTask = nil
        record()
    }

    /// The open task's own Back. The new interface has no assignments list to fall back to, so there it returns to
    /// where the task was opened from (Home, Calendar, Search), as the toolbar's Back does. The task has already asked
    /// about an unsent answer, so the move does not ask again, and it keeps the draft: the task discarded it if the
    /// person chose that, and anything it did not ask about (an attachment still loading) stays for when it reopens.
    func leaveTask(inNewInterface: Bool) {
        if inNewInterface, canGoBack { move(.back, confirmed: true, keepingDraft: true) } else { closeTask() }
    }

    func finishOpeningSearchTask() async {
        guard let model, searchArrival != nil, case .task(let id) = searchTarget?.destination else { return }
        settle { openTask = nil }
        await model.loadTasks()
        guard !Task.isCancelled, let task = model.tasks.first(where: { $0.taskId == id }), opensTaskNatively(task) else { return }
        settle { openTask = task }
    }

    private func opensTaskNatively(_ task: StudyTask) -> Bool {
        task.elementId != nil && (task.opensAssignment ? ParityGate.assignments : ParityGate.pages)
    }

    @discardableResult
    func openSiteLink(
        _ url: URL, courseId: Int? = nil, courseTab: CourseTab = .plans, includeResource: Bool = true
    ) -> Bool {
        guard let model, let origin = model.site?.baseURL, ItslearningHosts.sameOrigin(url, origin),
              let link = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }

        func value(_ key: String) -> String? {
            Self.linkValue(key, in: link)
        }

        func id(_ key: String) -> Int? { value(key).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } }

        let path = link.path.lowercased()
        let segments = path.split(separator: "/")
        if segments.count == 5, segments[0] == "plans", segments[1] == "courses", segments[3] == "plan",
           let course = Int(segments[2]), let plan = Int(segments[4]), plan > 0 {
            return visitCourse(course, tab: .plans, planId: plan)
        }

        switch path {
        case "/main.aspx", "/course/course.aspx", "/contentarea/contentarea.aspx", "/resources",
             "/learningtoolelement/viewlearningtoolelement.aspx", "/customactivity/customactivityoverview.aspx":
            break
        default:
            return false
        }
        if path == "/contentarea/contentarea.aspx", value("LocationType") != "1" { return false }
        let linkedCourse = id("CourseId") ?? (path == "/contentarea/contentarea.aspx" ? id("LocationId") : nil)
        let course = linkedCourse ?? courseId
        if let course, let bulletin = id("LightBulletinId") ?? id("BulletinId") {
            return visitCourse(course, tab: .updates, target: SearchHit(
                id: "announcement-\(course)-\(bulletin)", kind: .announcement, title: "Announcement", courseId: course,
                destination: .announcement(courseId: course, bulletinId: bulletin)
            ))
        }

        let learningTool = id("LearningToolElementId")
        let activity = id("CustomActivityId")
        let element = id("ElementId") ?? learningTool ?? activity
        let elementType: String? = switch value("ElementType")?.lowercased() {
        // Website links use numeric element types, while the API models use names.
        case "4": "folder"
        case "131072": "learningtoolelement"
        case "524288": "customactivity"
        case let type?: type
        case nil: learningTool != nil ? "learningtoolelement" : (activity != nil ? "customactivity" : nil)
        }
        if let course, let folder = id("FolderId") ?? (elementType == "folder" ? element : nil) {
            let resource = linkedResource(folder, type: "folder", courseId: course, model: model)
                ?? Resource(elementId: folder, elementType: "Folder", title: "Folder", courseId: course)
            return visitCourse(course, tab: .materials) { self.folders[course] = FolderPlace(path: [resource], opening: UUID()) }
        }
        if let element {
            if let task = model.tasks.first(where: {
                $0.elementId == element && (course == nil || $0.courseId == course)
                    && (elementType == nil || $0.elementType?.lowercased() == elementType)
            }), task.opensAssignment ? ParityGate.assignments : ParityGate.pages {
                open(task)
                return true
            }
            if includeResource, let course,
               let resource = linkedResource(element, type: elementType, courseId: course, model: model),
               visitCourse(course, tab: .materials) {
                openMaterial(resource, courseId: course, appendFolder: false, followSiteLink: false)
                return true
            }
            return false
        }
        guard let linkedCourse, ["/main.aspx", "/course/course.aspx", "/contentarea/contentarea.aspx"].contains(path) else {
            return false
        }
        return visitCourse(linkedCourse, tab: courseTab)
    }

    private func linkedResource(_ id: Int, type: String?, courseId: Int, model: AppModel) -> Resource? {
        let prefix = SnapshotCollection.folderKeyPrefix(courseId: courseId)
        let matches = model.resources.lazy.filter { $0.key.hasPrefix(prefix) }.flatMap(\.value).filter {
            $0.elementId == id && (type == nil || $0.elementType.lowercased() == type)
        }
        guard let first = matches.first, type != nil || matches.allSatisfy({ $0.id == first.id }) else { return nil }
        return first
    }

    private func visitCourse(
        _ course: Int, tab: CourseTab, target: SearchHit? = nil, planId: Int? = nil, _ change: () -> Void = {}
    ) -> Bool {
        guard model?.courses.contains(where: { $0.courseId == course }) == true else { return false }
        visit(.course(course), tab: tab, target: target, planId: planId, change)
        return true
    }

    private func visit(
        _ selection: AppModel.Selection, tab: CourseTab? = nil, target: SearchHit? = nil, planId: Int? = nil, _ change: () -> Void
    ) {
        guard let model else { return }
        let previous = place(model)
        var leaving = current ?? HistoryEntry(place: previous, expandedCourses: expandedCourses)
        leaving.place = previous
        leaving = asLeft(leaving)
        returningPlans = nil
        returningHome = nil
        if !isArrivingFromSearch && (previous.screen != selection || previous.tab != tab) { leave(previous) }
        self.selection = selection
        openedPlan = nil
        if case .course(let course) = selection {
            courseTabs[course] = tab
            if let planId { openedPlan = PlanDestination(courseId: course, planId: planId) }
        }
        searchTarget = target
        if !isArrivingFromSearch { searchArrival = nil }
        // A file open beside the content stays open; only a full-width reader steps aside so the new screen shows.
        model.viewerIsFull = false
        change()
        let destination = place(model)
        guard !isArrivingFromSearch, destination != previous else { return }
        history.push(leaving)
        current = HistoryEntry(place: destination, expandedCourses: expandedCourses)
        settlesUntil = .distantPast
        resultFileUntil = .distantPast
    }

    func openPalette(kind: SearchKind? = nil) {
        paletteRestore = nil
        paletteKind = kind
        isPaletteOpen = true
    }

    func takePaletteKind() -> SearchKind? {
        defer { paletteKind = nil }
        return paletteKind
    }

    private func isResultFile(_ place: Place, after previous: Place, at now: Date) -> Bool {
        guard now < resultFileUntil, place.file != nil else { return false }
        var same = place
        same.file = previous.file
        guard same == previous else { return false }
        resultFileUntil = .distantPast
        return true
    }

    /// Closing the palette without opening a result leaves a plain place, so Back never reopens it there.
    func closePalette() {
        scheduledEventRequest = nil
        paletteRestore = nil
        isPaletteOpen = false
        current?.search = nil
    }

    /// Esc or a click on the scrim: closing the palette with nothing opened, as opposed to `openSearchResult`,
    /// which also closes it but moves on. A screen that lost the keyboard to the palette takes it back on this.
    func dismissPalette() {
        closePalette()
        paletteDismissals += 1
    }

    // MARK: Moving

    func goBack() { move(.back) }
    func goForward() { move(.forward) }

    /// A draft on screen is never dropped silently: the person confirms first, then `confirmed` moves.
    func move(_ direction: HistoryMove, confirmed: Bool = false, keepingDraft: Bool = false) {
        guard let model, var leaving = current else { return }
        guard direction == .back ? canGoBack : canGoForward else { return }
        if hasDraft && !confirmed {
            pendingMove = direction
            return
        }
        pendingMove = nil
        scheduledEventRequest = nil
        leaving.place = place(model)
        leaving = asLeft(leaving)
        guard let target = direction == .back ? history.goBack(from: leaving) : history.goForward(from: leaving) else { return }
        if confirmed, !keepingDraft, let task = leaving.place.openTask, task.opensAssignment, let elementId = task.elementId {
            discardAssignmentDraft(for: elementId)
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { apply(target, model: model) }
    }

    private func apply(_ entry: HistoryEntry, model: AppModel) {
        let place = entry.place
        let previous = self.place(model)
        searchArrival = nil
        // A list still on screen stays where it is; one built again opens where it was.
        returningPlans = if case .course(let id) = place.selection, let plans = entry.plans,
                            place.screen != previous.screen || place.tab != previous.tab { (id, plans) } else { nil }
        returningHome = place.selection == .home && place.screen != previous.screen ? entry.home : nil
        selection = place.selection
        courseTabs = place.courseTabs
        folders = place.folders
        openTask = place.openTask
        selectedThread = place.thread
        // Messages with no conversation open is where the new message was being written.
        isWritingNewMessage = place.selection == .messages && place.thread == nil && newMessage.hasContent
        searchTarget = place.searchTarget
        openedPlan = place.plan
        expandedCourses = entry.expandedCourses
        if var file = place.file {
            var isGone = false
            // A replacement may have been saved after the tab was closed.
            if let saved = model.savedAssets[file.id], let url = model.downloads?.fileURLIfPresent(for: saved) {
                if url != file.fileURL {
                    file.fileURL = url
                    file.openingID = nil
                    file.firstPDFPage = nil
                }
            } else if let loaded = model.viewerTabs.first(where: { $0.id == file.id && $0.fileURL != nil }),
                      loaded.fileURL != file.fileURL {
                let page = file.startPage
                let searchMatch = file.searchMatch
                file = loaded
                file.startPage = page ?? loaded.startPage
                file.searchMatch = searchMatch
            } else if file.fileURL == nil, let openingID = file.openingID, !model.isOpeningFile(openingID) {
                // The download ended with no file after its tab was closed, so nothing would ever fill this one in.
                if let tab = model.viewerTabs.first(where: { $0.id == file.id }) { file = tab } else { isGone = true }
            }
            // The tab may already have been asked for this page once, before moving on from it.
            if file.startPage != nil, file.id == model.viewerItem?.id { file.pageRequest = UUID() }
            if let url = file.fileURL, !FileManager.default.fileExists(atPath: url.path) { isGone = true }
            if isGone {
                model.viewerItem = nil
                model.viewerIsFull = false
            } else {
                model.viewerItem = file
            }
        } else if model.viewerItem != nil {
            // Hides the reader and keeps its tabs, so Forward brings the file back where it was.
            model.viewerItem = nil
            model.viewerIsFull = false
        }
        paletteRestore = entry.search
        if entry.search != nil { paletteID = UUID() }
        isPaletteOpen = entry.search != nil
        current = HistoryEntry(place: self.place(model), expandedCourses: expandedCourses, search: entry.search)
        settlesUntil = .distantPast
        resultFileUntil = .distantPast
    }

    /// What a screen had open stays in its entry; the next visit starts at the top, as before history.
    private func leave(_ place: Place) {
        searchTarget = nil
        openedPlan = nil
        searchArrival = nil
        switch place.selection {
        case .course(let id):
            folders[id] = nil
            if place.tab == .updates { openTask = nil }
        case .upcoming: openTask = nil
        case .messages:
            selectedThread = nil
            isWritingNewMessage = false
        default: break
        }
    }

    private func reset() {
        requestsHomeUpdates = false
        history.reset()
        returningPlans = nil
        returningHome = nil
        leftPlans = [:]
        pendingMove = nil
        swipeFeedback = nil
        paletteRestore = nil
        settlesUntil = .distantPast
        resultFileUntil = .distantPast
        current = model.map { HistoryEntry(place: place($0), expandedCourses: expandedCourses) }
    }

    /// The entry as the person leaves it: what is put back with it but never counts as a move.
    private func asLeft(_ entry: HistoryEntry) -> HistoryEntry {
        var entry = entry
        entry.expandedCourses = expandedCourses
        entry.place.file = withShownPage(entry.place.file)
        if case .course(let id) = entry.place.selection, entry.place.tab == .plans, plansOnScreenCourse == id {
            entry.plans = plansOnScreen?.place
            if let place = entry.plans { leftPlans[id] = (place, .now) }
        } else {
            entry.plans = nil
        }
        entry.home = entry.place.selection == .home ? homeOnScreen : nil
        return entry
    }

    func showsPlans(_ positions: NewCoursePlanPositions, courseId: Int) {
        plansOnScreen = positions
        plansOnScreenCourse = courseId
    }

    /// Where a Plans list being built opens: for Back and Forward the place that step was left at, otherwise where
    /// the course was left earlier the same day, unless one plan was asked for.
    func takeReturningPlans(courseId: Int, now: Date = .now) -> PlansPlace? {
        defer { returningPlans = nil }
        if let returningPlans, returningPlans.courseId == courseId { return returningPlans.place }
        guard openedPlanId(in: courseId) == nil, let left = leftPlans[courseId],
              Calendar.current.isDate(left.at, inSameDayAs: now) else { return nil }
        return left.place
    }

    /// How Home opens after Back or Forward, once; nil when it is opened any other way.
    func takeReturningHome() -> NewHomePlace? {
        defer { returningHome = nil }
        return returningHome
    }

    private func withShownPage(_ file: ViewerItem?) -> ViewerItem? {
        guard var file, let model, let page = model.viewerPage(for: file),
              // The first page of a file opened without one stays plain, with no page badge.
              page != 0 || file.startPage != nil else { return file }
        file.startPage = page
        return file
    }
}

/// True while any compose view on screen holds text or files that have not been sent.
struct UnsentDraftKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    /// Marks unsent work, so Back and Forward ask before leaving it.
    func unsentDraft(_ isUnsent: Bool) -> some View {
        preference(key: UnsentDraftKey.self, value: isUnsent)
    }
}

/// Mouse back/forward buttons, AppKit's three-finger page swipe, and Safari-style two-finger
/// trackpad swipes when "Swipe between pages" allows scroll events, in this window only.
struct HistoryEventMonitor: NSViewRepresentable {
    let canGoBack: Bool
    let canGoForward: Bool
    let isSuspended: Bool
    let onBack: () -> Void
    let onForward: () -> Void
    let onSwipeProgress: (SwipeFeedback?) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: MonitorView) {
        view.canGoBack = canGoBack
        view.canGoForward = canGoForward
        view.isSuspended = isSuspended
        view.onBack = onBack
        view.onForward = onForward
        view.onSwipeProgress = onSwipeProgress
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var canGoBack = false
        var canGoForward = false
        var isSuspended = false
        var onBack: () -> Void = {}
        var onForward: () -> Void = {}
        var onSwipeProgress: (SwipeFeedback?) -> Void = { _ in }
        private var token: Any?
        private var scrollState: ScrollSwipeState = .idle

        private enum ScrollSwipeState {
            case idle
            case deciding(dx: CGFloat, dy: CGFloat, origin: NSPoint)
            case tracking
            case ignored
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .swipe, .scrollWheel]) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func stop() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
            if case .tracking = scrollState { onSwipeProgress(nil) }
            scrollState = .idle
        }

        private func isBlocked(in window: NSWindow) -> Bool {
            if isSuspended || window.attachedSheet != nil || NSApp.modalWindow != nil { return true }
            if window.childWindows?.contains(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }) == true {
                return true
            }
            return false
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window else { return event }
            if event.type == .scrollWheel {
                return handleScroll(event, in: window)
            }
            switch event.type {
            case .otherMouseDown where event.buttonNumber == 3: onBack()
            case .otherMouseDown where event.buttonNumber == 4: onForward()
            case .swipe where event.deltaX > 0: onBack()
            case .swipe where event.deltaX < 0: onForward()
            default: return event
            }
            return nil
        }

        private func handleScroll(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
            guard NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                  event.hasPreciseScrollingDeltas,
                  event.momentumPhase.isEmpty else {
                if event.phase == .ended || event.phase == .cancelled, case .deciding = scrollState {
                    scrollState = .idle
                }
                return event
            }

            if case .tracking = scrollState {
                // Let AppKit's active trackSwipeEvent session receive subsequent gesture events.
                return event
            }

            if event.phase == .ended || event.phase == .cancelled {
                scrollState = .idle
                return event
            }

            if event.phase == .began {
                guard !isBlocked(in: window),
                      canGoBack || canGoForward,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                    scrollState = .ignored
                    return event
                }
                scrollState = .deciding(dx: 0, dy: 0, origin: event.locationInWindow)
            }

            guard event.phase == .began || event.phase == .changed,
                  case .deciding(let accumulatedX, let accumulatedY, let origin) = scrollState else {
                return event
            }

            let dx = accumulatedX + event.scrollingDeltaX
            let dy = accumulatedY + event.scrollingDeltaY
            let magnitude = max(abs(dx), abs(dy))
            guard magnitude >= 3 else {
                scrollState = .deciding(dx: dx, dy: dy, origin: origin)
                return event
            }

            // Require a clearly horizontal gesture before handing off to AppKit's fluid swipe tracker.
            guard abs(dx) > abs(dy) * 1.5 else {
                scrollState = .ignored
                return event
            }

            // With natural scrolling off the deltas are flipped; fingers moving right always mean Back.
            let fingersRight = event.isDirectionInvertedFromDevice ? dx > 0 : dx < 0
            let direction: HistoryMove = fingersRight ? .back : .forward
            // Hit-testing the page can walk a long list. Do it only for a possible history swipe.
            guard direction == .back ? canGoBack : canGoForward,
                  !isHorizontallyScrollableTarget(at: origin, in: window) else {
                scrollState = .ignored
                return event
            }

            scrollState = .tracking
            // AppKit reports the gesture amount in scroll terms: positive while the deltas are.
            let sign: CGFloat = (dx > 0) ? 1 : -1
            let minThreshold: CGFloat = sign < 0 ? -1 : 0
            let maxThreshold: CGFloat = sign > 0 ? 1 : 0
            event.trackSwipeEvent(
                options: [.lockDirection, .clampGestureAmount],
                dampenAmountThresholdMin: minThreshold,
                max: maxThreshold
            ) { [weak self] gestureAmount, phase, isComplete, stop in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.handleSwipeTracking(
                        gestureAmount: gestureAmount,
                        phase: phase,
                        isComplete: isComplete,
                        direction: direction,
                        sign: sign
                    ) {
                        stop.pointee = true
                    }
                }
            }
            return nil
        }

        /// Follows the fingers, and moves the moment they lift past AppKit's threshold (phase
        /// `.ended`) rather than after the settle animation. Returns true to stop tracking.
        private func handleSwipeTracking(
            gestureAmount: CGFloat, phase: NSEvent.Phase, isComplete: Bool, direction: HistoryMove, sign: CGFloat
        ) -> Bool {
            guard case .tracking = scrollState else { return true }
            if phase == .ended || isComplete {
                scrollState = .idle
                onSwipeProgress(nil)
                if phase == .ended {
                    switch direction {
                    case .back where canGoBack: onBack()
                    case .forward where canGoForward: onForward()
                    default: break
                    }
                }
                return true
            }
            let progress = max(gestureAmount * sign, 0)
            onSwipeProgress(SwipeFeedback(direction: direction, progress: min(progress, 1)))
            return false
        }

        private func isHorizontallyScrollableTarget(at locationInWindow: NSPoint, in window: NSWindow) -> Bool {
            if NewHomeNotificationSwipe.Area.contains(locationInWindow, in: window) { return true }
            guard let contentView = window.contentView else { return false }
            let hitPoint = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
            var current = contentView.hitTest(hitPoint)
            while let view = current {
                if let textView = view as? NSTextView, textView.isEditable { return true }
                if let textField = view as? NSTextField, textField.isEditable { return true }
                if view is NSSlider || view is NSComboBox || view is QLPreviewView || view is WKWebView { return true }
                if let scrollView = view as? NSScrollView, let document = scrollView.documentView {
                    if document.bounds.width > scrollView.documentVisibleRect.width + 2 { return true }
                }
                current = view.superview
            }
            return false
        }
    }
}

/// Observes `navigation.swipeFeedback` in isolation so trackpad frames never re-render `MainView`.
struct HistorySwipeOverlay: View {
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if let feedback = navigation.swipeFeedback {
            HistorySwipeIndicator(feedback: feedback)
        }
    }
}

/// A small chevron in a circle sliding in from the leading or trailing edge during a two-finger swipe.
private struct HistorySwipeIndicator: View {
    let feedback: SwipeFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let diameter: CGFloat = Size.control + Space.s8

    var body: some View {
        let t = feedback.progress
        let isReady = t >= 0.5
        let isBack = feedback.direction == .back
        let travel = Self.diameter + Space.s16
        let offsetX: CGFloat = if reduceMotion {
            isBack ? Space.s16 : -Space.s16
        } else {
            isBack ? (-Self.diameter + t * travel) : (Self.diameter - t * travel)
        }
        ZStack(alignment: isBack ? .leading : .trailing) {
            Color.clear
            Image(systemName: isBack ? Symbol.back : Symbol.forward)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isReady ? Color.onAccent : Color.text)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Circle().fill(isReady ? Color.accentFill : Color.raised))
                .overlay(Circle().strokeBorder(isReady ? Color.accentFill : Color.borderStrong, lineWidth: 1))
                .shadow(color: Color.shadowPopup, radius: 6, y: 2)
                .offset(x: offsetX)
                .opacity(min(t * 4, 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
    }
}

/// Moves the page with the fingers during a two-finger history swipe, observed on its own so
/// trackpad frames never re-render the page itself.
struct HistorySwipeShift: ViewModifier {
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far the page travels at full progress.
    private static let travel: CGFloat = 120

    func body(content: Content) -> some View {
        let shift: CGFloat = if let feedback = navigation.swipeFeedback, !reduceMotion {
            (feedback.direction == .back ? 1 : -1) * feedback.progress * Self.travel
        } else {
            0
        }
        // Only the offset follows the fingers unanimated. A transaction modifier here would also
        // strip the page's own animations, such as a course tab's sliding pill and page.
        content.animation(nil) { $0.offset(x: shift) }
    }
}

/// Shown above Archived while a new version is out or an update is in progress.
struct UpdateRailButton: View {
    @Environment(Updater.self) private var updater
    let usesNewUI: Bool
    @Binding var isOpen: Bool

    var body: some View {
        IconButton(Symbol.appUpdate, label: label) {
            isOpen = true
            if !usesNewUI { updater.update() }
        }
        .frame(width: Size.control + Space.s4, height: Size.control + Space.s4)
        .overlay { ring }
        .overlay(alignment: .topTrailing) {
            if case .available = updater.phase {
                Circle().fill(Color.accentFill).frame(width: 7, height: 7).offset(x: -3, y: 3)
            }
        }
        .accessibilityIdentifier("rail.update")
        .popover(isPresented: $isOpen, arrowEdge: .trailing) {
            UpdateProgressView(usesNewUI: usesNewUI)
        }
    }

    private var label: String {
        if usesNewUI { return String(localized: "App update") }
        return switch updater.phase {
        case .available(let version): "Update to Laer \(version)"
        case .failed: "Update failed"
        case .idle, .checking: "App update"
        default: "Updating Laer"
        }
    }

    /// Native progress gauge round the icon, so it reads even with the popover closed.
    @ViewBuilder private var ring: some View {
        if let fraction = UpdateProgressView.fraction(updater.phase) {
            Gauge(value: fraction) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(Color.accentFill)
                // The gauge draws its line in proportion to its size, so 26 pt keeps it near 2 pt
                // and inside the button, clear of the update dot at its corner.
                .frame(width: 26, height: 26)
                .motion(Motion.base, value: fraction)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct UpdateProgressView: View {
    @Environment(Updater.self) private var updater
    @Environment(\.colorScheme) private var scheme
    let usesNewUI: Bool

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            Text(title)
                .font(usesNewUI ? .system(size: 16, weight: .semibold) : Type.t13.weight(.semibold))
                .foregroundStyle(usesNewUI ? tokens.text : Color.text)
                .accessibilityAddTraits(.isHeader)
            switch updater.phase {
            case .available:
                if usesNewUI {
                    if let notes = updater.releaseNotes { releaseNotes(notes) }
                    action("Update now") { updater.update() }
                } else {
                    Text("Laer downloads the update, installs it and restarts.")
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    TextButton("Update now", role: .primary) { updater.update() }
                }
            case .failed(let message):
                ErrorLine(message)
                if usesNewUI {
                    action("Try again") { updater.update() }
                } else {
                    TextButton("Try again", role: .primary) { updater.update() }
                }
            case .idle:
                HStack(alignment: .center, spacing: Space.s8) {
                    Text("Laer \(LaunchHistory.appVersion)")
                        .font(usesNewUI ? NewUITokens.font(.secondary) : Type.t12)
                        .foregroundStyle(usesNewUI ? tokens.muted : Color.textMuted)
                    if usesNewUI {
                        action("Check again", primary: false) { updater.checkNow() }
                    } else {
                        TextButton("Check again") { updater.checkNow() }
                    }
                }
                .padding(.top, Space.s4)
            default:
                if let fraction = Self.fraction(updater.phase) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(Color.accentFill)
                        .accessibilityLabel("Update progress")
                        .accessibilityValue("\(Int(fraction * 100)) percent")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.accentFill)
                        .accessibilityLabel("Update progress")
                }
                HStack {
                    if !usesNewUI || !detail.isEmpty { Text(detail) }
                    Spacer(minLength: Space.s8)
                    if let fraction = Self.fraction(updater.phase) {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                    }
                }
                .font(Type.t11)
                .foregroundStyle(Color.textMuted)
            }
        }
        .padding(usesNewUI ? Space.s16 : Space.s12)
        .frame(width: usesNewUI ? 344 : 280, alignment: .leading)
    }

    private func releaseNotes(_ notes: String) -> some View {
        let lines = notes.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return ViewThatFits(in: .vertical) {
            releaseNoteLines(lines)
            ScrollView { releaseNoteLines(lines) }.frame(height: 180)
        }
        .frame(maxHeight: 180, alignment: .topLeading)
    }

    private func releaseNoteLines(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                let heading = line.hasPrefix("### ")
                let bullet = line.hasPrefix("- ")
                let content = if heading { String(line.dropFirst(4)) } else if bullet { String(line.dropFirst(2)) } else { line }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if bullet { Text("•").accessibilityHidden(true) }
                    Text(content)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(NewUITokens.font(.content, heading ? .semibold : .regular))
                .foregroundStyle(heading ? tokens.text : tokens.muted)
                .accessibilityAddTraits(heading ? .isHeader : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(_ title: LocalizedStringKey, primary: Bool = true, perform: @escaping () -> Void) -> some View {
        HStack {
            Spacer(minLength: 0)
            NewHomeButton(shaped: true, radius: 8, focusAppearance: primary ? .init(
                ink: tokens.canvas, fill: tokens.canvas.opacity(0.18), pressedFill: tokens.canvas.opacity(0.26)
            ) : nil, action: perform) {
                Group {
                    if primary { Text(title) }
                    else { Label(title, systemImage: Symbol.refresh) }
                }
                    .font(NewUITokens.font(.menu, .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 28)
            }
            .foregroundStyle(primary ? tokens.canvas : tokens.text)
            .background(primary ? tokens.text : tokens.tint, in: .rect(cornerRadius: Radius.m))
            .overlay {
                if !primary {
                    RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                        .strokeBorder(tokens.glassHairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var title: String {
        switch updater.phase {
        case .available(let version): "Laer \(version) is available"
        case .downloading(let version, _), .extracting(let version, _), .installing(let version): "Updating to Laer \(version)"
        case .failed: "Update failed"
        case .checking: "Checking for updates"
        case .idle: "Laer is up to date"
        }
    }

    private var detail: String {
        switch updater.phase {
        case .downloading:
            guard updater.expectedBytes > 0 else { return "Downloading…" }
            let style = ByteCountFormatStyle(style: .file)
            return "Downloading \(Int64(updater.receivedBytes).formatted(style)) of \(Int64(updater.expectedBytes).formatted(style))"
        case .extracting: return String(localized: "Preparing the update…")
        case .installing: return usesNewUI ? String(localized: "Restarting Laer…") : "Installing. Laer restarts in a moment."
        default: return ""
        }
    }

    /// Download is the first 80 percent of the bar, unpacking the rest, so it only ever moves forward.
    static func fraction(_ phase: Updater.Phase) -> Double? {
        switch phase {
        case .downloading(_, let fraction): fraction.map { $0 * 0.8 }
        case .extracting(_, let fraction): 0.8 + 0.2 * fraction
        case .installing: 1
        default: nil
        }
    }
}

/// Courses that aren't active, from the rail. A pick opens the course and closes the list.
struct ArchiveList: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var action = WriteAction()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Archived courses")
                .font(Type.t13.weight(.semibold))
                .foregroundStyle(Color.text)
                .padding(.horizontal, Space.s8)
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s6)
                .accessibilityAddTraits(.isHeader)
            if case .failed(let message) = action.phase {
                ErrorLine(message)
                    .padding(.horizontal, Space.s8)
                    .padding(.bottom, Space.s6)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.s2) {
                    ForEach(model.archivedCourses) { course in
                        RowButton(selected: model.selection == .course(course.courseId), action: { open(course) }) {
                            HStack(spacing: Space.s8) {
                                Image(systemName: Symbol.course)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(Color.textMuted)
                                    .frame(width: Size.icon)
                                    .accessibilityHidden(true)
                                Text(course.shortTitle)
                                    .font(Type.t13)
                                    .foregroundStyle(Color.text)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: Size.control)
                            }
                        }
                        .accessibilityLabel(course.shortTitle)
                        .accessibilityIdentifier("archive.course.\(course.courseId)")
                        .overlay(alignment: .trailing) {
                            if ParityGate.writes {
                                IconButton(Symbol.star, label: "Make active") {
                                    Task { _ = await action.run { try await model.toggleActive(course) } }
                                }
                                .disabled(action.isRunning)
                                .padding(.trailing, Space.s4)
                            }
                        }
                        .contextMenu {
                            if ParityGate.writes {
                                ActiveMenuItem(courseId: course.courseId, action: action) {
                                    _ = await action.run { try await model.toggleActive(course) }
                                }
                            }
                        }
                    }
                }
                .undividedRows()
                .environment(\.rowSurface, .raised)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.s4)
        .frame(width: 300)
        .background(Color.raised)
    }

    private func open(_ course: Course) {
        navigation.isArchiveOpen = false
        navigation.show(.course(course.courseId))
    }
}
