import AppKit
import Foundation
import LaerCore
import Observation

private struct SearchCoverage: Codable, Sendable {
    var hasPendingWork: Bool
    /// Missing in coverage saved by versions up to 0.1.10.
    var courses: Set<Int>?
}

private struct FolderSearchCursor: Codable, Sendable {
    struct Folder: Codable, Sendable {
        var id: Int?
        var context: String
    }
    var pending: [Folder]
    var visited: Set<Int> = []
}

/// One group of the JSON search index used up to 0.1.3, read once to seed the SQLite index.
private struct LegacySearchGroup: Codable, Sendable {
    var group: String
    var hits: [SearchHit]
}

struct OnlineSearchSummary {
    var total: Int
    var searched: Int
    var incomplete: Bool
    var error: String?
}

/// The files whose words search has not read, because they are not saved on this Mac.
struct UnsearchedFiles: Equatable {
    var byCourse: [Int: Set<String>] = [:]
    /// Counted once with the files, not for each typed letter.
    var everywhere = 0

    func count(in scope: SearchScope) -> Int {
        switch scope {
        case .everywhere: everywhere
        case .course(let id): byCourse[id]?.count ?? 0
        }
    }

    /// A file listed in two courses is one file.
    func count(in courses: [Course]) -> Int {
        courses.reduce(into: Set<String>()) { $0.formUnion(byCourse[$1.courseId] ?? []) }.count
    }
}

private struct SearchDocumentWork {
    var asset: LocalAsset
    var resource: Resource?
}

/// An account's local search index: what the crawl, screens and saved files put in it, the queries against it,
/// and the online search of the institution. Callers that wait for something first keep the object they had before,
/// so what they found is never put in the next account's index.
@MainActor
@Observable
final class AccountSearch {
    /// Nil until it is open, while it is rebuilt, and again once the account has left.
    var index: SearchDatabase?
    private(set) var indexFailed = false
    var coverageIncomplete = true
    /// Changes with what the index holds, so a query runs again.
    private(set) var revision = 0
    /// When the last full walk was done.
    private(set) var indexedAt: Date?
    /// The crawl is under way.
    private(set) var isIndexing = false
    private(set) var ocrIsRunning = false
    private(set) var ocrIsClearing = false
    private(set) var ocrPowerPaused = ProcessInfo.processInfo.isLowPowerModeEnabled

    /// The courses that have been read, in the last full walk or since.
    @ObservationIgnored private var indexedCourses: Set<Int> = []
    /// Also those that could not be read, which wait for the next refresh.
    @ObservationIgnored private var triedCourses: Set<Int> = []
    @ObservationIgnored private var onlineAnswers = OnlineSearchAnswers()
    @ObservationIgnored private(set) var opening: Task<Void, Never>?
    @ObservationIgnored private var crawl: Task<Void, Never>?
    @ObservationIgnored private(set) var documentWorker: Task<Void, Never>?
    @ObservationIgnored private var documentQueue: [String: SearchDocumentWork] = [:]
    @ObservationIgnored private var ocrBatch: Task<DocumentOCRBatch, Error>?
    @ObservationIgnored private var isClosed = false
    /// Counted, so a walk during which one failed is not called complete.
    @ObservationIgnored private var failedWrites = 0

    private let reads: AccountReads
    private var store: SnapshotStore { reads.store }
    private let files: AccountFiles
    private let content: CourseContent
    private var courses: AccountCourses { content.courses }
    private let tasks: AccountTasks

    init(reads: AccountReads, files: AccountFiles, content: CourseContent, tasks: AccountTasks) {
        self.reads = reads
        self.files = files
        self.content = content
        self.tasks = tasks
    }

    /// Opens the saved index behind what the person sees first.
    func open() {
        opening = Task(priority: .utility) {
            guard !Task.isCancelled else { return }
            await load()
            Perf.mark("startup search loaded")
        }
    }

    func stopWork() {
        opening?.cancel()
        crawl?.cancel()
        documentWorker?.cancel()
        ocrBatch?.cancel()
    }

    /// The account has left: no answer is shown, no request goes out and nothing opens the index again.
    func close() {
        isClosed = true
        stopWork()
        index = nil
    }

    func find(_ text: String, scope: SearchScope, kinds: Set<SearchKind>, fileExtension: String?, limit: Int = 60) async -> [SearchHit] {
        guard let index else { return [] }
        do {
            // Text of a copy since replaced is left out inside the search, so it takes no place under the limit.
            let versions = Dictionary(files.saved.values.map { ($0.id, $0.relativePath) }, uniquingKeysWith: { $1 })
            let matches = try await index.search(
                text, scope: scope,
                kinds: kinds, fileExtension: fileExtension, limit: limit,
                isCurrent: { versions[$0.resourceKey] == $0.version }
            )
            guard !Task.isCancelled, index === self.index else { return [] }
            return matches
        } catch is CancellationError {
            return []
        } catch {
            if index === self.index { indexFailed = true }
            return []
        }
    }

    /// The files search could look inside once they are saved, from the listings already indexed on this Mac.
    /// Nil when they could not be read.
    func unsearchedFiles(recognizesScans: Bool) async -> UnsearchedFiles? {
        guard let index else { return nil }
        // A picture's words are found only while text recognition is on.
        let formats = recognizesScans ? DocumentSearchText.formats.union(DocumentOCR.formats) : DocumentSearchText.formats
        guard let listed = try? await index.listedFiles(formats: formats),
              !Task.isCancelled, index === self.index else { return nil }
        var posted: [Int: [Resource]] = [:]
        for course in courses.all {
            let files = await store.savedPostFiles(courseId: course.courseId).files
            posted[course.courseId] = files.filter {
                !$0.isFolder && $0.elementId > 0 && SearchHit.fileExtension(of: $0.title).map(formats.contains) == true
            }
        }
        guard !Task.isCancelled, index === self.index else { return nil }
        let saved = Set(files.saved.values.map(\.id))
        var unsearched = UnsearchedFiles()
        for course in courses.all {
            // A plan's entry says less about a file than its folder's, so every listing must agree that it can be saved.
            let byKey = Dictionary(grouping: (listed[course.courseId] ?? []) + (posted[course.courseId] ?? []), by: \.id)
            let keys = byKey.filter { key, listings in !saved.contains(key) && listings.allSatisfy(files.canSaveOffline) }.keys
            if !keys.isEmpty { unsearched.byCourse[course.courseId] = Set(keys) }
        }
        unsearched.everywhere = unsearched.count(in: courses.all)
        return unsearched
    }

    func load() async {
        let coverage = await store.load(SearchCoverage.self, collection: "search-coverage")
        guard !Task.isCancelled else { return }
        do {
            let index = try await store.searchDatabase()
            let empty = try await index.count() == 0
            // Clear both completed and partial walks before any seed rows can hide the empty index.
            if empty {
                try await store.clearSearchMarkers(courseIds: courses.all.map(\.courseId))
            }
            guard !isClosed, !Task.isCancelled else { return }
            // Retry queries entered before the saved index was available, even if no rows change.
            if self.index !== index {
                self.index = index
                revision += 1
            }
            indexFailed = false
            indexedAt = !empty && coverage?.records.first?.hasPendingWork == false ? coverage?.lastSuccess : nil
            // An earlier version did not say which courses it had read, and one may have come since, so one walk settles it.
            indexedCourses = coverage?.records.first?.courses ?? []
            // Not the saved coverage: earlier versions called a finished index unfinished for its archived courses.
            coverageIncomplete = empty || coverage?.records.first?.hasPendingWork != false || hasUnindexedCourses
            // An upgrade from the JSON index keeps everything searchable offline until the first full refresh.
            if empty,
               let legacy = await store.load(LegacySearchGroup.self, collection: "search-index")?.records {
                for group in legacy {
                    await indexGroup(Self.legacyPrefix + group.group, hits: group.hits, complete: true)
                }
            }
            await indexGroup("courses", hits: courses.all.map(Self.courseHit), complete: false)
            await indexGroup("tasks", hits: tasks.all.map(Self.taskHit), complete: false)
            let saved = Array(files.saved.values)
            do {
                let pending = try await index.documentKeysNeedingIndex(saved, includeOCR: canRunOCR)
                guard index === self.index else { return }
                // A file re-saved while the check ran is already queued as its newer copy.
                for asset in saved where pending.contains(asset.id) && files.saved[asset.id] == asset {
                    queueDocument(asset, resource: nil)
                }
            } catch {
                if index === self.index { indexFailed = true }
            }
        } catch {
            indexFailed = true
        }
    }

    func rebuild() async {
        guard !isIndexing, !ocrIsClearing else { return }
        documentWorker?.cancel()
        ocrBatch?.cancel()
        documentWorker = nil
        documentQueue = [:]
        ocrBatch = nil
        ocrIsRunning = false
        index = nil
        indexedAt = nil
        coverageIncomplete = true
        do {
            try await store.removeSearchIndex(courseIds: courses.all.map(\.courseId))
            await load()
            await refreshIfStale()
        } catch {
            indexFailed = true
        }
    }

    func changeCoverage() async {
        indexedAt = nil
        coverageIncomplete = true
        await refreshIfStale()
    }

    /// The courses a walk reads now: the active ones, and the archived ones when the setting asks for them.
    private var searchedCourses: [Course] {
        asksForArchived ? courses.active + courses.archived : courses.active
    }

    private var asksForArchived: Bool { UserDefaults.standard.bool(forKey: Self.archivedPreference) }

    /// Without the whole list, a course missing from it may still be the student's.
    private var hasAllCourses: Bool { courses.state.isWhole }

    private var hasUnindexedCourses: Bool {
        !searchedCourses.allSatisfy { indexedCourses.contains($0.courseId) }
    }

    /// A course starred or gained since a finished walk is read now, not when the next walk is due.
    func indexNewCourses() {
        let known = indexedCourses.union(triedCourses)
        guard indexedAt != nil, !searchedCourses.allSatisfy({ known.contains($0.courseId) }) else { return }
        Task { await refreshIfStale(retriesUnread: false) }
    }

    private static let crawlInterval: TimeInterval = 6 * 60 * 60

    /// Indexed snapshots remain readable while this crawl refreshes collections independently.
    /// Its reads wait behind anything the person is looking at.
    /// `retriesUnread` also asks again for the courses that could not be read last time.
    func refreshIfStale(retriesUnread: Bool = true) async {
        guard !isIndexing, index != nil, reads.isReady else { return }
        // While the last full walk is fresh, only the courses it did not have are read.
        let onlyNew = indexedAt.map { Date().timeIntervalSince($0) < Self.crawlInterval } ?? false
        if onlyNew {
            guard hasUnindexedCourses else { return }
            coverageIncomplete = true
        }
        let known = !onlyNew ? [] : retriesUnread ? indexedCourses : indexedCourses.union(triedCourses)
        isIndexing = true
        let task = RequestLane.$current.withValue(.background) { Task { await walk(onlyNew: onlyNew, leavingOut: known) } }
        crawl = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Leaving the account cancels it, so no request goes out with the next account's sign-in.
    private func walk(onlyNew: Bool, leavingOut known: Set<Int>) async {
        defer { isIndexing = false }

        let includeArchived = asksForArchived
        let failedBefore = failedWrites
        let selected = searchedCourses.filter { !known.contains($0.courseId) }
        var read: Set<Int> = []
        /// The setting changed during this crawl, so another one starts for the courses it now asks for.
        func restartsForNewSetting() -> Bool {
            guard includeArchived != asksForArchived else { return false }
            isIndexing = false
            Task { await changeCoverage() }
            return true
        }
        for course in selected {
            guard !Task.isCancelled else { return }
            if restartsForNewSetting() { return }
            let id = course.courseId
            var complete = true
            do {
                let result = try await self.read(.plans(courseId: id))
                let indexed = await indexPlans(result, courseId: id)
                if !indexed || !result.isComplete { complete = false }
            } catch {
                complete = false
            }
            if !(await indexFolders(in: course)) { complete = false }
            let collection = SnapshotCollection.bulletins(courseId: id)
            do {
                let (result, saved) = try await reads.readAndCommit(collection, savePartial: false)
                if !(await readPostFiles(of: result.items)) { complete = false }
                let indexed = await indexBulletins(result.items, courseId: id, complete: result.isComplete)
                if !indexed || saved?.isSaved != true { complete = false }
            } catch {
                complete = false
            }
            if complete { read.insert(id) }
        }

        guard !Task.isCancelled else { return }
        // Without the whole course list, courses may be missing from the walk.
        var complete = read.count == selected.count && hasAllCourses
        if !onlyNew {
            if (try? await indexRecentThreads()) != true { complete = false }
            guard !Task.isCancelled else { return }
            do {
                let events = try await reads.fetch(.recentSearchEvents())
                let indexed = await indexEvents(events.items)
                if !indexed || !events.isComplete { complete = false }
            } catch {
                complete = false
            }
        }
        guard !Task.isCancelled, !restartsForNewSetting() else { return }
        if failedWrites != failedBefore { complete = false }
        if onlyNew {
            indexedCourses.formUnion(read)
            triedCourses.formUnion(selected.map(\.courseId))
        } else {
            indexedAt = complete ? Date() : nil
            indexedCourses = read
            triedCourses = Set(selected.map(\.courseId))
        }
        // Archived courses the person has not asked for are not still to come.
        coverageIncomplete = indexedAt == nil || hasUnindexedCourses
        if !onlyNew, complete, let index, (try? await index.removeGroups(prefix: Self.legacyPrefix)) != nil, index === self.index {
            revision += 1
        }
        guard !Task.isCancelled else { return }
        try? await store.save([SearchCoverage(hasPendingWork: indexedAt == nil, courses: indexedCourses)], collection: "search-coverage",
                              coverage: coverageIncomplete ? .incomplete : .complete, checkpoint: nil, at: indexedAt ?? Date())
        guard !Task.isCancelled, !restartsForNewSetting() else { return }
        // One may have been starred during this walk.
        isIndexing = false
        indexNewCourses()
    }

    /// Reads which files the posts have, so search can say which it has not looked inside. False when a read failed;
    /// a post the student may not open has nothing to look in.
    private func readPostFiles(of posts: [Bulletin]) async -> Bool {
        var complete = true
        for post in posts where (post.resourcesCount ?? 0) > 0 {
            guard !Task.isCancelled else { return false }
            let collection = SnapshotCollection.bulletinElements(bulletinId: post.id)
            // The files of an old post seldom change, and a post says how many it has.
            if let saved = await store.saved(collection), saved.coverage == .complete,
               saved.records.count == post.resourcesCount { continue }
            do {
                if !(try await read(collection)).isComplete { complete = false }
            } catch let error as APIError where error == .forbidden || error == .notFound {
                continue
            } catch {
                complete = false
            }
        }
        return complete
    }

    /// Returns the collection's complete saved records while they are fresh, else reads it and saves a
    /// complete result by the collection's own rules, as the screen that shows it would.
    private func read<Record>(
        _ collection: SnapshotCollection<Record>
    ) async throws -> PagedResult<Record> {
        if let saved = await store.saved(collection), saved.coverage == .complete, !saved.isDue() {
            return PagedResult(items: saved.records, isComplete: true)
        }
        let (result, saved) = try await reads.readAndCommit(collection, savePartial: false)
        // A read that is not kept offline leaves the crawl incomplete, so it runs again.
        if result.isComplete, saved?.isSaved != true {
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }

    /// Indexes a recent window, allowing for sites that return fewer threads than requested per page.
    private func indexRecentThreads() async throws -> Bool {
        var before: Int64?
        var seen: Set<Int> = []
        var threads: [MessageThread] = []
        var reachedWindow = true
        for _ in 0..<10 {
            try Task.checkCancellation()
            let page = try await reads.fetch(.searchConversationThreads(before: before))
            threads += page.items.filter { seen.insert($0.threadId).inserted }
            if page.isComplete { break }
            guard let next = MessageThread.nextConversationCursor(in: page.items, after: before) else {
                reachedWindow = false
                break
            }
            before = next
        }
        try Task.checkCancellation()
        let indexed = await indexThreads(PagedResult(items: threads, isComplete: reachedWindow))
        return indexed && reachedWindow
    }

    private func indexFolders(in course: Course) async -> Bool {
        let courseId = course.courseId
        let key = "search-folders-\(courseId)"
        let saved = await store.load(FolderSearchCursor.self, collection: key)
        if let saved, saved.coverage == .complete, Date().timeIntervalSince(saved.lastSuccess) < Self.crawlInterval { return true }
        var cursor = saved?.records.first ?? FolderSearchCursor(pending: [.init(id: nil, context: course.shortTitle)])
        // No folder is queued twice, and one that can't be read ends the walk, so it always comes to an end.
        while !cursor.pending.isEmpty {
            guard !Task.isCancelled else { return false }
            let folder = cursor.pending.removeFirst()
            func checkpoint() async throws {
                // The walk is over once nothing is left, so it says so only when what is gone has left the index too.
                if cursor.pending.isEmpty { try await removeFolders(ofCourse: courseId, exceptVisited: cursor.visited) }
                try await store.save(cursor.pending.isEmpty ? [] : [cursor], collection: key,
                                     coverage: cursor.pending.isEmpty ? .complete : .incomplete, checkpoint: nil, at: Date())
            }
            do {
                let result = try await read(.folder(courseId: courseId, folderId: folder.id))
                guard await indexFolder(result, courseId: courseId, folderId: folder.id, context: folder.context),
                      !Task.isCancelled else {
                    return false
                }
                var known = cursor.visited.union(cursor.pending.compactMap(\.id))
                if let id = folder.id { known.insert(id) }
                for child in result.items where child.isFolder && known.insert(child.elementId).inserted {
                    cursor.pending.append(.init(id: child.elementId, context: "\(folder.context) › \(child.title)"))
                }
                if result.isComplete {
                    if let id = folder.id { cursor.visited.insert(id) }
                } else {
                    cursor.pending.append(folder)
                }
                try await checkpoint()
                if !result.isComplete { return false }
            } catch let error as APIError where error == .forbidden || error == .notFound {
                // The student can't open this folder on the site either; the ones behind it they can.
                guard let id = folder.id, !Task.isCancelled else { return false }
                cursor.visited.insert(id)
                guard (try? await checkpoint()) != nil else { return false }
            } catch {
                // Keep its last successful hits, and let the next crawl start with the folders behind it.
                guard folder.id != nil, !Task.isCancelled else { return false }
                cursor.pending.append(folder)
                try? await checkpoint()
                return false
            }
        }
        return true
    }

    /// Searches up to 12 courses on the institution, three at a time. Results arrive per course, so the
    /// palette can merge them as they come. Repeated queries within a few minutes reuse their answers.
    func findOnline(
        _ text: String, courses targets: [Course], fileExtension: String?, onResults: ([SearchHit]) -> Void
    ) async -> OnlineSearchSummary {
        let capped = Array(targets.prefix(12))
        var summary = OnlineSearchSummary(total: targets.count, searched: 0, incomplete: capped.count < targets.count)
        let query = String(text.prefix(512))
        await withTaskGroup(of: (Course, Result<PagedResult<Resource>, any Error>, Bool).self) { group in
            var queue = capped[...]
            var running = 0
            var stopped = false
            while true {
                while !stopped, running < 3, let course = queue.popFirst() {
                    running += 1
                    let id = course.courseId
                    let cached = onlineAnswers.result(courseId: id, text: query)
                    group.addTask {
                        if let cached { return (course, .success(cached), true) }
                        return (course, await self.askOnline(query, courseId: id), false)
                    }
                }
                guard let (course, outcome, wasCached) = await group.next() else { break }
                running -= 1
                guard !Task.isCancelled, !isClosed else {
                    stopped = true
                    group.cancelAll()
                    continue
                }
                switch outcome {
                case .success(let result):
                    let id = course.courseId
                    if !wasCached { onlineAnswers.store(result, courseId: id, text: query) }
                    summary.searched += 1
                    if !result.isComplete { summary.incomplete = true }
                    onResults(result.items.compactMap { resource -> SearchHit? in
                        guard resource.courseId == nil || resource.courseId == id else { return nil }
                        let hit = Self.materialHit(resource, courseId: id, context: resource.path ?? course.shortTitle)
                        if let fileExtension, hit.fileExtension != fileExtension { return nil }
                        return hit
                    })
                case .failure(let error):
                    if error is CancellationError { continue }
                    summary.incomplete = true
                    if summary.error == nil { summary.error = reads.message(for: error) }
                    // A course that refuses search doesn't say anything about the others. Throttling, sign-out
                    // and offline do, so no further requests start.
                    if let api = error as? APIError, api == .forbidden || api == .notFound { continue }
                    stopped = true
                }
            }
        }
        return summary
    }

    private func askOnline(_ text: String, courseId: Int) async -> Result<PagedResult<Resource>, any Error> {
        do {
            return .success(try await reads.fetch(key: "course-search-\(UUID().uuidString)") { client in
                try await client.searchResources(courseId: courseId, text: text)
            })
        } catch {
            return .failure(error)
        }
    }

    private func name(ofCourse id: Int) -> String? { courses.all.first { $0.courseId == id }?.shortTitle }

    @discardableResult
    func indexPlans(_ result: PagedResult<PlanPreview>, courseId: Int) async -> Bool {
        guard !Task.isCancelled else { return false }
        let courseName = name(ofCourse: courseId)
        let courseTopics = content.topics[courseId] ?? []
        var hits: [SearchHit] = []
        for plan in result.items {
            let title = plan.name ?? "Plan"
            let context = [courseName, PlanTopics.displayName(of: plan, topics: courseTopics)].compactMap { $0 }
            let destination = SearchDestination.plan(courseId: courseId, planId: plan.planId)
            let description = plan.notePlainText.nonEmpty
            hits.append(SearchHit(
                id: "plan-\(courseId)-\(plan.planId)", kind: .plan, title: title,
                detail: (context + [description].compactMap { $0 }).joined(separator: " › "),
                courseId: courseId, date: plan.start, url: plan.url, destination: destination
            ))
            for element in plan.elements ?? [] where element.isFolder != true {
                let resource = Resource(planElement: element, courseId: courseId)
                var hit = Self.materialHit(resource, courseId: courseId, context: (context + [title]).joined(separator: " › "))
                if element.isResource == false { hit.isNoFile = true }
                hits.append(hit)
                if let asset = files.saved[resource.id] { queueDocument(asset, resource: resource) }
            }
        }
        return await indexGroup("plans-\(courseId)", hits: hits, complete: result.isComplete)
    }

    @discardableResult
    func indexFolder(_ result: PagedResult<Resource>, courseId: Int, folderId: Int?, context: String?) async -> Bool {
        guard !Task.isCancelled else { return false }
        let courseName = name(ofCourse: courseId)
        let hits = result.items.map { resource in
            Self.materialHit(resource, courseId: courseId, context: context ?? resource.path ?? courseName)
        }
        let indexed = await indexGroup(AppModel.folderKey(courseId: courseId, folderId: folderId), hits: hits, complete: result.isComplete)
        guard !Task.isCancelled else { return false }
        for item in result.items {
            guard let asset = files.saved[item.id], item.courseId == nil || item.courseId == courseId else { continue }
            var resource = item
            resource.courseId = courseId
            queueDocument(asset, resource: resource)
        }
        return indexed
    }

    private static func materialHit(_ resource: Resource, courseId: Int, context: String?) -> SearchHit {
        let target: SearchDestination? = resource.isFolder
            ? .folder(courseId: courseId, folderId: resource.elementId, title: resource.title)
            : nil
        return SearchHit(resource: resource, courseId: courseId, context: context, destination: target)
    }

    func savedThread(id: Int) async -> MessageThread? {
        let recent = await store.saved(.searchConversationThreads())
        let incomplete = await store.saved(.searchConversationThreads(incompleteWindow: true))
        if let incomplete, let lastSuccess = incomplete.lastSuccess, lastSuccess > (recent?.lastSuccess ?? .distantPast),
           let thread = incomplete.records.first(where: { $0.threadId == id }) {
            return thread
        }
        return recent?.records.first { $0.threadId == id }
    }

    private func indexThreads(_ result: PagedResult<MessageThread>) async -> Bool {
        let hits = result.items.map { thread in
            SearchHit(
                id: "thread-\(thread.threadId)", kind: .message,
                title: thread.name ?? thread.lastMessage?.createdByName ?? "Conversation",
                detail: PlainText.from(thread.lastMessage?.text ?? ""), date: thread.lastMessage?.created,
                destination: .thread(thread.threadId)
            )
        }
        let indexed = await indexGroup("messages", hits: hits, complete: false)
        guard !Task.isCancelled else { return false }
        // Partial hits still need a conversation to open. Keep their threads alongside the last successful window.
        let collection = SnapshotCollection.searchConversationThreads(incompleteWindow: !result.isComplete)
        _ = await store.commit(result, to: collection, at: Date())
        return indexed
    }

    @discardableResult
    func indexEvents(_ events: [CalendarEvent]) async -> Bool {
        let hits = events.map { event in
            var hit = SearchHit(
                id: "event-\(event.eventId)", kind: .event, title: event.title ?? "Event",
                detail: [event.displayLocation, event.eventDescription.map(PlainText.from)].compactMap { $0 }.joined(separator: " · "),
                courseId: event.courseId, date: event.fromDate, destination: .event(event.eventId)
            )
            var indexedEvent = event
            indexedEvent.eventDescription = nil
            hit.calendarEvent = indexedEvent
            return hit
        }
        return await indexGroup("events", hits: hits, complete: false)
    }

    /// `complete` says these are all the course's posts, so any other one was deleted.
    @discardableResult
    func indexBulletins(_ bulletins: [Bulletin], courseId: Int, complete: Bool) async -> Bool {
        let hits = bulletins.map { bulletin -> SearchHit in
            let text = PlainText.from(bulletin.text ?? "")
            // One line that reads on past a greeting on its own line ("Dear all,").
            let title = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(100))
            var hit = SearchHit(id: "announcement-\(courseId)-\(bulletin.bulletinId)", kind: .announcement,
                                title: title.isEmpty ? "Announcement" : title, detail: text, courseId: courseId,
                                date: bulletin.published, destination: .announcement(courseId: courseId, bulletinId: bulletin.bulletinId))
            // Always set, empty when unknown, so saved hits are told apart from the older joined form.
            hit.author = bulletin.publishedBy?.fullName ?? ""
            return hit
        }
        return await indexGroup("bulletins-\(courseId)", hits: hits, complete: complete)
    }

    static func courseHit(_ course: Course) -> SearchHit {
        SearchHit(id: "course-\(course.courseId)", kind: .course, title: course.shortTitle,
                  detail: course.title, courseId: course.courseId, url: course.url)
    }

    static func taskHit(_ task: StudyTask) -> SearchHit {
        SearchHit(id: "task-\(task.taskId)", kind: .task, title: task.title, detail: task.courseTitle,
                  courseId: task.courseId, date: task.deadline, url: task.url, destination: .task(task.taskId))
    }

    @discardableResult
    func indexGroup(_ group: String, hits: [SearchHit], complete: Bool) async -> Bool {
        guard let index else { return false }
        let known = Set(courses.all.map(\.courseId))
        let indexed = hasAllCourses ? hits.filter { $0.courseId.map(known.contains) ?? true } : hits
        do {
            let changed = try await index.update(group: group, hits: indexed, complete: complete)
            guard index === self.index else { return false }
            if changed { revision += 1 }
            return true
        } catch is CancellationError {
            return false
        } catch {
            await writeFailed(error, in: index)
            return false
        }
    }

    /// On a full disk the index still answers, and a rebuild would only lose what it holds. So it is not called broken:
    /// the next refresh walks everything again and adds what is missing.
    private func writeFailed(_ error: any Error, in index: SearchDatabase?) async {
        guard index === self.index else { return }
        guard (error as? SearchDatabaseError)?.leavesIndexReadable == true else {
            indexFailed = true
            return
        }
        failedWrites += 1
        coverageIncomplete = true
        guard indexedAt != nil else { return }
        indexedAt = nil
        // Deleting them needs no space, so the next launch knows as well.
        try? await store.clearSearchMarkers(courseIds: courses.all.map(\.courseId))
    }

    private func removeFolders(ofCourse id: Int, exceptVisited visited: Set<Int>) async throws {
        guard let index else { throw CancellationError() }
        do {
            if try await index.removeFolders(ofCourse: id, exceptVisited: visited), index === self.index { revision += 1 }
        } catch {
            if !(error is CancellationError) { await writeFailed(error, in: index) }
            throw error
        }
    }

    /// Indexes what a screen read and saved, even if the screen's task was cancelled, stopping only when the account leaves.
    func indexFreshRead(_ work: @escaping @MainActor () async -> Bool) async {
        guard index != nil else { return }
        if !Task.isCancelled {
            if await work() || !Task.isCancelled { return }
            guard index != nil else { return }
        }
        await Task { _ = await work() }.value
    }

    func retainCourses(_ ids: Set<Int>) async {
        guard let index else { return }
        do {
            try await index.retainCourses(ids)
            if index === self.index { revision += 1 }
        } catch {
            await writeFailed(error, in: index)
        }
    }

    static let ocrPreference = "LaerSearchOCR"
    static let archivedPreference = "LaerIndexArchivedCourses"
    private static let legacyPrefix = "legacy-"

    private var canRunOCR: Bool {
        !ocrIsClearing && !ocrPowerPaused && UserDefaults.standard.bool(forKey: Self.ocrPreference)
    }

    func updateOCR() {
        ocrPowerPaused = ProcessInfo.processInfo.isLowPowerModeEnabled
        if canRunOCR {
            for asset in files.saved.values where DocumentOCR.formats.contains(Self.format(of: asset)) {
                queueDocument(asset, resource: nil)
            }
        } else {
            ocrBatch?.cancel()
        }
    }

    /// `forgetHits` drops the recognized text that the window still shows or can go back to.
    func removeRecognizedText(forgetHits: () -> Void) async {
        guard let index, !ocrIsClearing else { return }
        ocrIsClearing = true
        forgetHits()
        UserDefaults.standard.set(false, forKey: Self.ocrPreference)
        ocrBatch?.cancel()
        let worker = documentWorker
        worker?.cancel()
        await worker?.value
        guard index === self.index else { return }
        do {
            try await index.removeRecognizedText()
            if index === self.index { revision += 1 }
        } catch {
            if index === self.index { indexFailed = true }
        }
        guard index === self.index else { return }
        ocrIsClearing = false
        for asset in files.saved.values { queueDocument(asset, resource: nil) }
    }

    private static func format(of asset: LocalAsset) -> String { (asset.relativePath as NSString).pathExtension.lowercased() }

    func queueDocument(_ asset: LocalAsset, resource: Resource?) {
        let format = Self.format(of: asset)
        let supportsOCR = canRunOCR && DocumentOCR.formats.contains(format)
        guard DocumentSearchText.formats.contains(format) || supportsOCR,
              let index else { return }
        let queued = documentQueue[asset.id]
        let queuedResource = queued?.asset == asset ? queued?.resource : nil
        documentQueue[asset.id] = SearchDocumentWork(asset: asset, resource: resource ?? queuedResource)
        guard documentWorker == nil else { return }
        documentWorker = Task(priority: .utility) {
            defer { if index === self.index { documentWorker = nil } }
            while !Task.isCancelled, index === self.index,
                  let key = documentQueue.keys.first, let work = documentQueue.removeValue(forKey: key) {
                do {
                    try await indexSavedDocument(work, index: index)
                } catch is CancellationError {
                    if Task.isCancelled { break }
                } catch {
                    await writeFailed(error, in: index)
                }
            }
        }
    }

    /// A saved copy is no longer on disk, so nothing in the index speaks of it.
    func forgetDocument(_ key: String) async {
        documentQueue[key] = nil
        let index = index
        do {
            try await index?.removeDocument(resourceKey: key)
            if index === self.index { revision += 1 }
        } catch {
            await writeFailed(error, in: index)
        }
    }

    private func isCurrentDocument(_ work: SearchDocumentWork, index: SearchDatabase) -> Bool {
        guard !Task.isCancelled, index === self.index, files.saved[work.asset.id] == work.asset else { return false }
        if let courseId = work.resource?.courseId ?? work.asset.courseId, hasAllCourses {
            return courses.all.contains(where: { $0.courseId == courseId })
        }
        return true
    }

    /// Waits for detached work, and cancels it with the caller.
    private static func finish<Value: Sendable>(_ work: Task<Value, any Error>) async throws -> Value {
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private func indexSavedDocument(_ work: SearchDocumentWork, index: SearchDatabase) async throws {
        let asset = work.asset
        let url = await files.store.fileURL(for: asset)
        guard isCurrentDocument(work, index: index) else { return }
        let hasEmbeddedIndex = try await index.hasDocument(resourceKey: asset.id, version: asset.relativePath)
        if !hasEmbeddedIndex {
            let result = try await Self.finish(Task.detached(priority: .utility) { try DocumentSearchText.extract(from: url) })
            guard isCurrentDocument(work, index: index) else { return }
            // Left unmarked, so the next launch tries again.
            if result == .notRead { return }
            let pages: [DocumentSearchPage]
            if case .readable(let extracted, _) = result { pages = extracted } else { pages = [] }
            try await index.replaceDocument(asset: asset, resource: work.resource, pages: pages)
            if index === self.index { revision += 1 }
        } else if let resource = work.resource {
            if try await index.enrichDocument(asset: asset, resource: resource),
               index === self.index { revision += 1 }
        }
        guard DocumentOCR.formats.contains(url.pathExtension.lowercased()), canRunOCR,
              let next = try await index.nextOCRPage(resourceKey: asset.id, version: asset.relativePath),
              isCurrentDocument(work, index: index) else { return }
        try await indexScannedPages(work, url: url, startingAt: next, index: index)
    }

    private func indexScannedPages(
        _ work: SearchDocumentWork, url: URL, startingAt page: Int, index: SearchDatabase
    ) async throws {
        guard canRunOCR else { return }
        let extraction = Task.detached(priority: .utility) { try DocumentOCR.read(from: url, startPage: page) }
        ocrBatch = extraction
        ocrIsRunning = true
        defer {
            if index === self.index {
                ocrBatch = nil
                ocrIsRunning = false
            }
        }
        let batch = try await Self.finish(extraction)
        guard canRunOCR, isCurrentDocument(work, index: index) else { return }
        try await index.appendOCRBatch(batch, asset: work.asset, resource: work.resource)
        guard isCurrentDocument(work, index: index) else { return }
        if !batch.pages.isEmpty { revision += 1 }
        if batch.nextPage != nil {
            // Yield between batches. Metadata searches and other saved documents get time on the executor.
            try await Task.sleep(for: .milliseconds(250))
            if isCurrentDocument(work, index: index),
               canRunOCR, documentQueue[work.asset.id] == nil {
                documentQueue[work.asset.id] = work
            }
        }
    }
}

/// The signed-in account's online answers, kept for five minutes, so retyping or returning to a query doesn't send it
/// to the institution again. Dropped with the account's other data.
private struct OnlineSearchAnswers {
    private struct Query: Hashable {
        let courseId: Int
        let text: String
    }

    private var entries: [Query: (at: Date, result: PagedResult<Resource>)] = [:]

    func result(courseId: Int, text: String) -> PagedResult<Resource>? {
        guard let entry = entries[Query(courseId: courseId, text: text.lowercased())],
              Date().timeIntervalSince(entry.at) < 5 * 60 else { return nil }
        return entry.result
    }

    mutating func store(_ result: PagedResult<Resource>, courseId: Int, text: String) {
        if entries.count > 200 { entries.removeAll() }
        entries[Query(courseId: courseId, text: text.lowercased())] = (Date(), result)
    }
}
