import Foundation
import LaerCore
import Observation

/// What the account's courses hold, by course: updates, plans and topics, and the listings of the folders in Materials.
/// Folders are in `CourseContent+Folders`, and what the plans say about coming lectures in `CourseContent+Lectures`.
@MainActor
@Observable
final class CourseContent {
    private(set) var updates: [Int: [CourseUpdate]] = [:]
    private(set) var updatesState: [Int: CollectionState] = [:]
    private(set) var plans: [Int: [PlanPreview]] = [:]
    private(set) var plansState: [Int: CollectionState] = [:]
    /// A course's topics in the order itslearning lists them. Plans group under these on the Plans tab.
    private(set) var topics: [Int: [Topic]] = [:]
    private var topicsRefreshedAt: [Int: Date] = [:]
    /// By `SnapshotCollection.folder`'s key.
    var resources: [String: [Resource]] = [:]
    var resourcesState: [String: CollectionState] = [:]

    static let activePlanLoadLimit = 16
    @ObservationIgnored private var activePlansLoad: (courseIds: Set<Int>, task: Task<Void, Never>)?
    @ObservationIgnored let updatesReads = SharedReads<Int>()
    /// By Home's batch or a course tab.
    @ObservationIgnored let plansReads = SharedReads<Int>()
    @ObservationIgnored let folderReads = SharedReads<String>()

    let reads: AccountReads
    let courses: AccountCourses
    /// Finds the plans and files as well.
    @ObservationIgnored weak var search: AccountSearch?

    init(reads: AccountReads, courses: AccountCourses) {
        self.reads = reads
        self.courses = courses
    }

    /// Whoever waits for plans goes on without them.
    func stopWork() {
        activePlansLoad?.task.cancel()
        activePlansLoad = nil
        plansReads.endAll()
    }

    // MARK: - Updates

    /// Recent updates across active courses, newest first, with the course each belongs to.
    func recentAnnouncements(limit: Int) -> [(course: Course, update: CourseUpdate)] {
        courses.active
            .flatMap { course in (updates[course.courseId] ?? []).map { (course: course, update: $0) } }
            .sorted { ($0.update.published ?? .distantPast) > ($1.update.published ?? .distantPast) }
            .prefix(limit)
            .map { $0 }
    }

    func loadActiveUpdates(refreshing: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for course in courses.active.prefix(16) {
                let id = course.courseId
                group.addTask {
                    if refreshing { await self.refreshUpdates(courseId: id) }
                    else { await self.loadUpdates(courseId: id) }
                }
            }
        }
    }

    func loadUpdates(courseId: Int) async {
        if updates[courseId] == nil,
           let snapshot = await reads.store.saved(.updates(courseId: courseId)) {
            guard reads.isCurrent else { return }
            if updates[courseId] == nil {
                updates[courseId] = snapshot.records
                updatesState[courseId, default: CollectionState()].lastSuccess = snapshot.lastSuccess
            }
        }
        guard reads.isCurrent, (updatesState[courseId] ?? CollectionState()).isDue else { return }
        await refreshUpdates(courseId: courseId)
    }

    func refreshUpdates(courseId: Int) async {
        if await updatesReads.join(courseId) { return }
        guard reads.isCurrent, reads.isReady else { return }
        let read = updatesReads.begin([courseId])
        var givenUp: Set<Int> = []
        updatesState[courseId, default: CollectionState()].phase = .loading
        defer {
            if !reads.isClosed, updatesState[courseId]?.phase == .loading { updatesState[courseId]?.phase = .idle }
            updatesReads.end(read, givenUp: givenUp)
        }
        switch await reads.read(.updates(courseId: courseId), shown: { updates[courseId] ?? [] }) {
        case .loaded(let saved):
            updates[courseId] = saved.records
            updatesState[courseId] = CollectionState(saved)
        case .failed(let message): updatesState[courseId]?.phase = .failed(message)
        case .unchanged: if Task.isCancelled { givenUp = [courseId] }
        }
    }

    // MARK: - Plans and topics

    /// `force` reads the website even when the saved plans are fresh, for Refresh.
    func loadPlans(courseId: Int, force: Bool = false) async {
        while true {
            await loadPlans(courseIds: [courseId], force: force)
            // Another caller may own this course's read; return only once it has settled, so a link
            // that needs the result never has to poll for it.
            guard reads.isCurrent, plansReads.isUnderWay(courseId) else { return }
            if await plansReads.join(courseId) || !reads.isCurrent { return }
        }
    }

    /// Home, startup and the menu bar share the same first batch of active courses.
    func loadActivePlans() async {
        guard !Task.isCancelled else { return }
        let ids = Set(courses.active.prefix(Self.activePlanLoadLimit).map(\.courseId))
        while let load = activePlansLoad {
            await load.task.value
            // A load begun before a course was starred does not read that course.
            if ids.isSubset(of: load.courseIds) || Task.isCancelled { return }
            if activePlansLoad?.task == load.task { activePlansLoad = nil }
        }
        let task = Task { await loadPlans(courseIds: ids) }
        activePlansLoad = (ids, task)
        await task.value
        if activePlansLoad?.task == task { activePlansLoad = nil }
    }

    /// Publish cached plans and refreshed plans in batches so Home sees a coherent collection.
    private func loadPlans(courseIds: Set<Int>, force: Bool = false) async {
        Perf.mark("plans requested")
        defer { Perf.mark("plans ready") }

        // Plans shown without their reading lists (`showPlanLists`) give way to a saved copy, which has them.
        func isUnread(_ id: Int) -> Bool {
            (plans[id] == nil || plansState[id]?.lastSuccess == nil) && plansState[id]?.phase != .loading
        }
        let missing = courseIds.filter(isUnread)
        if !missing.isEmpty {
            let store = reads.store
            let cached = await withTaskGroup(of: (Int, CollectionSnapshot<PlanPreview>?).self) { group in
                for id in missing {
                    group.addTask { (id, await store.saved(.plans(courseId: id))) }
                }
                var saved: [Int: CollectionSnapshot<PlanPreview>] = [:]
                for await (id, plans) in group { saved[id] = plans }
                return saved
            }
            guard reads.isCurrent else { return }
            let newSnapshots = cached.filter { isUnread($0.key) }
            if !newSnapshots.isEmpty {
                plans.merge(newSnapshots.mapValues(\.records)) { _, saved in saved }
                // Plans saved in an older format still show, but count as never refreshed until a read replaces them.
                plansState.merge(newSnapshots.mapValues(CollectionState.init)) { _, saved in saved }
            }
        }

        guard reads.isCurrent, reads.isReady else { return }
        let pending = courseIds.filter {
            plansState[$0]?.phase != .loading && (force || (plansState[$0] ?? CollectionState()).isDue)
        }
        guard !pending.isEmpty else { return }
        var loading = plansState
        for id in pending { loading[id, default: CollectionState()].phase = .loading }
        plansState = loading
        let promotion = plansReads.begin(pending)
        let results = await RequestLane.$promotion.withValue(promotion) {
            await showPlanLists(of: pending.filter { plans[$0] == nil })
            return await withTaskGroup(of: (Int, CollectionRead<PlanPreview>).self) { group in
                for id in pending {
                    group.addTask { (id, await self.reads.read(.plans(courseId: id))) }
                }
                var results: [Int: CollectionRead<PlanPreview>] = [:]
                for await (id, read) in group { results[id] = read }
                return results
            }
        }
        guard !reads.isClosed else { return plansReads.end(promotion) }
        var states = plansState
        var loaded: [Int: CollectionSnapshot<PlanPreview>] = [:]
        var givenUp: Set<Int> = []
        for (id, read) in results {
            switch read {
            case let .loaded(saved):
                loaded[id] = saved
                states[id] = CollectionState(saved)
            case let .failed(message) where !Task.isCancelled:
                states[id]?.phase = .failed(message)
            case .failed, .unchanged:
                states[id]?.phase = .idle
                if Task.isCancelled { givenUp.insert(id) }
            }
        }
        if !loaded.isEmpty { plans.merge(loaded.mapValues(\.records)) { _, fresh in fresh } }
        plansState = states
        plansReads.end(promotion, givenUp: givenUp)
        for (id, saved) in loaded {
            await self.search?.indexFreshRead {
                await self.search?.indexPlans(PagedResult(items: saved.records, isComplete: !saved.isIncomplete), courseId: id) == true
            }
        }
    }

    /// A course with nothing saved shows its plans after one read; the reading lists, a read for each plan, follow.
    /// A failure is left to the full read, which reports it.
    private func showPlanLists(of courseIds: Set<Int>) async {
        guard !courseIds.isEmpty else { return }
        let lists = await withTaskGroup(of: (Int, [PlanPreview]?).self) { group in
            for id in courseIds {
                group.addTask {
                    (id, try? await self.reads.fetch(key: "plan-list-\(id)", usesProfileTimeZone: true) {
                        try await $0.planList(courseId: id).items
                    })
                }
            }
            var lists: [Int: [PlanPreview]] = [:]
            for await (id, list) in group where list?.isEmpty == false { lists[id] = list }
            return lists
        }
        guard reads.isCurrent, !lists.isEmpty else { return }
        plans.merge(lists) { current, _ in current }
    }

    /// A course's topic list. A failure leaves the plans' own topic names and order to group by, so
    /// it is silent; the Plans tab reports its own state.
    func loadTopics(courseId: Int, force: Bool = false) async {
        guard reads.isReady else { return }
        let collection = SnapshotCollection.topics(courseId: courseId)

        if topics[courseId] == nil, let saved = await reads.store.saved(collection) {
            guard reads.isCurrent else { return }
            if topics[courseId] == nil {
                topics[courseId] = saved.records
                topicsRefreshedAt[courseId] = saved.lastSuccess
            }
        }
        guard reads.isCurrent,
              force || SnapshotFreshness.isDue(lastSuccess: topicsRefreshedAt[courseId]),
              let read = try? await reads.readAndCommit(collection), let saved = read.snapshot,
              reads.isCurrent else { return }

        topics[courseId] = saved.records
        topicsRefreshedAt[courseId] = saved.lastSuccess
    }

    /// Loads what a course opens to, so switching between active courses is instant.
    /// Home's plans go first as foreground reads; the rest follows as background work, a few courses at a time,
    /// so a course opened during launch never waits behind a background read already holding its key.
    func prefetchActiveCourses() async {
        await loadActivePlans()
        guard reads.isCurrent else { return }
        await RequestLane.$current.withValue(.background) {
            await withTaskGroup(of: Void.self) { group in
                var running = 0
                for (index, course) in courses.active.enumerated() {
                    if running == Self.prefetchCourseWidth {
                        await group.next()
                        running -= 1
                    }
                    guard reads.isCurrent else {
                        group.cancelAll()
                        break
                    }
                    group.addTask { await self.prefetchCourse(course.courseId, loadsPlans: index >= Self.activePlanLoadLimit) }
                    running += 1
                }
            }
        }
    }

    static let prefetchCourseWidth = 4

    private func prefetchCourse(_ id: Int, loadsPlans: Bool) async {
        async let topics: Void = loadTopics(courseId: id)
        async let folder: Void = loadFolder(courseId: id, folderId: nil)
        if loadsPlans { await loadPlans(courseId: id) }
        _ = await (topics, folder)
    }
}
