import AppKit
import LaerCore
import Observation
import SwiftUI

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
    var selection: AppModel.Selection
    var courseTabs: [Int: CourseTab]
    var folders: [Int: FolderPlace]
    var openTask: StudyTask?
    var thread: Int?
    var searchTarget: SearchHit?
    var plan: PlanDestination?
    var file: ViewerItem?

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
    private(set) var selection: AppModel.Selection = .home {
        // Another screen shows, so the reader stops filling the window.
        didSet { if selection != oldValue { model?.reader.setFocused(false) } }
    }
    private var courseTabs: [Int: CourseTab] = [:]
    var expandedCourses: Set<Int> = []
    private var folders: [Int: FolderPlace] = [:]
    /// The folders left open in each course's Resources, by the folder's id, until Laer quits or the account changes.
    /// Opening one is no step in the history.
    var openResourceFolders: [Int: Set<String>] = [:]
    /// The kind filter chosen in each course's Resources, kept as long as its open folders.
    var resourceFilters: [Int: NewCourseResourceFilter] = [:]
    /// The last `FolderPlace.opening` each course's Resources has shown, so coming back leaves a folder closed since closed.
    @ObservationIgnored var shownFolderOpenings: [Int: UUID] = [:]
    /// The assignment or page open in Assignments or Course Updates.
    private(set) var openTask: StudyTask?
    private(set) var selectedThread: Int?
    /// Messages shows the new message in the conversation's place.
    private(set) var isWritingNewMessage = false
    /// Goes up each time a new message is asked for, also while one is open.
    private(set) var newMessageRequests = 0

    func writeNewMessage() {
        newMessageRequests += 1
        selectThread(nil)
        isWritingNewMessage = true
    }

    /// Leaves the new message as it is: with something in it, it waits in the list.
    func closeNewMessage() { isWritingNewMessage = false }

    var isSubmittingOpenAssignment: Bool {
        guard let model, let task = openTask, task.opensAssignment, let elementId = task.elementId else { return false }
        return model.account?.drafts.assignmentDraft(for: elementId).submit.isRunning == true
    }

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
    /// Counts each time a plan is opened, so opening the plan already open still reads as a new request, and each time
    /// Back or Forward returns to a Plans list.
    private(set) var planOpenCount = 0
    /// New each time a search result opens. Screens that finish opening a result themselves, such
    /// as Assignments, wait for it; history never restores it, so Back never reopens anything.
    private(set) var searchArrival: UUID?
    /// The palette state to show when the palette opens from history. Nil for a fresh search.
    private(set) var paletteRestore: SearchReturnState?
    /// New for each palette history shows, so one already open is rebuilt with the entry's state.
    private(set) var paletteID = UUID()
    /// Kept here, not by the window: Calendar opens where it was when the window has been closed.
    var calendarPosition = NewCalendarPosition()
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

    /// The course tabs ⌃⌘1, ⌃⌘2… choose, in the order and with the names of the head on screen.
    func menuCourseTabs() -> [(tab: CourseTab, title: String)] {
        let available = availableCourseTabs()
        return CourseTab.redesigned.filter(available.contains).map { ($0, $0.redesignedTitle) }
    }

    /// With no course, those of the Go menu, whose shortcuts are the same everywhere: grades depend on the course.
    func availableCourseTabs(for courseId: Int? = nil) -> [CourseTab] {
        let grades = if let courseId, let model {
            GradesAvailability.shared.isAvailable(courseId: courseId, model: model)
        } else {
            false
        }
        return CourseTab.allCases.filter { tab in
            switch tab {
            // The route passes, but people found the list of no use. The screen and route stay for later, unreachable.
            case .participants: false
            case .grades: grades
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
        revealDestination()
        selection = destination
        record()
    }

    private func revealDestination() {
        model?.reader.setFocused(false)
        model?.reader.setFull(false)
    }

    func courseDestination(by offset: Int) -> AppModel.Selection? {
        guard let courses = model?.account?.courses else { return nil }
        let order = AppModel.Selection.sidebarOrder(courses: courses.active)
        let index = order.firstIndex(of: selection) ?? 0
        let destination = order[min(max(index + offset, 0), order.count - 1)]
        return destination == selection ? nil : destination
    }

    func moveCourse(by offset: Int) {
        if let destination = courseDestination(by: offset) { show(destination) }
    }

    func selectCourseTab(_ tab: CourseTab, courseId: Int) {
        revealDestination()
        courseTabs[courseId] = tab
        record()
    }

    func openedPlanId(in courseId: Int) -> Int? {
        openedPlan.flatMap { $0.courseId == courseId ? $0.planId : nil }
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

    func folder(for courseId: Int) -> FolderPlace { folders[courseId] ?? FolderPlace() }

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
            openTask: openTask, thread: selectedThread, searchTarget: searchTarget, plan: openedPlan, file: model.reader.item
        )
    }

    // MARK: Recording

    /// Nothing from another account stays open or reachable with Back.
    func resetForAccount() {
        selection = .home
        courseTabs = [:]
        expandedCourses = []
        openResourceFolders = [:]
        resourceFilters = [:]
        shownFolderOpenings = [:]
        calendarPosition = NewCalendarPosition()
        resetWindow()
    }

    func resetWindow() {
        folders = [:]
        openTask = nil
        selectedThread = nil
        isWritingNewMessage = false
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
        guard let model, var leaving = current, let file = model.reader.item, let page = model.viewerPage(for: file),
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
        if place.selection != leaving.place.selection || place.tab != leaving.place.tab {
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
        visit(.course(courseId), tab: .plans)
    }

    /// Opens a course on its Resources tab, at the top.
    func openResources(courseId: Int) {
        visit(.course(courseId), tab: .materials) { folders[courseId] = nil }
    }

    /// Opens one plan on its course's Plans tab.
    func open(_ plan: PlanPreview, courseId: Int) {
        visit(.course(courseId), tab: .plans, planId: plan.planId)
    }

    func openCalendarEvent(_ event: CalendarEvent, courseId: Int?) {
        cancelScheduledEventOpening()
        visit(.calendar, target: calendarEventTarget(event, courseId: courseId))
    }

    private func calendarEventTarget(_ event: CalendarEvent, courseId: Int?) -> SearchHit {
        var target = SearchHit(
            id: "event-\(event.eventId)", kind: .event, title: event.title ?? "Event",
            courseId: courseId, date: event.fromDate, destination: .event(event.eventId)
        )
        target.calendarEvent = event
        return target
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
        let course = courseId ?? ScheduledEventText(event: event, courses: model.account?.courses.all ?? []).courseId
        let session = CollectionSession(model)
        func isCurrent() -> Bool {
            !Task.isCancelled && scheduledEventRequest == request && session.isCurrent(model) && place(model) == origin
                && (search == nil || !isPaletteOpen)
        }
        guard isCurrent() else { return }
        var resolution = model.account?.content.planMatch(for: event, courseId: course, calendar: calendar) ?? PlanOrder.Match.none
        if let course, case .none = resolution {
            // Returns once the course's plans have settled, even when a course tab or Home's batch owns the read.
            await model.account?.content.loadPlans(courseId: course)
            resolution = model.account?.content.planMatch(for: event, courseId: course, calendar: calendar) ?? PlanOrder.Match.none
        }
        guard isCurrent() else { return }

        let inCourse: Int?, planId: Int?
        switch (course, resolution) {
        case (.some(let course), .plan(let plan)): (inCourse, planId) = (course, plan.planId)
        case (.some(let course), .ambiguous): (inCourse, planId) = (course, nil)
        default: (inCourse, planId) = (nil, nil)
        }
        let hit = inCourse == nil ? calendarEventTarget(event, courseId: course) : nil
        let open = {
            self.visit(inCourse.map { .course($0) } ?? .calendar, tab: inCourse == nil ? nil : .plans, target: hit, planId: planId)
        }
        if let search { arrive(at: hit, from: search, open) } else { open() }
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
            // A file on its way shows in focus mode, as another tab does; anything else is behind the file.
            if opening == nil { model.reader.setFocused(false) }
            model.reader.isFull = false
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
        }.first { id in (model.account?.courses.all ?? []).contains { $0.courseId == id } }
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
            if model.account?.files.saved[resource.id] != nil { return .file }
            let classification = FileOpen.Classification(resource)
            let usesWebsiteTab = classification.showsFileActions
                && (model.absoluteURL(resource.url) ?? model.absoluteURL(resource.contentUrl)) != nil
            if permitsFile, classification.opensAsFile, model.account?.files.states[resource.id] != .websiteOnly || usesWebsiteTab {
                return .file
            }
            if courseId != nil { return .reader }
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
        return openMaterial(resource, courseId: courseId, appendFolder: false, permitsFile: element.isResource != false,
                            planReadings: plan.map { readings(beside: element, in: $0, courseId: courseId) } ?? [])
    }

    /// The readings of the plan a file belongs to, for a tab that was not opened from it.
    func planReadings(for item: ViewerItem) -> [Resource] {
        guard let courseId = item.courseId else { return [] }
        return model?.account?.content.plans[courseId]?.lazy.compactMap { plan -> [Resource]? in
            guard let element = plan.elements?.first(where: { Resource(planElement: $0, courseId: courseId).id == item.id }) else { return nil }
            let readings = self.readings(beside: element, in: plan, courseId: courseId)
            return readings.isEmpty ? nil : readings
        }.first ?? []
    }

    private func readings(beside element: PlanPreview.Element, in plan: PlanPreview, courseId: Int) -> [Resource] {
        let attached = plan.elements ?? []
        guard attached.contains(element) else { return [] }
        return attached.compactMap { attachment in
            guard attachment.id != element.id, attachment.isResource != false, attachment.isFolder != true,
                  let title = attachment.title, (title as NSString).pathExtension.lowercased() == "pdf" else { return nil }
            var reading = self.resource(for: attachment, courseId: courseId)
            guard FileOpen.Classification(reading).opensAsFile else { return nil }
            reading.title = title
            return reading
        }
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
        guard model?.account?.files.states[resource.id] != .downloading else { return }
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
        let fallBack = {
            self.openMaterialFallback(resource, courseId: courseId, appendFolder: appendFolder, followSiteLink: followSiteLink)
        }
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
                    settle(fallBack)
                } else {
                    fallBack()
                }
            }
        case .reader, .website:
            fallBack()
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
        if let courseId, !resource.isFolder {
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

    /// The open task's own Back. It returns to where the task was opened from (Home, Calendar, Search), as the toolbar's Back does. The task has already asked
    /// about an unsent answer, so the move does not ask again, and it keeps the draft: the task discarded it if the
    /// person chose that, and anything it did not ask about (an attachment still loading) stays for when it reopens.
    func leaveTask() {
        if canGoBack { move(.back, confirmed: true, keepingDraft: true) } else { closeTask() }
    }

    func finishOpeningSearchTask() async {
        guard let model, searchArrival != nil, case .task(let id) = searchTarget?.destination else { return }
        settle { openTask = nil }
        await model.account?.tasks.load()
        guard !Task.isCancelled, let task = model.account?.tasks.all.first(where: { $0.taskId == id }), opensTaskNatively(task) else { return }
        settle { openTask = task }
    }

    private func opensTaskNatively(_ task: StudyTask) -> Bool {
        task.elementId != nil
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
            if let task = model.account?.tasks.all.first(where: {
                $0.elementId == element && (course == nil || $0.courseId == course)
                    && (elementType == nil || $0.elementType?.lowercased() == elementType)
            }) {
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
        let matches = (model.account?.content.resources ?? [:]).lazy.filter { $0.key.hasPrefix(prefix) }.flatMap(\.value).filter {
            $0.elementId == id && (type == nil || $0.elementType.lowercased() == type)
        }
        guard let first = matches.first, type != nil || matches.allSatisfy({ $0.id == first.id }) else { return nil }
        return first
    }

    private func visitCourse(
        _ course: Int, tab: CourseTab, target: SearchHit? = nil, planId: Int? = nil, _ change: () -> Void = {}
    ) -> Bool {
        guard model?.account?.courses.all.contains(where: { $0.courseId == course }) == true else { return false }
        visit(.course(course), tab: tab, target: target, planId: planId, change)
        return true
    }

    private func visit(
        _ selection: AppModel.Selection, tab: CourseTab? = nil, target: SearchHit? = nil, planId: Int? = nil, _ change: () -> Void = {}
    ) {
        guard let model else { return }
        let previous = place(model)
        var leaving = current ?? HistoryEntry(place: previous, expandedCourses: expandedCourses)
        leaving.place = previous
        leaving = asLeft(leaving)
        returningPlans = nil
        returningHome = nil
        if !isArrivingFromSearch && (previous.selection != selection || previous.tab != tab) { leave(previous) }
        self.selection = selection
        openedPlan = nil
        if case .course(let course) = selection {
            courseTabs[course] = tab
            if let planId { openedPlan = PlanDestination(courseId: course, planId: planId) }
        }
        searchTarget = target
        if !isArrivingFromSearch { searchArrival = nil }
        // A file open beside the content stays open; only a reader that covers it steps aside so the new screen shows.
        model.reader.setFocused(false)
        model.reader.isFull = false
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
            model.account?.drafts.discardAssignmentDraft(for: elementId)
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { apply(target, model: model) }
    }

    private func apply(_ entry: HistoryEntry, model: AppModel) {
        let place = entry.place
        let previous = self.place(model)
        searchArrival = nil
        // A list still on screen stays where it is; one that comes back opens where that step left it.
        returningPlans = if case .course(let id) = place.selection, let plans = entry.plans,
                            place.selection != previous.selection || place.tab != previous.tab { (id, plans) } else { nil }
        returningHome = place.selection == .home && previous.selection != .home ? entry.home : nil
        // Moving through the file's own pages keeps the reader as it is.
        if place.selection != previous.selection || place.tab != previous.tab { revealDestination() }
        selection = place.selection
        courseTabs = place.courseTabs
        folders = place.folders
        openTask = place.openTask
        selectedThread = place.thread
        // Messages with no conversation open is where the new message was being written.
        isWritingNewMessage = place.selection == .messages && place.thread == nil
            && model.account?.drafts.newMessage.hasContent == true
        searchTarget = place.searchTarget
        openedPlan = place.plan
        if returningPlans != nil { planOpenCount += 1 }
        expandedCourses = entry.expandedCourses
        if var file = place.file {
            var isGone = false
            // A replacement may have been saved after the tab was closed.
            if let url = model.account?.files.localFileURL(for: file.id) {
                if url != file.fileURL {
                    file.fileURL = url
                    file.openingID = nil
                    file.firstPDFPage = nil
                }
            } else if let loaded = model.reader.tabs.first(where: { $0.id == file.id && $0.fileURL != nil }),
                      loaded.fileURL != file.fileURL {
                let page = file.startPage
                let searchMatch = file.searchMatch
                file = loaded
                file.startPage = page ?? loaded.startPage
                file.searchMatch = searchMatch
            } else if file.fileURL == nil, let openingID = file.openingID, !model.reader.isOpeningFile(openingID) {
                // The download ended with no file after its tab was closed, so nothing would ever fill this one in.
                if let tab = model.reader.tabs.first(where: { $0.id == file.id }) { file = tab } else { isGone = true }
            }
            // The tab may already have been asked for this page once, before moving on from it.
            if file.startPage != nil, file.id == model.reader.item?.id { file.pageRequest = UUID() }
            if let url = file.fileURL, !FileManager.default.fileExists(atPath: url.path) { isGone = true }
            if isGone {
                model.reader.item = nil
                model.reader.isFull = false
            } else {
                model.reader.item = file
            }
        } else if model.reader.item != nil {
            // Hides the reader and keeps its tabs, so Forward brings the file back where it was.
            model.reader.item = nil
            model.reader.isFull = false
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
        // The open conversation stays, as in Apple's Messages. An unsent new message waits in the list.
        case .messages: isWritingNewMessage = false
        default: break
        }
    }

    private func reset() {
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

    /// Where Back or Forward puts a Plans list that was kept behind another tab, once.
    func takePlansReturn(courseId: Int) -> PlansPlace? {
        guard let returningPlans, returningPlans.courseId == courseId else { return nil }
        self.returningPlans = nil
        return returningPlans.place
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
