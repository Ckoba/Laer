import AppKit
import Foundation
import LaerCore

private struct SearchCoverage: Codable, Sendable {
    var hasPendingWork: Bool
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
    var active = 0

    func count(in scope: SearchScope) -> Int {
        switch scope {
        case .everywhere: everywhere
        case .activeCourses: active
        case .course(let id): byCourse[id]?.count ?? 0
        }
    }

    /// A file listed in two courses is one file.
    func count(in courses: [Course]) -> Int {
        courses.reduce(into: Set<String>()) { $0.formUnion(byCourse[$1.courseId] ?? []) }.count
    }
}

struct SearchDocumentWork {
    var asset: LocalAsset
    var resource: Resource?
}

/// The local search index: what the crawl, screens and saved files put in it, the queries against it,
/// and the online search of the institution.
extension AppModel {
    func search(_ text: String, scope: SearchScope, kinds: Set<SearchKind>, fileExtension: String?, limit: Int = 60) async -> [SearchHit] {
        guard let index = searchIndex, let store = snapshots else { return [] }
        do {
            // Text of a copy since replaced is left out inside the search, so it takes no place under the limit.
            let versions = Dictionary(savedAssets.values.map { ($0.id, $0.relativePath) }, uniquingKeysWith: { $1 })
            let matches = try await index.search(
                text, scope: scope, activeCourseIds: Set(activeCourses.map(\.courseId)),
                kinds: kinds, fileExtension: fileExtension, limit: limit,
                isCurrent: { versions[$0.resourceKey] == $0.version }
            )
            guard !Task.isCancelled, store === snapshots, index === searchIndex else { return [] }
            return matches
        } catch is CancellationError {
            return []
        } catch {
            if store === snapshots { searchIndexFailed = true }
            return []
        }
    }

    /// The files search could look inside once they are saved, from the listings already indexed on this Mac.
    /// Nil when they could not be read.
    func unsearchedFiles(recognizesScans: Bool) async -> UnsearchedFiles? {
        guard let index = searchIndex else { return nil }
        // A picture's words are found only while text recognition is on.
        let formats = recognizesScans ? DocumentSearchText.formats.union(DocumentOCR.formats) : DocumentSearchText.formats
        guard let listed = try? await index.listedFiles(formats: formats),
              !Task.isCancelled, index === searchIndex else { return nil }
        let saved = Set(savedAssets.values.map(\.id))
        var files = UnsearchedFiles()
        for course in courses {
            // A plan's entry says less about a file than its folder's, so every listing must agree that it can be saved.
            let byKey = Dictionary(grouping: listed[course.courseId] ?? [], by: \.id)
            let keys = byKey.filter { key, listings in !saved.contains(key) && listings.allSatisfy(canSaveOffline) }.keys
            if !keys.isEmpty { files.byCourse[course.courseId] = Set(keys) }
        }
        files.everywhere = files.count(in: courses)
        files.active = files.count(in: activeCourses)
        return files
    }

    func loadSearchIndex() async {
        guard let store = snapshots else { return }
        let coverage = await store.load(SearchCoverage.self, collection: "search-coverage")
        guard store === snapshots, !Task.isCancelled else { return }
        do {
            let index = try await store.searchDatabase()
            let empty = try await index.count() == 0
            // Clear both completed and partial walks before any seed rows can hide the empty index.
            if empty {
                try await store.clearSearchMarkers(courseIds: courses.map(\.courseId))
            }
            guard store === snapshots, !Task.isCancelled else { return }
            // Retry queries entered before the saved index was available, even if no rows change.
            if searchIndex !== index {
                searchIndex = index
                searchRevision += 1
            }
            searchIndexFailed = false
            searchIndexedAt = !empty && coverage?.records.first?.hasPendingWork == false ? coverage?.lastSuccess : nil
            // Not the saved coverage: earlier versions called a finished index unfinished for its archived courses.
            searchCoverageIncomplete = empty || coverage?.records.first?.hasPendingWork != false
            // An upgrade from the JSON index keeps everything searchable offline until the first full refresh.
            if empty,
               let legacy = await store.load(LegacySearchGroup.self, collection: "search-index")?.records {
                for group in legacy {
                    await indexSearchGroup(Self.legacySearchPrefix + group.group, hits: group.hits, complete: true, store: store)
                }
            }
            await indexSearchGroup("courses", hits: courses.map(Self.courseSearchHit), complete: false, store: store)
            await indexSearchGroup("tasks", hits: tasks.map(Self.taskSearchHit), complete: false, store: store)
            guard store === snapshots else { return }
            let saved = Array(savedAssets.values)
            do {
                let pending = try await index.documentKeysNeedingIndex(saved, includeOCR: canRunSearchOCR)
                guard store === snapshots, index === searchIndex else { return }
                // A file re-saved while the check ran is already queued as its newer copy.
                for asset in saved where pending.contains(asset.id) && savedAssets[asset.id] == asset {
                    queueDocumentSearch(asset, resource: nil)
                }
            } catch {
                if store === snapshots, index === searchIndex { searchIndexFailed = true }
            }
        } catch {
            if store === snapshots { searchIndexFailed = true }
        }
    }

    func rebuildSearchIndex() async {
        guard let store = snapshots, !isIndexing, !searchOCRIsClearing else { return }
        searchDocumentWorker?.cancel()
        searchOCRBatch?.cancel()
        searchDocumentWorker = nil
        searchDocumentQueue = [:]
        searchOCRBatch = nil
        searchOCRIsRunning = false
        searchIndex = nil
        searchIndexedAt = nil
        searchCoverageIncomplete = true
        do {
            try await store.removeSearchIndex(courseIds: courses.map(\.courseId))
            guard store === snapshots else { return }
            await loadSearchIndex()
            await refreshSearchIndexIfStale()
        } catch {
            if store === snapshots { searchIndexFailed = true }
        }
    }

    func changeSearchCoverage() async {
        searchIndexedAt = nil
        searchCoverageIncomplete = true
        await refreshSearchIndexIfStale()
    }

    private static let searchCrawlInterval: TimeInterval = 6 * 60 * 60

    /// Indexed snapshots remain readable while this crawl refreshes collections independently.
    /// Its reads wait behind anything the person is looking at.
    func refreshSearchIndexIfStale() async {
        await RequestLane.$current.withValue(.background) { await crawlSearchIndexIfStale() }
    }

    private func crawlSearchIndexIfStale() async {
        let session = CollectionSession(self)
        guard !isIndexing, let store = session.store, searchIndex != nil, case .ready = authState else { return }
        if let last = searchIndexedAt, Date().timeIntervalSince(last) < Self.searchCrawlInterval { return }
        isIndexing = true
        defer { if store === snapshots { isIndexing = false } }

        let includeArchived = UserDefaults.standard.bool(forKey: "LaerIndexArchivedCourses")
        let selected = includeArchived ? activeCourses + archivedCourses : activeCourses
        /// The setting changed during this crawl, so another one starts for the courses it now asks for.
        func restartsForNewSetting() -> Bool {
            guard includeArchived != UserDefaults.standard.bool(forKey: "LaerIndexArchivedCourses") else { return false }
            isIndexing = false
            Task { await changeSearchCoverage() }
            return true
        }
        var complete = true
        for course in selected {
            guard session.isCurrent(self) else { return }
            if restartsForNewSetting() { return }
            let id = course.courseId
            do {
                let result = try await searchCollection(.plans(courseId: id), session: session)
                let indexed = await indexPlans(result, courseId: id, store: store)
                if !indexed || !result.isComplete { complete = false }
            } catch {
                complete = false
            }
            if !(await indexFolders(in: course, session: session)) { complete = false }
            if ParityGate.bulletins {
                let collection = SnapshotCollection.bulletins(courseId: id)
                do {
                    let (result, saved) = try await readAndCommit(collection, session: session, savePartial: false)
                    let indexed = await indexBulletins(result.items, courseId: id, complete: result.isComplete, store: store)
                    if !indexed || saved?.isSaved != true { complete = false }
                } catch {
                    complete = false
                }
            }
        }

        guard session.isCurrent(self) else { return }
        if ParityGate.messages {
            do {
                if !(try await indexRecentThreads(session: session, store: store)) { complete = false }
            } catch {
                complete = false
            }
        }
        if ParityGate.personalCalendar {
            guard session.isCurrent(self) else { return }
            do {
                let events = try await fetch(.recentSearchEvents())
                let indexed = await indexEvents(events.items, store: store)
                if !indexed || !events.isComplete { complete = false }
            } catch {
                complete = false
            }
        }
        guard session.isCurrent(self), !restartsForNewSetting() else { return }
        // Archived courses the person has not asked for are not still to come.
        searchCoverageIncomplete = !complete
        searchIndexedAt = complete ? Date() : nil
        if complete, let index = searchIndex, (try? await index.removeGroups(prefix: Self.legacySearchPrefix)) != nil,
           session.isCurrent(self), index === searchIndex {
            searchRevision += 1
        }
        guard session.isCurrent(self) else { return }
        try? await store.save([SearchCoverage(hasPendingWork: !complete)], collection: "search-coverage",
                              coverage: searchCoverageIncomplete ? .incomplete : .complete, checkpoint: nil, at: Date())
        guard session.isCurrent(self) else { return }
        _ = restartsForNewSetting()
    }

    /// Returns the collection's complete saved records while they are fresh, else reads it and saves a
    /// complete result by the collection's own rules, as the screen that shows it would.
    private func searchCollection<Record>(
        _ collection: SnapshotCollection<Record>, session: CollectionSession
    ) async throws -> PagedResult<Record> {
        guard session.isCurrent(self) else { throw RefreshError.staleGeneration }
        if let saved = await session.store?.saved(collection), saved.coverage == .complete, !saved.isDue() {
            guard session.isCurrent(self) else { throw RefreshError.staleGeneration }
            return PagedResult(items: saved.records, isComplete: true)
        }
        let (result, saved) = try await readAndCommit(collection, session: session, savePartial: false)
        // A read that is not kept offline leaves the crawl incomplete, so it runs again.
        if result.isComplete, saved?.isSaved != true {
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }

    /// Indexes a recent window, allowing for sites that return fewer threads than requested per page.
    private func indexRecentThreads(session: CollectionSession, store: SnapshotStore) async throws -> Bool {
        var before: Int64?
        var seen: Set<Int> = []
        var threads: [MessageThread] = []
        var reachedWindow = true
        for _ in 0..<10 {
            guard session.isCurrent(self) else { throw RefreshError.staleGeneration }
            let page = try await fetch(.searchConversationThreads(before: before))
            threads += page.items.filter { seen.insert($0.threadId).inserted }
            if page.isComplete { break }
            guard let next = MessageThread.nextConversationCursor(in: page.items, after: before) else {
                reachedWindow = false
                break
            }
            before = next
        }
        guard session.isCurrent(self) else { throw RefreshError.staleGeneration }
        let indexed = await indexThreads(PagedResult(items: threads, isComplete: reachedWindow), store: store)
        return indexed && reachedWindow
    }

    private func indexFolders(in course: Course, session: CollectionSession) async -> Bool {
        guard session.isCurrent(self), let store = session.store else { return false }
        let courseId = course.courseId
        let key = "search-folders-\(courseId)"
        let saved = await store.load(FolderSearchCursor.self, collection: key)
        guard session.isCurrent(self) else { return false }
        if let saved, saved.coverage == .complete, Date().timeIntervalSince(saved.lastSuccess) < Self.searchCrawlInterval { return true }
        var cursor = saved?.records.first ?? FolderSearchCursor(pending: [.init(id: nil, context: course.shortTitle)])
        for _ in 0..<24 {
            guard session.isCurrent(self) else { return false }
            guard !cursor.pending.isEmpty else { return true }
            let folder = cursor.pending.removeFirst()
            func checkpoint() async throws {
                try await store.save(cursor.pending.isEmpty ? [] : [cursor], collection: key,
                                     coverage: cursor.pending.isEmpty ? .complete : .incomplete, checkpoint: nil, at: Date())
            }
            do {
                let result = try await searchCollection(.folder(courseId: courseId, folderId: folder.id), session: session)
                guard await indexFolder(result, courseId: courseId, folderId: folder.id, context: folder.context, store: store),
                      session.isCurrent(self) else {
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
                guard let id = folder.id, session.isCurrent(self) else { return false }
                cursor.visited.insert(id)
                guard (try? await checkpoint()) != nil else { return false }
            } catch {
                // Keep its last successful hits, and let the next crawl start with the folders behind it.
                guard folder.id != nil, session.isCurrent(self) else { return false }
                cursor.pending.append(folder)
                try? await checkpoint()
                return false
            }
        }
        return cursor.pending.isEmpty
    }

    /// Searches up to 12 courses on the institution, three at a time. Results arrive per course, so the
    /// palette can merge them as they come. Repeated queries within a few minutes reuse their answers.
    func onlineSearch(
        _ text: String, courses targets: [Course], fileExtension: String?, onResults: ([SearchHit]) -> Void
    ) async -> OnlineSearchSummary {
        let capped = Array(targets.prefix(12))
        var summary = OnlineSearchSummary(total: targets.count, searched: 0, incomplete: capped.count < targets.count)
        guard let store = snapshots else { return summary }
        let query = String(text.prefix(512))
        await withTaskGroup(of: (Course, Result<PagedResult<Resource>, any Error>, Bool).self) { group in
            var queue = capped[...]
            var running = 0
            var stopped = false
            while true {
                while !stopped, running < 3, let course = queue.popFirst() {
                    running += 1
                    let id = course.courseId
                    let cached = onlineSearchAnswers.result(courseId: id, text: query)
                    group.addTask {
                        if let cached { return (course, .success(cached), true) }
                        do {
                            let result = try await self.fetch(key: "course-search-\(UUID().uuidString)") { client in
                                try await client.searchResources(courseId: id, text: query)
                            }
                            return (course, .success(result), false)
                        } catch {
                            return (course, .failure(error), false)
                        }
                    }
                }
                guard let (course, outcome, wasCached) = await group.next() else { break }
                running -= 1
                guard !Task.isCancelled, store === snapshots else {
                    stopped = true
                    group.cancelAll()
                    continue
                }
                switch outcome {
                case .success(let result):
                    let id = course.courseId
                    if !wasCached { onlineSearchAnswers.store(result, courseId: id, text: query) }
                    summary.searched += 1
                    if !result.isComplete { summary.incomplete = true }
                    onResults(result.items.compactMap { resource -> SearchHit? in
                        guard resource.courseId == nil || resource.courseId == id else { return nil }
                        let hit = Self.materialSearchHit(resource, courseId: id, context: resource.path ?? course.shortTitle)
                        if let fileExtension, hit.fileExtension != fileExtension { return nil }
                        return hit
                    })
                case .failure(let error):
                    if error is CancellationError { continue }
                    summary.incomplete = true
                    if summary.error == nil { summary.error = message(for: error) }
                    // A course that refuses search doesn't say anything about the others. Throttling, sign-out
                    // and offline do, so no further requests start.
                    if let api = error as? APIError, api == .forbidden || api == .notFound { continue }
                    stopped = true
                }
            }
        }
        return summary
    }

    @discardableResult
    func indexPlans(_ result: PagedResult<PlanPreview>, courseId: Int, store: SnapshotStore?) async -> Bool {
        guard let store, store === snapshots, !Task.isCancelled else { return false }
        let courseName = courses.first(where: { $0.courseId == courseId })?.shortTitle
        let courseTopics = topics[courseId] ?? []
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
                hits.append(Self.materialSearchHit(resource, courseId: courseId, context: (context + [title]).joined(separator: " › ")))
                if let asset = savedAssets[resource.id] { queueDocumentSearch(asset, resource: resource) }
            }
        }
        return await indexSearchGroup("plans-\(courseId)", hits: hits, complete: result.isComplete, store: store)
    }

    @discardableResult
    func indexFolder(_ result: PagedResult<Resource>, courseId: Int, folderId: Int?, context: String?, store: SnapshotStore?) async -> Bool {
        guard let store, store === snapshots, !Task.isCancelled else { return false }
        let courseName = courses.first(where: { $0.courseId == courseId })?.shortTitle
        let hits = result.items.map { resource in
            Self.materialSearchHit(resource, courseId: courseId, context: context ?? resource.path ?? courseName)
        }
        let indexed = await indexSearchGroup(Self.folderKey(courseId: courseId, folderId: folderId), hits: hits, complete: result.isComplete, store: store)
        guard store === snapshots, !Task.isCancelled else { return false }
        for item in result.items {
            guard let asset = savedAssets[item.id], item.courseId == nil || item.courseId == courseId else { continue }
            var resource = item
            resource.courseId = courseId
            queueDocumentSearch(asset, resource: resource)
        }
        return indexed
    }

    private static func materialSearchHit(_ resource: Resource, courseId: Int, context: String?) -> SearchHit {
        let target: SearchDestination? = resource.isFolder
            ? .folder(courseId: courseId, folderId: resource.elementId, title: resource.title)
            : nil
        return SearchHit(resource: resource, courseId: courseId, context: context, destination: target)
    }

    func savedSearchThread(id: Int, session: CollectionSession) async -> MessageThread? {
        guard let store = session.store else { return nil }
        let recent = await store.saved(.searchConversationThreads())
        let incomplete = await store.saved(.searchConversationThreads(incompleteWindow: true))
        guard session.isCurrent(self) else { return nil }
        if let incomplete, let lastSuccess = incomplete.lastSuccess, lastSuccess > (recent?.lastSuccess ?? .distantPast),
           let thread = incomplete.records.first(where: { $0.threadId == id }) {
            return thread
        }
        return recent?.records.first { $0.threadId == id }
    }

    private func indexThreads(_ result: PagedResult<MessageThread>, store: SnapshotStore) async -> Bool {
        let hits = result.items.map { thread in
            SearchHit(
                id: "thread-\(thread.threadId)", kind: .message,
                title: thread.name ?? thread.lastMessage?.createdByName ?? "Conversation",
                detail: PlainText.from(thread.lastMessage?.text ?? ""), date: thread.lastMessage?.created,
                destination: .thread(thread.threadId)
            )
        }
        let indexed = await indexSearchGroup("messages", hits: hits, complete: false, store: store)
        guard !Task.isCancelled, store === snapshots else { return false }
        // Partial hits still need a conversation to open. Keep their threads alongside the last successful window.
        let collection = SnapshotCollection.searchConversationThreads(incompleteWindow: !result.isComplete)
        _ = await store.commit(result, to: collection, at: Date())
        return indexed
    }

    @discardableResult
    func indexEvents(_ events: [CalendarEvent], store: SnapshotStore?) async -> Bool {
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
        return await indexSearchGroup("events", hits: hits, complete: false, store: store)
    }

    /// `complete` says these are all the course's posts, so any other one was deleted.
    @discardableResult
    func indexBulletins(_ bulletins: [Bulletin], courseId: Int, complete: Bool, store: SnapshotStore?) async -> Bool {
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
        return await indexSearchGroup("bulletins-\(courseId)", hits: hits, complete: complete, store: store)
    }

    static func courseSearchHit(_ course: Course) -> SearchHit {
        SearchHit(id: "course-\(course.courseId)", kind: .course, title: course.shortTitle,
                  detail: course.title, courseId: course.courseId, url: course.url)
    }

    static func taskSearchHit(_ task: StudyTask) -> SearchHit {
        SearchHit(id: "task-\(task.taskId)", kind: .task, title: task.title, detail: task.courseTitle,
                  courseId: task.courseId, date: task.deadline, url: task.url, destination: .task(task.taskId))
    }

    @discardableResult
    func indexSearchGroup(_ group: String, hits: [SearchHit], complete: Bool, store: SnapshotStore?) async -> Bool {
        guard let store, store === snapshots, let index = searchIndex else { return false }
        let known = Set(courses.map(\.courseId))
        let indexed = coursesState.lastSuccess == nil || coursesState.isIncomplete ? hits : hits.filter { hit in
            hit.courseId.map(known.contains) ?? true
        }
        do {
            let changed = try await index.update(group: group, hits: indexed, complete: complete)
            guard store === snapshots, index === searchIndex else { return false }
            if changed { searchRevision += 1 }
            return true
        } catch is CancellationError {
            return false
        } catch {
            if store === snapshots, index === searchIndex { searchIndexFailed = true }
            return false
        }
    }

    func retainSearchCourses(_ ids: Set<Int>, store: SnapshotStore?) async {
        guard let store, store === snapshots, let index = searchIndex else { return }
        do {
            try await index.retainCourses(ids)
            if store === snapshots, index === searchIndex { searchRevision += 1 }
        } catch {
            if store === snapshots, index === searchIndex { searchIndexFailed = true }
        }
    }

    static let searchOCRPreference = "LaerSearchOCR"
    private static let legacySearchPrefix = "legacy-"

    private var canRunSearchOCR: Bool {
        !searchOCRIsClearing && !searchOCRPowerPaused && UserDefaults.standard.bool(forKey: Self.searchOCRPreference)
    }

    func updateSearchOCR() {
        searchOCRPowerPaused = ProcessInfo.processInfo.isLowPowerModeEnabled
        if canRunSearchOCR {
            for asset in savedAssets.values where DocumentOCR.formats.contains((asset.relativePath as NSString).pathExtension.lowercased()) {
                queueDocumentSearch(asset, resource: nil)
            }
        } else {
            searchOCRBatch?.cancel()
        }
    }

    func removeRecognizedSearchText() async {
        guard let index = searchIndex, !searchOCRIsClearing else { return }
        searchOCRIsClearing = true
        navigation.forgetRecognizedText()
        UserDefaults.standard.set(false, forKey: Self.searchOCRPreference)
        searchOCRBatch?.cancel()
        let worker = searchDocumentWorker
        worker?.cancel()
        await worker?.value
        guard index === searchIndex else { return }
        do {
            try await index.removeRecognizedText()
            if index === searchIndex { searchRevision += 1 }
        } catch {
            if index === searchIndex { searchIndexFailed = true }
        }
        guard index === searchIndex else { return }
        searchOCRIsClearing = false
        for asset in savedAssets.values { queueDocumentSearch(asset, resource: nil) }
    }

    func queueDocumentSearch(_ asset: LocalAsset, resource: Resource?) {
        let format = (asset.relativePath as NSString).pathExtension.lowercased()
        let supportsOCR = canRunSearchOCR && DocumentOCR.formats.contains(format)
        guard DocumentSearchText.formats.contains(format) || supportsOCR,
              let index = searchIndex, let downloads else { return }
        let queued = searchDocumentQueue[asset.id]
        let queuedResource = queued?.asset == asset ? queued?.resource : nil
        searchDocumentQueue[asset.id] = SearchDocumentWork(asset: asset, resource: resource ?? queuedResource)
        guard searchDocumentWorker == nil else { return }
        searchDocumentWorker = Task(priority: .utility) {
            defer {
                if index === searchIndex, downloads === self.downloads { searchDocumentWorker = nil }
            }
            while !Task.isCancelled, index === searchIndex, downloads === self.downloads,
                  let key = searchDocumentQueue.keys.first, let work = searchDocumentQueue.removeValue(forKey: key) {
                do {
                    try await indexSavedDocument(work, index: index, downloads: downloads)
                } catch is CancellationError {
                    if Task.isCancelled { break }
                } catch {
                    if index === searchIndex { searchIndexFailed = true }
                }
            }
        }
    }

    private func isCurrentSearchDocument(_ work: SearchDocumentWork, index: SearchDatabase, downloads: DownloadStore) -> Bool {
        guard !Task.isCancelled, index === searchIndex, downloads === self.downloads,
              savedAssets[work.asset.id] == work.asset else { return false }
        if let courseId = work.resource?.courseId ?? work.asset.courseId, coursesState.lastSuccess != nil, !coursesState.isIncomplete {
            return courses.contains(where: { $0.courseId == courseId })
        }
        return true
    }

    private func indexSavedDocument(_ work: SearchDocumentWork, index: SearchDatabase, downloads: DownloadStore) async throws {
        let asset = work.asset
        let url = await downloads.fileURL(for: asset)
        guard isCurrentSearchDocument(work, index: index, downloads: downloads) else { return }
        let hasEmbeddedIndex = try await index.hasDocument(resourceKey: asset.id, version: asset.relativePath)
        if !hasEmbeddedIndex {
            let extraction = Task.detached(priority: .utility) { try DocumentSearchText.extract(from: url) }
            let result = try await withTaskCancellationHandler {
                try await extraction.value
            } onCancel: {
                extraction.cancel()
            }
            guard isCurrentSearchDocument(work, index: index, downloads: downloads) else { return }
            let pages: [DocumentSearchPage]
            if case .readable(let extracted, _) = result { pages = extracted } else { pages = [] }
            try await index.replaceDocument(asset: asset, resource: work.resource, pages: pages)
            if index === searchIndex { searchRevision += 1 }
        } else if let resource = work.resource {
            if try await index.enrichDocument(asset: asset, resource: resource),
               index === searchIndex { searchRevision += 1 }
        }
        guard DocumentOCR.formats.contains(url.pathExtension.lowercased()), canRunSearchOCR,
              let next = try await index.nextOCRPage(resourceKey: asset.id, version: asset.relativePath),
              isCurrentSearchDocument(work, index: index, downloads: downloads) else { return }
        try await indexScannedPages(work, url: url, startingAt: next, index: index, downloads: downloads)
    }

    private func indexScannedPages(
        _ work: SearchDocumentWork, url: URL, startingAt page: Int, index: SearchDatabase, downloads: DownloadStore
    ) async throws {
        guard canRunSearchOCR else { return }
        let extraction = Task.detached(priority: .utility) { try DocumentOCR.read(from: url, startPage: page) }
        searchOCRBatch = extraction
        searchOCRIsRunning = true
        defer {
            if index === searchIndex, downloads === self.downloads {
                searchOCRBatch = nil
                searchOCRIsRunning = false
            }
        }
        let batch = try await withTaskCancellationHandler {
            try await extraction.value
        } onCancel: {
            extraction.cancel()
        }
        guard canRunSearchOCR, isCurrentSearchDocument(work, index: index, downloads: downloads) else { return }
        try await index.appendOCRBatch(batch, asset: work.asset, resource: work.resource)
        guard isCurrentSearchDocument(work, index: index, downloads: downloads) else { return }
        if !batch.pages.isEmpty { searchRevision += 1 }
        if batch.nextPage != nil {
            // Yield between batches. Metadata searches and other saved documents get time on the executor.
            try await Task.sleep(for: .milliseconds(250))
            if isCurrentSearchDocument(work, index: index, downloads: downloads),
               canRunSearchOCR, searchDocumentQueue[work.asset.id] == nil {
                searchDocumentQueue[work.asset.id] = work
            }
        }
    }
}

/// The signed-in account's online answers, kept for five minutes, so retyping or returning to a query doesn't send it
/// to the institution again. Dropped with the account's other data.
struct OnlineSearchAnswers {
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
