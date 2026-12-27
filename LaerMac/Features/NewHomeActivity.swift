import Foundation
import LaerCore
import Observation
import os

struct NewHomeNotification: Identifiable {
    enum Kind: String {
        case announcement, file, task, message

        static let homeFilters: [Self] = [.announcement, .message, .task]

        func filterSymbol(selected: Bool) -> String {
            switch self {
            case .announcement: selected ? Symbol.announcementsFilled : Symbol.announcements
            case .file: selected ? Symbol.materialFilled : Symbol.material
            case .task: Symbol.task
            case .message: selected ? Symbol.messageFilled : Symbol.message
            }
        }

        var emptyLabel: String {
            switch self {
            case .announcement: String(localized: "No updates")
            case .file: String(localized: "No files")
            case .task: String(localized: "Nothing due")
            case .message: String(localized: "No messages")
            }
        }

        var symbol: String {
            switch self {
            case .announcement: Symbol.announcements
            case .file: Symbol.material
            case .task: Symbol.task
            case .message: Symbol.message
            }
        }

        var label: String {
            switch self {
            case .announcement: String(localized: "Updates")
            case .file: String(localized: "Files")
            case .task: String(localized: "Tasks")
            case .message: String(localized: "Messages")
            }
        }
    }

    enum Destination {
        case update(CourseUpdate, courseId: Int)
        case site(ParityNotification)
        case task(StudyTask)
        case message(threadId: Int)
    }

    let id: String
    let kind: Kind
    let title: String
    let body: String
    var date: Date? = nil
    var deadline: Date? = nil
    var firstSeen: Date? = nil
    var courseId: Int? = nil
    var courseTitle: String? = nil
    var person: String? = nil
    var isUnread = false
    var siteReadID: String? = nil
    var destination: Destination? = nil
    var attachment: InstantMessage? = nil

    var appearsOnHome: Bool { Self.Kind.homeFilters.contains(kind) }

    static func displayedStacks(_ items: [Self], filter: Kind?, query: String) -> [Stack] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The open search field covers the filters, so a search looks through everything.
        let filter = query.isEmpty ? filter : nil
        let matches = items.filter {
            $0.appearsOnHome && (filter == nil || filter == $0.kind) && $0.matches(query)
        }
        return query.isEmpty ? stacks(matches) : matches.map { Stack(items: [$0]) }
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [title, body, courseTitle, person].compactMap { $0 }
            .contains { $0.localizedStandardContains(query) }
    }

    func arrival(now: Date, calendar: Calendar, locale: Locale) -> String? {
        guard let date else { return nil }
        return NewHomeDateStamp.label(date, now: now, calendar: calendar, locale: locale)
    }

    func due(now: Date, calendar: Calendar, locale: Locale) -> String? {
        guard let deadline else { return nil }
        return Self.dueLine(deadline, overdue: isOverdue(now: now), now: now, calendar: calendar, locale: locale)
    }

    /// "Overdue · Wed 23:59" or "Due 16 Dec 22:00": a deadline worded alike in the bell and the Calendar, overdue
    /// said and not only red.
    static func dueLine(_ deadline: Date, overdue: Bool, now: Date, calendar: Calendar, locale: Locale) -> String {
        let date = Self.deadline(deadline, now: now, calendar: calendar, locale: locale)
        return overdue ? String(localized: "Overdue · \(date)") : String(localized: "Due \(date)")
    }

    /// Unfinished work past its deadline, worded and marked red as the course's Updates show the same task.
    func isOverdue(now: Date) -> Bool {
        guard let deadline, deadline < now, case .task(let task)? = destination else { return false }
        return !task.isFinished
    }

    /// When a task is due, as Home and a course's Updates both show it: the weekday and time this week,
    /// otherwise the day, month and time, with the year only outside the current one.
    static func deadline(_ deadline: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(deadline, equalTo: now, toGranularity: .weekOfYear) {
            return deadline.formatted(style.weekday(.abbreviated).hour().minute())
        }
        let sameYear = calendar.isDate(deadline, equalTo: now, toGranularity: .year)
        let dayStyle = sameYear ? style.day().month(.abbreviated) : style.day().month(.abbreviated).year()
        return "\(deadline.formatted(dayStyle)) \(deadline.formatted(style.hour().minute()))"
    }

    /// What clearing it stores. An update's site notice is listed on its own while the updates cannot be read. A task's
    /// notice never is, and must not hide the task once its deadline, which is in its id, moves.
    fileprivate var settledIDs: Set<String> { Set([id, kind == .task ? nil : siteReadID].compactMap { $0 }) }

    struct Stack: Identifiable {
        let items: [NewHomeNotification]
        // The oldest row anchors this run when the newest row is cleared or another arrives.
        var id: String { items[items.count - 1].id }

        var label: String {
            let count = items.count - 1
            return switch items[0].kind {
            case .announcement: count == 1 ? String(localized: "1 more update") : String(localized: "\(count) more updates")
            case .file: count == 1 ? String(localized: "1 more file") : String(localized: "\(count) more files")
            case .task: count == 1 ? String(localized: "1 more task") : String(localized: "\(count) more tasks")
            case .message: count == 1 ? String(localized: "1 more message") : String(localized: "\(count) more messages")
            }
        }
    }

    /// The order stays chronological. An intervening kind or course starts a new stack.
    static func stacks(_ items: [Self]) -> [Stack] {
        var groups: [[Self]] = []
        for item in items {
            if let courseId = item.courseId, let previous = groups.last?.last,
               previous.courseId == courseId, previous.kind == item.kind {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }
        return groups.map { Stack(items: $0) }
    }
}

@MainActor
@Observable
final class NewHomeActivity {
    var selectedID: String?
    var filter: NewHomeNotification.Kind?
    var query = ""
    var searchIsOpen = false
    /// The search field holds keyboard focus (it is the window's first responder). It stays set after the search closes,
    /// until focus is back on the filters, so no view shows keyboard focus in between.
    private(set) var searchFieldIsEditing = false
    var openStacks: Set<String> = []
    var popoverIsOpen = false
    var isWide = false
    var focusList = 0

    /// The field gained or lost the keyboard. Losing it after the search closed is ignored; `searchFocusReturned` ends the hold.
    func searchFieldEditingChanged(_ editing: Bool) {
        if editing || searchIsOpen { searchFieldIsEditing = editing }
    }

    func searchFocusReturned() { searchFieldIsEditing = false }

    private(set) var hasLoaded = false
    private(set) var settled: Set<String> = []
    private(set) var undoIDs: Set<String> = []
    /// When the running Undo countdown ends. It lives here rather than in the list view, so closing the bell
    /// popover or leaving Home does not stop the clock and leave Undo armed for the next open.
    @ObservationIgnored private var undoDeadline: Date?
    private(set) var saveFailed = false
    /// Incremented once when a refresh increases the unread count; never on launch, settle or undo.
    private(set) var bellBounceCount = 0
    private var seen: Set<String> = []
    private var session: CollectionSession?
    @ObservationIgnored private var settledFileProtected = false
    @ObservationIgnored private var seenFileProtected = false
    @ObservationIgnored private(set) var isLoading = false
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var hasCompletedRefresh = false

    private var threads = HomeContent.messageThreads()
    private var siteNotifications = CollectionLoader<ParityNotification>(.notifications)
    @ObservationIgnored private var listMemo = Memo<ListSource, [NewHomeNotification]>()
    #if DEBUG
    /// How often the list was made anew, so a spec can check that drawing it again does not.
    @ObservationIgnored private(set) var listRenewals = 0
    #endif

    /// Everything the list is made from. Whatever `makeItems` reads belongs here, or a change to it would not show.
    private struct ListSource: Equatable {
        let session: CollectionSession
        let site: URL?
        /// An unnamed group is titled by a list of its people, put together as the region does.
        let locale: Locale
        let courses: [Course]
        let updates: [Int: [CourseUpdate]]
        let tasks: [StudyTask]
        let taskFirstSeen: [Int: Date]
        let notices: [ParityNotification]
        let threads: [MessageThread]
        /// A message's text is read in the background, and is empty until then.
        let previews: [String]
        let seen: Set<String>
        let settled: Set<String>
    }

    func visibleItems(in stacks: [NewHomeNotification.Stack]) -> [NewHomeNotification] {
        stacks.flatMap { stack in openStacks.contains(stack.id) ? stack.items : Array(stack.items.prefix(1)) }
    }

    static func cursor(_ current: String?, afterChangingVisibleIDsFrom before: [String], to after: [String]) -> String? {
        if let current, after.contains(current) { return current }
        let index = current.flatMap { before.firstIndex(of: $0) } ?? 0
        return after.isEmpty ? nil : after[min(index, after.count - 1)]
    }

    func loadProblem(in model: AppModel) -> String? {
        guard session?.matches(model) == true else { return nil }
        let states = [model.tasksState, threads.state, siteNotifications.state]
            + model.activeCourses.compactMap { model.updatesState[$0.id] }
        for state in states {
            if case .failed(let message) = state.phase { return message }
        }
        return states.contains(where: \.isIncomplete) ? String(localized: "Some notifications couldn’t be loaded.") : nil
    }

    func refreshOnActivation(using model: AppModel) async {
        guard case .ready = model.authState, session?.matches(model) == true, hasLoaded, !isLoading else { return }
        if let lastRefresh, lastRefresh.duration(to: .now) < .seconds(60) { return }
        await load(using: model, refreshing: true)
    }

    func load(using model: AppModel, refreshing: Bool = false) async {
        guard !Task.isCancelled else { return }
        let current = CollectionSession(model)
        if session == current, isLoading {
            // A refresh that arrives mid-load runs once after it, so no source is left stale.
            if refreshing { pendingRefresh = true }
            return
        }
        if session != current {
            self.session = current
            lastRefresh = nil
            hasCompletedRefresh = false
            threads = HomeContent.messageThreads()
            siteNotifications = CollectionLoader(.notifications)
            (settled, settledFileProtected) = savedIDs(at: model.homeActivityURL)
            (seen, seenFileProtected) = savedIDs(at: model.homeSeenActivityURL)
            undoIDs = []
            undoDeadline = nil
            saveFailed = false
            selectedID = nil
            openStacks = []
            filter = nil
            query = ""
            searchIsOpen = false
            searchFieldIsEditing = false
            hasLoaded = false
            bellBounceCount = 0
        }
        let unreadBefore = (refreshing && hasLoaded) ? unreadCount(in: model) : nil
        let hadCompletedRefresh = hasCompletedRefresh
        isLoading = true
        pendingRefresh = false
        if refreshing { lastRefresh = .now }
        defer { if session == current { isLoading = false } }
        async let updates: Void = model.loadActiveUpdates(refreshing: refreshing)
        async let tasks: Void = refreshing ? model.refreshTasks() : model.loadTasks()
        async let sites: Void = loadSiteNotifications(using: model, refreshing: refreshing)
        if ParityGate.messages {
            if refreshing { await threads.refresh(using: model) } else { await threads.load(using: model) }
        }
        await tasks
        await updates
        await sites
        if current.isCurrent(model) {
            hasLoaded = true
            // The first refresh after launch only catches the list up with the site, so it
            // sets the baseline; a rise counts once an earlier refresh has completed.
            if let unreadBefore, hadCompletedRefresh, unreadCount(in: model) > unreadBefore {
                bellBounceCount += 1
            }
            if refreshing { hasCompletedRefresh = true }
        }
        if pendingRefresh, session == current {
            isLoading = false
            await load(using: model, refreshing: true)
        }
    }

    /// Loads the posts of courses that arrived after the list loaded, as on a first launch, when the
    /// course list comes in after Home has appeared. Courses already loaded are not read again.
    func coursesChanged(using model: AppModel) async {
        guard session?.matches(model) == true else { return }
        await model.loadActiveUpdates()
    }

    func unreadCount(in model: AppModel) -> Int {
        items(in: model).count { $0.appearsOnHome && $0.isUnread }
    }

    /// "X added Y in Course" notices: a file (`LearningToolElement`) or any other resource whose
    /// link leads to the course's Resources. Teacher posts carry a light bulletin. The text is in the
    /// institution's language, so it is never read.
    static func isMaterialNotice(_ update: CourseUpdate) -> Bool {
        guard update.lightBulletin == nil else { return false }
        if update.elementType?.caseInsensitiveCompare("LearningToolElement") == .orderedSame { return true }
        guard let link = update.contentUrl, let path = URLComponents(string: link)?.path.lowercased() else { return false }
        return path == "/resources" || path.hasPrefix("/resources/")
    }

    /// "Sender to Group", or the name once when a unit posts to the group of its own name.
    static func messageTitle(sender: String, group: String) -> String {
        guard sender.compare(group, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame else { return sender }
        return String(localized: "\(sender) to \(group)")
    }

    /// The list, kept until something in it changes: reading every update's text takes too long to do on each drawing.
    func items(in model: AppModel) -> [NewHomeNotification] {
        guard let session, session.matches(model) else {
            listMemo = Memo()
            return []
        }
        let source = ListSource(
            session: session, site: model.site?.baseURL, locale: .current, courses: model.activeCourses, updates: model.updates,
            tasks: model.tasks, taskFirstSeen: model.homeTaskFirstSeen, notices: siteNotifications.records,
            threads: threads.records, previews: threads.records.map { RichTextCache.preview($0.lastMessage?.text ?? "") },
            seen: seen, settled: settled
        )
        return listMemo.value(for: source) { makeItems(in: model) }
    }

    private func makeItems(in model: AppModel) -> [NewHomeNotification] {
        #if DEBUG
        listRenewals += 1
        #endif
        let siteRecords = siteNotifications.records
        // Different posts can share a course link, so a match needs the same publication time too.
        // Index once by time, and claim each notice for the first update that matches it.
        var siteByPublished: [Date: [(offset: Int, urls: [URL])]] = [:]
        for (offset, notice) in siteRecords.enumerated() {
            guard let published = notice.published else { continue }
            siteByPublished[published, default: []].append((offset, [notice.url, notice.contentUrl].compactMap(model.absoluteURL)))
        }
        var matchedSite = Set<Int>()
        var shortTitles: [Int: String] = [:]
        let updates = model.recentAnnouncements(limit: Int.max).compactMap { course, update -> NewHomeNotification? in
            let shortTitle = shortTitles[course.id] ?? course.shortTitle
            shortTitles[course.id] = shortTitle
            let headline = update.text.map(PlainText.from)?.nonEmpty
            let details = update.lightBulletin?.text.map(PlainText.from)?.nonEmpty
            // A post's headline is the site's own "X posted in <full course title>"; name the
            // author and the course as the sidebar does instead.
            let author = update.publishedBy?.fullName?.trimmingCharacters(in: .whitespaces).nonEmpty
            let postTitle = details != nil ? author.map { String(localized: "\($0) in \(shortTitle)") } : nil
            guard let title = postTitle ?? headline ?? details else { return nil }
            let isMaterial = Self.isMaterialNotice(update)
            let id = "update/\(course.id)/\(update.id)"
            var siteNotification: ParityNotification?
            if let published = update.published, let candidates = siteByPublished[published] {
                let urls = [update.url, update.contentUrl].compactMap(model.absoluteURL)
                if let match = candidates.first(where: { !matchedSite.contains($0.offset) && $0.urls.contains(where: urls.contains) }) {
                    matchedSite.insert(match.offset)
                    siteNotification = siteRecords[match.offset]
                }
            }
            let notificationID = siteNotification.map { "notification/\($0.id)" }
            return NewHomeNotification(
                id: id, kind: isMaterial ? .file : .announcement, title: title,
                body: details == title ? "" : details ?? "", date: update.published,
                courseId: course.id, courseTitle: shortTitle,
                isUnread: siteNotification?.isRead == false && !seen.contains(notificationID ?? id) && !seen.contains(id),
                siteReadID: notificationID,
                destination: .update(update, courseId: course.id)
            )
        }
        let unmatchedNotifications = siteRecords.enumerated().filter { !matchedSite.contains($0.offset) }.map(\.element)
        let courses = Dictionary(model.activeCourses.map { ($0.id, $0.shortTitle) }, uniquingKeysWith: { first, _ in first })
        let eligibleTasks = model.tasks.filter { isEligible($0, courses: courses) }
        var taskNotifications: [Int: ParityNotification] = [:]
        let site = siteItems(unmatchedNotifications, tasks: eligibleTasks, taskNotifications: &taskNotifications, in: model)
        let personID: Int? = if case .ready(let person) = model.authState { person.personId } else { nil }
        let messages = threads.records.compactMap { thread -> NewHomeNotification? in
            guard let message = thread.lastMessage, message.createdBy != personID || personID == nil else { return nil }
            let id = "message/\(thread.id)/\(message.messageId)"
            let sender = message.createdByName?.nonEmpty ?? ThreadText.title(thread, me: personID)
            let isGroup = thread.name?.nonEmpty != nil || (thread.participants?.count ?? 0) > 2
            let title = isGroup ? Self.messageTitle(sender: sender, group: ThreadText.title(thread, me: personID)) : sender
            return NewHomeNotification(
                id: id, kind: .message, title: title, body: RichTextCache.preview(message.text ?? ""),
                date: message.created, person: sender, isUnread: thread.hasUnread && !seen.contains(id),
                destination: .message(threadId: thread.id),
                attachment: message.attachmentName?.nonEmpty != nil || message.attachmentUrl?.nonEmpty != nil ? message : nil
            )
        }
        let tasks = eligibleTasks.compactMap { task -> NewHomeNotification? in
            guard let deadline = realDate(task.deadline),
                  let courseId = task.courseId, let course = courses[courseId] else { return nil }
            let id = "task/\(task.id)/\(deadline.timeIntervalSinceReferenceDate)"
            let site = taskNotifications[task.id]
            let siteID = site.map { "notification/\($0.id)" }
            return NewHomeNotification(
                id: id, kind: .task,
                title: task.title, body: "", deadline: deadline, firstSeen: model.homeTaskFirstSeen[task.id],
                courseId: courseId, courseTitle: course,
                isUnread: site?.isRead == false && !seen.contains(id) && !seen.contains(siteID ?? id),
                siteReadID: siteID,
                destination: .task(task)
            )
        }
        return (updates + site + messages + tasks)
            .filter { settled.isDisjoint(with: $0.settledIDs) }
            .sorted { ($0.firstSeen ?? $0.date ?? .distantPast, $0.id)
                > ($1.firstSeen ?? $1.date ?? .distantPast, $1.id) }
    }

    private func loadSiteNotifications(using model: AppModel, refreshing: Bool) async {
        guard ParityGate.notifications else { return }
        if refreshing { await siteNotifications.refresh(using: model) } else { await siteNotifications.load(using: model) }
    }

    /// A task is on Home with a real due date, unfinished, in an active course.
    private func isEligible(_ task: StudyTask, courses: [Int: String]) -> Bool {
        realDate(task.deadline) != nil
            && !task.isFinished
            && task.courseId.map { courses[$0] != nil } == true
    }

    /// A task notification is the same thing as its task row, so it only lends that row its read state.
    private func siteItems(
        _ notifications: [ParityNotification], tasks: [StudyTask],
        taskNotifications: inout [Int: ParityNotification], in model: AppModel
    ) -> [NewHomeNotification] {
        notifications.compactMap { item in
            let urls = [item.url, item.contentUrl].compactMap(model.absoluteURL)
            let type = item.type?.lowercased() ?? ""
            // Assessment feedback is an update, not a task.
            let isFeedback = type.contains("assess") || type.contains("feedback")
            let kind: NewHomeNotification.Kind = if type.contains("file") { .file }
                else if !isFeedback, type.contains("task") || type.contains("assignment") { .task }
                else if type.contains("message") { .message }
                else { .announcement }
            if kind == .task {
                let task = tasks.first { task in
                    [task.url, task.contentUrl].compactMap(model.absoluteURL).contains(where: urls.contains)
                }
                if let task, taskNotifications[task.id] == nil { taskNotifications[task.id] = item }
                return nil
            }
            guard let title = item.text.map(PlainText.from)?.nonEmpty else { return nil }
            let id = "notification/\(item.id)"
            return NewHomeNotification(
                id: id, kind: kind, title: title, body: "", date: item.published,
                person: item.isAnonymous == true ? nil : item.publishedBy?.fullName,
                isUnread: item.isRead == false && !seen.contains(id), destination: .site(item)
            )
        }
    }

    func select(_ item: NewHomeNotification, using model: AppModel) {
        guard session?.matches(model) == true else { return }
        if selectedID == item.id {
            selectedID = nil
        } else {
            selectedID = item.id
            let updated = seen.union([item.id, item.siteReadID].compactMap { $0 })
            guard updated != seen else { return }
            guard !seenFileProtected else {
                saveFailed = true
                return
            }
            if save(updated, to: model.homeSeenActivityURL) { seen = updated }
        }
    }

    func settle(_ ids: Set<String>, using model: AppModel) {
        guard session?.matches(model) == true, !ids.isEmpty else { return }
        guard !settledFileProtected else {
            saveFailed = true
            return
        }
        let all = items(in: model).filter { ids.contains($0.id) }.reduce(into: ids) { $0.formUnion($1.settledIDs) }
        let updated = settled.union(all)
        guard save(updated, to: model.homeActivityURL) else { return }
        settled = updated
        undoIDs = all
        undoDeadline = nil
        if let selectedID, ids.contains(selectedID) { self.selectedID = nil }
    }

    func undo(using model: AppModel) {
        let updated = settled.subtracting(undoIDs)
        guard session?.matches(model) == true, !undoIDs.isEmpty, save(updated, to: model.homeActivityURL) else { return }
        settled = updated
        undoIDs = []
        undoDeadline = nil
    }

    func expireUndo() {
        undoIDs = []
        undoDeadline = nil
    }

    /// Starts the Undo countdown unless one is already running, and returns when it ends. A list that closes
    /// and opens again gets the deadline it started, not a fresh one.
    func startUndoCountdown(at now: Date, duration: TimeInterval) -> Date {
        if let undoDeadline { return undoDeadline }
        let deadline = now.addingTimeInterval(duration)
        undoDeadline = deadline
        return deadline
    }

    /// Hovering or focusing Undo holds the offer; the countdown restarts in full once the pointer or focus leaves.
    func pauseUndoCountdown() { undoDeadline = nil }

    /// Ends an Undo offer whose time ran out while no list was showing, before the reopened list draws it.
    func expireUndoIfDue(at now: Date) {
        if let undoDeadline, now >= undoDeadline { expireUndo() }
    }

    /// The saved ids, and whether the file must not be written over because what it holds is not known.
    private func savedIDs(at url: URL?) -> (ids: Set<String>, isProtected: Bool) {
        guard let url else { return ([], false) }
        do {
            return (try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url)), false)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ([], false)
        } catch {
            let log = Logger(subsystem: "app.laer.Laer", category: "home-notifications")
            guard error is DecodingError else {
                // A file that can't be read right now isn't known to be corrupt. Keep it and don't overwrite it.
                log.notice("load notification state failed (file read)")
                return ([], true)
            }
            log.notice("load notification state failed (decoding)")
            let preserved = url.appendingPathExtension("corrupt-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: url, to: preserved)
            } catch {
                log.notice("preserve notification state failed (file move)")
                return ([], true)
            }
            return ([], false)
        }
    }

    private func save(_ ids: Set<String>, to url: URL?) -> Bool {
        do {
            if let url {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(ids).write(to: url, options: .atomic)
            }
            saveFailed = false
            return true
        } catch {
            saveFailed = true
            return false
        }
    }
}

extension AppModel {
    fileprivate var homeActivityURL: URL? { accountFile("home.activity.json") }
    var homeTaskFirstSeenURL: URL? { accountFile("home.activity-task-first-seen.json") }
    fileprivate var homeSeenActivityURL: URL? { accountFile("home.activity-seen.json") }
}
