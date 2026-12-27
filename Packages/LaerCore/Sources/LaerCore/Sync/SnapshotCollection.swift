import Foundation

/// One kind of saved collection, such as a course's plans or a folder's files: the snapshot it is
/// saved in, the route that reads it, and the rules for what a read may replace.
///
/// Screens show `SnapshotStore.saved(_:)` first, read with `read(_:)` when the saved
/// copy `isDue`, and save the read with `SnapshotStore.commit(_:to:at:)`. A failed read is never
/// committed, so it replaces nothing.
public struct SnapshotCollection<Record: Codable & Sendable>: Sendable {
    /// The snapshot's key.
    public let key: String
    /// Coalesces identical reads. A cursor can select a different read of the same snapshot.
    public let readKey: String
    /// True when the route reads times in the profile's zone, so a read started before that zone
    /// arrived must not be kept once it does.
    public let usesProfileTimeZone: Bool
    private let route: @Sendable (ItslearningClient) async throws -> PagedResult<Record>
    /// What a whole read covers: `.complete`, or `.recentWindow` for a route that only lists recent records.
    fileprivate let coverage: Coverage
    /// The record type's saved format. Records saved in another format still show, but are due.
    fileprivate let recordVersion: Int?
    /// Brings saved records to the shape the route reads today.
    fileprivate let restore: @Sendable (Record) -> Record
    /// Interprets coverage from older snapshots.
    fileprivate let restoreCoverage: @Sendable (Coverage, String?) -> Coverage
    /// For a recent window, combines what is saved with a read, since a record missing from the
    /// window has only aged out of it.
    fileprivate let merge: (@Sendable (_ saved: [Record], _ read: [Record]) -> [Record])?

    init(
        key: String, readKey: String? = nil, coverage: Coverage = .complete, recordVersion: Int? = nil,
        usesProfileTimeZone: Bool = false,
        restore: @escaping @Sendable (Record) -> Record = { $0 },
        restoreCoverage: @escaping @Sendable (Coverage, String?) -> Coverage = { coverage, _ in coverage },
        merge: (@Sendable ([Record], [Record]) -> [Record])? = nil,
        route: @escaping @Sendable (ItslearningClient) async throws -> PagedResult<Record>
    ) {
        self.key = key
        self.readKey = readKey ?? key
        self.coverage = coverage
        self.recordVersion = recordVersion
        self.usesProfileTimeZone = usesProfileTimeZone
        self.restore = restore
        self.restoreCoverage = restoreCoverage
        self.merge = merge
        self.route = route
    }

    /// Reads the collection from the site.
    public func read(_ client: ItslearningClient) async throws -> PagedResult<Record> {
        try await route(client)
    }
}

/// A collection as it is saved.
public struct CollectionSnapshot<Record: Sendable>: Sendable {
    public var records: [Record]
    public var coverage: Coverage
    /// When the collection was last read, or nil when it was saved in an older format.
    public var lastSuccess: Date?
    /// Where a paged collection can resume.
    public var checkpoint: String? = nil
    /// False when the read could not be written, so it shows now but is not kept offline.
    public var isSaved = true

    /// True when a read stopped short, so the list may be missing records.
    public var isIncomplete: Bool { coverage == .incomplete }

    public func isDue(now: Date = Date()) -> Bool { SnapshotFreshness.isDue(lastSuccess: lastSuccess, now: now) }
}

public enum SnapshotFreshness {
    /// A saved collection older than this is due for a read, and lists show its age.
    /// A tunable default, not a documented service limit.
    public static let staleAfter: TimeInterval = 5 * 60

    /// Whether a collection last read at `lastSuccess` should be read again. Never read is due.
    public static func isDue(
        lastSuccess: Date?, now: Date = Date(), after age: TimeInterval = staleAfter, includingBoundary: Bool = false
    ) -> Bool {
        guard let lastSuccess else { return true }
        let elapsed = now.timeIntervalSince(lastSuccess)
        return includingBoundary ? elapsed >= age : elapsed > age
    }
}

extension SnapshotStore {
    /// The saved collection, or nil when nothing usable is saved.
    public func saved<R>(_ collection: SnapshotCollection<R>) -> CollectionSnapshot<R>? {
        guard let snapshot = load(R.self, collection: collection.key) else { return nil }
        return CollectionSnapshot(
            records: snapshot.records.map(collection.restore),
            coverage: collection.restoreCoverage(snapshot.coverage, snapshot.checkpoint),
            lastSuccess: (snapshot.isStale != true && snapshot.recordVersion == collection.recordVersion) ? snapshot.lastSuccess : nil,
            checkpoint: snapshot.checkpoint)
    }

    /// Saves a successful read and returns what the collection now holds. Returns nil when a partial
    /// read would displace a complete one, or when the store belongs to an account that has ended.
    /// A failed write keeps the previous file and still returns the read, so the screen shows it.
    /// For a recent window, `shown` is what the screen shows: the read adds to it as well as to what
    /// is saved, so a row the person has seen stays even when the write that kept it failed.
    public func commit<R>(
        _ result: PagedResult<R>, to collection: SnapshotCollection<R>, at date: Date, shown: [R] = [], checkpoint: String? = nil
    ) -> CollectionSnapshot<R>? {
        guard !isRetired else { return nil }
        // A complete read with nothing to merge replaces the file without reading it first.
        let saved = result.isComplete && collection.merge == nil ? nil : load(R.self, collection: collection.key)
        if !result.isComplete, let saved, collection.restoreCoverage(saved.coverage, saved.checkpoint) != .incomplete { return nil }
        var records = result.items
        if let merge = collection.merge {
            records = merge(merge(saved?.records.map(collection.restore) ?? [], shown), result.items)
        }
        let coverage = result.isComplete ? collection.coverage : .incomplete
        let isSaved = (try? save(records, collection: collection.key, coverage: coverage, checkpoint: checkpoint, at: date,
                                 recordVersion: collection.recordVersion)) != nil
        return CollectionSnapshot(records: records, coverage: coverage, lastSuccess: date, checkpoint: checkpoint, isSaved: isSaved)
    }
}

// MARK: - Collections

extension SnapshotCollection where Record == Course {
    public static var courses: Self { Self(key: "courses") { client in try await client.allCourses() } }
}

extension SnapshotCollection where Record == StudyTask {
    public static var tasks: Self { Self(key: "tasks") { client in try await client.tasks() } }
}

extension SnapshotCollection where Record == CourseUpdate {
    /// A course's recent updates. The route lists a recent window, so a read adds to what is saved.
    public static func updates(courseId: Int) -> Self {
        Self(key: "updates-\(courseId)", coverage: .recentWindow, merge: { saved, read in
            var merged = Dictionary(saved.map { ($0.notificationId, $0) }) { first, _ in first }
            read.forEach { merged[$0.notificationId] = $0 }
            return merged.values.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        }) { client in
            PagedResult(items: try await client.updates(courseId: courseId), isComplete: true)
        }
    }
}

extension SnapshotCollection where Record == Resource {
    /// Every folder key of a course starts with this.
    public static func folderKeyPrefix(courseId: Int) -> String { "resources-\(courseId)-" }

    /// A course folder's files and folders. No `folderId` means the course's top folder.
    public static func folder(courseId: Int, folderId: Int?) -> Self {
        Self(key: folderKeyPrefix(courseId: courseId) + (folderId.map(String.init) ?? "root")) { client in
            if let folderId {
                try await client.folderResources(courseId: courseId, folderId: folderId)
            } else {
                try await client.rootResources(courseId: courseId)
            }
        }
    }
}

extension SnapshotCollection where Record == Bulletin {
    public static func bulletins(courseId: Int) -> Self {
        Self(key: "bulletins-\(courseId)", coverage: .recentWindow) { client in
            try await client.bulletins(courseId: courseId)
        }
    }
}

extension SnapshotCollection where Record == BulletinElement {
    public static func bulletinElements(bulletinId: Int) -> Self {
        Self(key: "bulletin-elements-\(bulletinId)") { client in
            try await client.bulletinElements(bulletinId: bulletinId)
        }
    }
}

extension SnapshotCollection where Record == BulletinComment {
    public static func bulletinComments(bulletinId: Int) -> Self {
        Self(key: "bulletin-comments-\(bulletinId)") { client in
            try await client.bulletinComments(bulletinId: bulletinId)
        }
    }
}

extension SnapshotCollection where Record == Assignment {
    public static func assignment(elementId: Int) -> Self {
        // Earlier copies may use the Mac's zone. Keep them readable and due for a refresh.
        Self(key: "assignment-\(elementId)", recordVersion: 2, usesProfileTimeZone: true) { client in
            PagedResult(items: [try await client.assignment(elementId: elementId)], isComplete: true)
        }
    }
}

extension SnapshotCollection where Record == AssignmentAnswer {
    /// The person's own answer. Ask only for an assignment that names one: without it the route answers 404.
    public static func assignmentAnswer(elementId: Int, personId: Int) -> Self {
        Self(key: "assignment-answer-\(elementId)") { client in
            PagedResult(items: [try await client.assignmentAnswer(elementId: elementId, personId: personId)], isComplete: true)
        }
    }
}

extension SnapshotCollection where Record == ParityNotification {
    public static var notifications: Self {
        Self(key: "notifications", coverage: .recentWindow) { client in
            PagedResult(items: try await client.notifications(), isComplete: true)
        }
    }
}

extension SnapshotCollection where Record == MessageThread {
    public static var messageThreads: Self {
        Self(key: "message-threads", coverage: .recentWindow) { client in
            PagedResult(items: try await client.messageThreads().threads, isComplete: true)
        }
    }

    public static func conversations(before cursor: Int64? = nil) -> Self {
        let key = "message-conversations"
        return Self(key: key, readKey: "\(key)-\(cursor.map(String.init) ?? "first")", restoreCoverage: { coverage, checkpoint in
            // Older conversation lists used recentWindow for both partial and complete reads.
            guard coverage == .recentWindow else { return coverage }
            return checkpoint == nil ? .complete : .incomplete
        }) { client in
            try await threadPage(client, before: cursor, pageSize: 10)
        }
    }

    /// Reads one page of the search crawl. Incomplete results have their own snapshot for opening indexed hits.
    public static func searchConversationThreads(before cursor: Int64? = nil, incompleteWindow: Bool = false) -> Self {
        let key = "search-recent-threads"
        return Self(key: incompleteWindow ? "search-incomplete-threads" : key,
                    readKey: "\(key)-\(cursor.map(String.init) ?? "first")", coverage: .recentWindow) { client in
            try await threadPage(client, before: cursor, pageSize: 30)
        }
    }

    private static func threadPage(_ client: ItslearningClient, before cursor: Int64?, pageSize: Int) async throws -> PagedResult<Record> {
        let page = try await client.messageThreads(before: cursor, pageSize: pageSize)
        return PagedResult(items: page.threads, isComplete: !page.hasMore)
    }
}

extension MessageThread {
    /// A continuation must move strictly backward, even when the service repeats a boundary row.
    public static func nextConversationCursor(in threads: [Self], after previous: Int64?) -> Int64? {
        guard let cursor = threads.last(where: { $0.sortIndex != nil })?.sortIndex,
              previous.map({ cursor < $0 }) ?? true else { return nil }
        return cursor
    }
}

extension SnapshotCollection where Record == AssessmentRecord {
    public static func grades(courseId: Int) -> Self {
        Self(key: "grades-\(courseId)") { client in
            PagedResult(items: [try await client.assessmentRecord(courseId: courseId)], isComplete: true)
        }
    }
}

extension SnapshotCollection where Record == PersonAssessments {
    public static func gradeResults(courseId: Int) -> Self {
        Self(key: "grade-results-\(courseId)") { client in
            try await client.personAssessments(courseId: courseId)
        }
    }
}

extension SnapshotCollection where Record == Participant {
    public static func participants(courseId: Int) -> Self {
        Self(key: "participants-\(courseId)") { client in
            try await client.participants(courseId: courseId)
        }
    }
}

extension SnapshotCollection where Record == PageContent {
    public static func page(for resource: Resource) -> Self {
        let elementId = resource.elementId
        let prefix = ActivityRoutes.isActivity(resource) ? "activity-page" : "page"
        return Self(key: "\(prefix)-\(elementId)", merge: { saved, read in
            guard let page = read.first else { return saved }
            guard let older = saved.first else { return read }
            return [page.carryingDownloadHistory(from: older)]
        }) { client in
            PagedResult(items: [try await client.page(elementId: elementId)], isComplete: true)
        }
    }
}

extension SnapshotCollection where Record == CalendarEvent {
    public static func courseCalendar(courseId: Int) -> Self {
        Self(key: "course-calendar-\(courseId)", coverage: .recentWindow) { client in
            let start = Calendar.current.startOfDay(for: Date())
            let end = start.addingTimeInterval(90 * 24 * 3600)
            return try await client.courseCalendarEvents(courseId: courseId, from: start, to: end)
        }
    }

    public static func weekEvents(containing date: Date, calendar: Calendar = .current) -> Self? {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return nil }
        return Self(key: "events-\(Int(week.start.timeIntervalSince1970))") { client in
            let result = try await client.calendarEvents(from: week.start, toDate: week.end)
            return PagedResult(items: result.items.filter { ($0.fromDate ?? .distantFuture) < week.end },
                               isComplete: result.isComplete)
        }
    }

    public static func recentSearchEvents(now: Date = Date(), calendar: Calendar = .current) -> Self {
        let from = calendar.date(byAdding: .month, value: -2, to: now) ?? now
        return Self(key: "search-recent-events", coverage: .recentWindow) { client in
            try await client.calendarEvents(from: from)
        }
    }
}

extension SnapshotCollection where Record == Topic {
    public static func topics(courseId: Int) -> Self {
        Self(key: "topics-\(courseId)") { client in
            try await client.topics(courseId: courseId)
        }
    }
}

/// A plain ID in a snapshot.
public struct StoredId: Codable, Sendable {
    public let value: Int
    public init(_ value: Int) { self.value = value }
}

extension SnapshotCollection where Record == StoredId {
    public static var starred: Self {
        Self(key: "starred") { client in
            let result = try await client.starredCourses()
            let ids = result.items.filter { $0.isFavourite != false }.map { StoredId($0.courseId) }
            return PagedResult(items: ids, isComplete: result.isComplete)
        }
    }
}
