import AppKit
import Foundation
import LaerCore
import LaerFixtures
import Observation
import os
import SQLite3
import SwiftUI
import Testing
@testable import Laer
@testable import LaerCore

/// The Snapshot-then-Refresh rules every collection AppModel keeps follows: the saved copy shows
/// first, a read replaces it only when it succeeds, and a partial read never displaces a complete one.
@Suite(.serialized)
@MainActor
struct CollectionRefreshSpecTests {
    /// Coming back to the app reads courses, tasks and the open course's updates at once: one round trip, not three.
    @Test func comingBackReadsStaleCollectionsTogether() async throws {
        let routes: Set<String> = [Kind.courses.route, Kind.tasks.route, Kind.updates.route]
        let network = NetworkLoadTransport { routes.contains($0.routeTemplate) }
        try await withTestModel(transport: network) { model in
            model.navigation.show(.course(Kind.courseId))
            let refresh = Task { await model.refreshIfStale() }
            await network.waitUntilHeld(routes.count)
            #expect(network.heldCount == routes.count)
            network.releaseHeld()
            await refresh.value
            #expect(model.courses.state.lastSuccess != nil)
            #expect(model.tasks.state.lastSuccess != nil)
            #expect(model.content.updatesState[Kind.courseId]?.lastSuccess != nil)
        }
    }

    /// A read already under way when a task is marked done may have begun before that, so another follows it.
    @Test func tasksAreReadAgainAfterAChangeMadeWhileTheyAreRead() async throws {
        let network = NetworkLoadTransport { $0.routeTemplate == Kind.tasks.route }
        try await withTestModel(transport: network) { model in
            let tasks = try #require(model.account?.tasks)
            @MainActor func reads() -> Int { network.routes.count { $0 == Kind.tasks.route } }
            let refresh = Task { await tasks.refresh() }
            await network.waitUntilHeld(1)
            let before = reads()
            await tasks.refresh(afterChange: true)
            #expect(reads() == before)
            network.releaseHeld()
            await refresh.value
            #expect(reads() == before + 1)
            #expect(tasks.state.phase == .idle)
        }
    }

    /// The gradebook's columns and a person's results are two reads. "Not graded" is an answer only the second gives.
    @Test(arguments: [500, 200])
    func gradesSayNotGradedOnlyOnceTheResultsAreRead(status: Int) async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "course/{id}/assessmentrecord/assessmentrecordelements/v1":
                .json(#"{"AssessmentRecordItems": [{"GradeBookItemId": 1, "Title": "Field report", "MaxScore": 10}]}"#)
            case "course/{id}/assessmentrecord/assessmentrecordpersonitems/v1":
                .json(status == 200 ? FixtureResponses.page(#"{"PersonId": 1001, "PersonAssessments": []}"#, count: 1) : "{}", status: status)
            default: nil
            }
        }
        try await withTestModel(transport: transport) { model in
            let host = NSHostingView(rootView: GradesView(course: Course(courseId: 11, title: "Course one"))
                .environment(model).environment(model.navigation))
            let window = unshownWindow(host, 800, 600, .borderless, deferred: true)
            defer { window.contentView = nil }
            var texts: [String] = []
            @MainActor func says(_ text: String) -> Bool { texts.contains { $0.contains(text) } }
            @MainActor func isRead() -> Bool {
                texts = AccessibilityTree.texts(in: host)
                return says("Field report") && (says("Not graded") || says("had a problem"))
            }
            try await host.layOut(100, until: isRead())
            try #require(says("Field report"), "\(texts)")
            #expect(says("Not graded") == (status == 200), "\(texts)")
            #expect(says("had a problem") == (status != 200), "\(texts)")
        }
    }

    /// A collection AppModel keeps, with the call a screen makes to show it.
    enum Kind: String, CaseIterable, CustomTestStringConvertible {
        case courses, tasks, updates, plans, folder

        var testDescription: String { rawValue }

        static let courseId = 11

        var route: String {
            switch self {
            case .courses: "courses/v4"
            case .tasks: "tasks/v1"
            case .updates: "courses/{id}/stream/v1"
            case .plans: "course/{id}/plans/all/v1"
            case .folder: "courses/{id}/resources/v1"
            }
        }

        /// Page zero of the route claiming more records than it holds, so the read stops short of the listing's end.
        var partialPage: ReadResponse {
            switch self {
            case .plans: .json(#"{"entityArray":[],"total":1,"currentPageIndex":1,"pageSize":100}"#)
            case .folder: .json(#"{"Resources":{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}}"#)
            default: .json(#"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#)
            }
        }

        @MainActor var key: String {
            switch self {
            case .courses: "courses"
            case .tasks: "tasks"
            case .updates: "updates-\(Self.courseId)"
            case .plans: "plans-\(Self.courseId)"
            case .folder: AppModel.folderKey(courseId: Self.courseId, folderId: nil)
            }
        }

        /// What a screen calls to show the collection: the saved copy, then a read when it is due.
        @MainActor func load(_ model: AppModel, courseId: Int = Self.courseId) async {
            switch self {
            case .courses: await model.refreshIfStale()
            case .tasks: await model.tasks.load()
            case .updates: await model.content.loadUpdates(courseId: courseId)
            case .plans: await model.content.loadPlans(courseId: courseId)
            case .folder: await model.content.loadFolder(courseId: courseId, folderId: nil)
            }
        }

        /// The IDs on screen, or nil when nothing is.
        @MainActor func shown(_ model: AppModel, courseId: Int = Self.courseId) -> [Int]? {
            switch self {
            case .courses: model.courses.all.isEmpty ? nil : model.courses.all.map(\.courseId)
            case .tasks: model.tasks.all.isEmpty ? nil : model.tasks.all.map(\.taskId)
            case .updates: model.content.updates[courseId]?.map(\.notificationId)
            case .plans: model.content.plans[courseId]?.map(\.planId)
            case .folder: model.content.resources[AppModel.folderKey(courseId: courseId, folderId: nil)]?.map(\.elementId)
            }
        }

        @MainActor func state(_ model: AppModel, courseId: Int = Self.courseId) -> CollectionState? {
            switch self {
            case .courses: model.courses.state
            case .tasks: model.tasks.state
            case .updates: model.content.updatesState[courseId]
            case .plans: model.content.plansState[courseId]
            case .folder: model.content.resourcesState[AppModel.folderKey(courseId: courseId, folderId: nil)]
            }
        }

        /// Saves the first of the route's records as an older copy and returns the saved and fresh IDs.
        @MainActor func seed(_ store: SnapshotStore, at date: Date, coverage: Coverage = .complete) async throws -> (saved: [Int], fresh: [Int]) {
            let client = ItslearningClient(transport: FixtureTransport())
            let id = Self.courseId
            func save<R: Codable & Sendable>(_ records: [R], _ ids: KeyPath<R, Int>) async throws -> ([Int], [Int]) {
                let saved = Array(records.prefix(1))
                try #require(saved.count < records.count)
                try await store.save(saved, collection: key, coverage: coverage, checkpoint: nil, at: date,
                                     recordVersion: self == .plans ? PlanPreview.recordVersion : nil)
                return (saved.map { $0[keyPath: ids] }, records.map { $0[keyPath: ids] })
            }
            switch self {
            case .courses: return try await save(client.allCourses().items, \.courseId)
            case .tasks: return try await save(client.tasks().items, \.taskId)
            case .updates: return try await save(client.updates(courseId: id), \.notificationId)
            case .plans: return try await save(client.plans(courseId: id).items, \.planId)
            case .folder: return try await save(client.rootResources(courseId: id).items, \.elementId)
            }
        }

        @MainActor func savedLastSuccess(_ store: SnapshotStore) async -> Date? {
            switch self {
            case .courses: await store.load(Course.self, collection: key)?.lastSuccess
            case .tasks: await store.load(StudyTask.self, collection: key)?.lastSuccess
            case .updates: await store.load(CourseUpdate.self, collection: key)?.lastSuccess
            case .plans: await store.load(PlanPreview.self, collection: key)?.lastSuccess
            case .folder: await store.load(Resource.self, collection: key)?.lastSuccess
            }
        }
    }

    /// A time that survives the snapshot's JSON round trip exactly.
    private static func savedAt(_ age: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate - age).rounded(.down))
    }

    private func withSearchReadyModel(transport: (any ReadTransport)? = nil, _ body: (AppModel) async throws -> Void) async throws {
        try await withTestModel(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            try await body(model)
        }
    }

    /// Switches to a second account whose store holds only what `seed` saved, so nothing of it is in memory yet.
    private func switchToSeededAccount<T>(_ model: AppModel, _ seed: (SnapshotStore) async throws -> T) async throws -> (SnapshotStore, T) {
        let store = SnapshotStore(rootDirectory: model.localDataRoot, accountKey: "1-2002")
        let seeded = try await seed(store)
        await model.installVerifiedIdentityForTesting(Person(personId: 2002))
        return (store, seeded)
    }

    @Test func partialBulletinsKeepTheCompleteRecentWindow() async throws {
        let partial = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1", partial.withLock({ $0 }) else { return nil }
            return .json(#"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#)
        }
        try await withSearchReadyModel(transport: transport) { model in
            let store = try #require(model.account?.snapshots)
            let key = "bulletins-\(Kind.courseId)"
            let loader = CollectionLoader(.bulletins(courseId: Kind.courseId))
            await loader.refresh(using: model)
            let before = try #require(await store.load(Bulletin.self, collection: key))
            try #require(before.coverage == .recentWindow)
            try #require(!before.records.isEmpty)

            partial.withLock { $0 = true }
            await loader.refresh(using: model)

            #expect(await store.load(Bulletin.self, collection: key)?.coverage == .recentWindow)
            #expect(await store.load(Bulletin.self, collection: key)?.lastSuccess == before.lastSuccess)
            #expect(loader.records == before.records)
            #expect(!loader.state.isIncomplete)

            // A screen whose refresh runs before anything is restored, such as a course refresh on a new loader.
            let empty = CollectionLoader(.bulletins(courseId: Kind.courseId))
            await empty.refresh(using: model)
            #expect(empty.records == before.records)
            #expect(empty.state.lastSuccess == before.lastSuccess)
            #expect(empty.state.phase == .idle)
        }
    }

    @Test func refusedPartialReadClearsTheEarlierError() async throws {
        enum Mode { case complete, refused, partial }
        let mode = OSAllocatedUnfairLock(initialState: Mode.complete)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            switch mode.withLock({ $0 }) {
            case .complete: return nil
            case .refused: return .json("{}", status: 403)
            case .partial: return .json(#"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#)
            }
        }
        try await withSearchReadyModel(transport: transport) { model in
            let loader = CollectionLoader(.bulletins(courseId: Kind.courseId))
            await loader.refresh(using: model)
            mode.withLock { $0 = .refused }
            await loader.refresh(using: model)
            try #require(loader.lastError != nil)

            mode.withLock { $0 = .partial }
            await loader.refresh(using: model)

            #expect(loader.state.phase == .idle)
            #expect(loader.lastError == nil)
        }
    }

    @Test func partialTopicsKeepTheCompleteSnapshot() async throws {
        let partial = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/topics/v1" else { return nil }
            if partial.withLock({ $0 }) {
                return .json(#"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#)
            }
            return .json(#"{"EntityArray":[{"TopicId":1,"TopicName":"Unit one"}],"Total":1,"CurrentPageIndex":0,"PageSize":100}"#)
        }
        try await withSearchReadyModel(transport: transport) { model in
            let store = try #require(model.account?.snapshots)
            let id = Kind.courseId
            let key = "topics-\(id)"
            await model.content.loadTopics(courseId: id, force: true)
            let before = try #require(await store.load(Topic.self, collection: key))
            try #require(before.coverage == .complete)
            try #require(!before.records.isEmpty)

            partial.withLock { $0 = true }
            await model.content.loadTopics(courseId: id, force: true)

            #expect(await store.load(Topic.self, collection: key)?.coverage == .complete)
            #expect(await store.load(Topic.self, collection: key)?.lastSuccess == before.lastSuccess)
            #expect(model.content.topics[id] == before.records)
        }
    }

    /// Puts a folder where the collection's snapshot file goes, so every save of it fails.
    private func blockWrites(to collection: String, in store: SnapshotStore) async throws {
        let file = await store.fileURL(for: collection)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) {
            try await store.save([Int](), collection: collection, coverage: .complete, checkpoint: nil, at: Date())
        }
    }

    @Test(arguments: Kind.allCases)
    func savedCopyShowsUntilTheReadReplacesIt(kind: Kind) async throws {
        let transport = GatedTransport(route: kind.route)
        try await withSearchReadyModel(transport: transport) { model in
            let seededAt = Self.savedAt(3600)
            let (store, ids) = try await switchToSeededAccount(model) { try await kind.seed($0, at: seededAt) }

            transport.arm()
            let load = Task { await kind.load(model) }
            await transport.gate.waitUntilStarted()
            #expect(kind.shown(model) == ids.saved)
            #expect(kind.state(model)?.lastSuccess == seededAt)
            #expect(kind.state(model)?.phase == .loading)

            transport.gate.resume()
            await load.value
            #expect(kind.shown(model) == ids.fresh)
            #expect(kind.state(model)?.phase == .idle)
            #expect(try #require(kind.state(model)?.lastSuccess) > seededAt)
            #expect(try #require(await kind.savedLastSuccess(store)) > seededAt)
        }
    }

    @Test(arguments: Kind.allCases)
    func failedReadKeepsTheSavedCopy(kind: Kind) async throws {
        let transport = specTransport { $0.routeTemplate == kind.route ? .json("{}", status: 403) : nil }
        try await withSearchReadyModel(transport: transport) { model in
            let seededAt = Self.savedAt(3600)
            let (store, ids) = try await switchToSeededAccount(model) { try await kind.seed($0, at: seededAt) }

            await kind.load(model)

            #expect(kind.shown(model) == ids.saved)
            #expect(kind.state(model)?.phase == .failed("You don't have access to this."))
            #expect(kind.state(model)?.lastSuccess == seededAt)
            #expect(await kind.savedLastSuccess(store) == seededAt)
        }
    }

    /// A login page sent as 200 is a signed-out session, not data, and replaces nothing.
    @Test(arguments: Kind.allCases)
    func loginPageSentAsSuccessIsASignedOutFailure(kind: Kind) async throws {
        let login = ReadResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data("<html><form></form></html>".utf8))
        let transport = specTransport { $0.routeTemplate == kind.route ? login : nil }
        try await withSearchReadyModel(transport: transport) { model in
            let seededAt = Self.savedAt(3600)
            let (store, ids) = try await switchToSeededAccount(model) { try await kind.seed($0, at: seededAt) }

            await kind.load(model)

            #expect(kind.shown(model) == ids.saved)
            #expect(kind.state(model)?.phase == .failed(AppModel.signedOutMessage))
            #expect(await kind.savedLastSuccess(store) == seededAt)
        }
    }

    /// Updates are a recent window, so every read is whole; the other collections page.
    @Test(arguments: Kind.allCases.filter { $0 != .updates })
    func partialReadCannotDisplaceACompleteCopy(kind: Kind) async throws {
        let partial = specTransport { request in
            guard request.routeTemplate == kind.route else { return nil }
            return kind.partialPage
        }
        try await withSearchReadyModel(transport: partial) { model in
            let seededAt = Self.savedAt(3600)
            let (store, ids) = try await switchToSeededAccount(model) { try await kind.seed($0, at: seededAt) }

            await kind.load(model)

            #expect(kind.shown(model) == ids.saved)
            #expect(kind.state(model)?.isIncomplete == false)
            #expect(await kind.savedLastSuccess(store) == seededAt)
        }
    }

    /// The complete copy that stays is older than the read that was asked for, so it is not shown as current.
    @Test(arguments: Kind.allCases.filter { $0 != .updates })
    func aPartialReadOverACompleteCopyIsAFailedRefresh(kind: Kind) async throws {
        let partial = specTransport { $0.routeTemplate == kind.route ? kind.partialPage : nil }
        try await withSearchReadyModel(transport: partial) { model in
            let seededAt = Self.savedAt(3600)
            _ = try await switchToSeededAccount(model) { try await kind.seed($0, at: seededAt) }

            await kind.load(model)

            #expect(kind.state(model)?.phase == .failed("The refresh failed."))
            #expect(kind.state(model)?.lastSuccess == seededAt)
        }
    }

    /// A first read that stopped early has not found that there are no plans, nor that none holds what is searched for.
    @Test(arguments: [("", false), ("photosynthesis", false), ("photosynthesis", true)])
    func aPartialListIsNotSaidToHaveNothing(query: String, holdsOne: Bool) async throws {
        // One plan of two, and the next page is the same one again.
        let one = ReadResponse.json(#"{"entityArray":[\#(FixturePlans.plan(id: 1, title: "Session", start: nil, stop: nil))],"total":2,"currentPageIndex":0,"pageSize":100}"#)
        let partial = specTransport { $0.routeTemplate == Kind.plans.route ? holdsOne ? one : Kind.plans.partialPage : nil }
        try await withSearchReadyModel(transport: partial) { model in
            let course = try await ItslearningClient(transport: FixtureTransport()).allCourses().items.first { $0.courseId == Kind.courseId }
            await model.content.loadPlans(courseId: Kind.courseId)
            try #require(model.content.plansState[Kind.courseId]?.isIncomplete == true)
            try #require(model.content.plans[Kind.courseId]?.count == (holdsOne ? 1 : 0))
            let host = NSHostingView(rootView: NewCoursePlansView(course: try #require(course), query: query, width: 900, height: 700, todayRequests: 0)
                .environment(model).environment(model.navigation).frame(width: 900, height: 700))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func texts() -> [String] {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.texts(in: host)
            }
            await waitUntil { texts().contains("Retry") }
            let shown = texts()
            #expect(shown.contains("Plans couldn’t be loaded") && shown.contains("Retry"), "\(shown)")
            #expect(!shown.contains("No plans") && !shown.contains { $0.hasPrefix("No results") })
        }
    }

    /// With nothing complete saved, a partial read still shows, marked partial.
    @Test(arguments: Kind.allCases.filter { $0 != .updates })
    func partialReadReplacesAnIncompleteCopy(kind: Kind) async throws {
        let partial = specTransport { request in
            guard request.routeTemplate == kind.route else { return nil }
            return kind.partialPage
        }
        try await withSearchReadyModel(transport: partial) { model in
            let seededAt = Self.savedAt(3600)
            let (store, _) = try await switchToSeededAccount(model) { try await kind.seed($0, at: seededAt, coverage: .incomplete) }

            await kind.load(model)

            #expect(kind.shown(model) ?? [] == [])
            #expect(kind.state(model)?.isIncomplete == true)
            #expect(try #require(await kind.savedLastSuccess(store)) > seededAt)
        }
    }

    /// The fixture's course 13 has no updates or files; here it has no plans either. Empty is an answer, not a failure.
    @Test(arguments: [Kind.updates, .plans, .folder])
    func emptyCourseIsEmptyNotFailed(kind: Kind) async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == Kind.plans.route, request.path.contains("/13/") else { return nil }
            return .json(#"{"entityArray":[],"total":0,"currentPageIndex":0,"pageSize":100}"#)
        }
        try await withSearchReadyModel(transport: transport) { model in
            let (store, _) = try await switchToSeededAccount(model) { _ in () }

            await kind.load(model, courseId: 13)

            #expect(kind.shown(model, courseId: 13) == [])
            let state = try #require(kind.state(model, courseId: 13))
            #expect(state.phase == .idle)
            #expect(state.lastSuccess != nil)
            #expect(!state.isIncomplete)
            let key = switch kind {
            case .updates: "updates-13"
            case .plans: "plans-13"
            default: AppModel.folderKey(courseId: 13, folderId: nil)
            }
            #expect(await store.load(Resource.self, collection: key)?.records.isEmpty == true)
        }
    }

    /// A saved copy younger than five minutes is shown without a read; an older one is read again. The ages are far from
    /// the limit, which `SnapshotCollectionTests.dueAfterFiveMinutes` checks exactly, so a busy Mac changes nothing.
    @Test(arguments: Kind.allCases)
    func savedCopyIsDueAfterFiveMinutes(kind: Kind) async throws {
        for (age, reads) in [(TimeInterval(60), 0), (10 * 60, 1)] {
            let transport = specTransport { _ in nil }
            try await withSearchReadyModel(transport: transport) { model in
                let (_, ids) = try await switchToSeededAccount(model) { try await kind.seed($0, at: Self.savedAt(age)) }
                let before = transport.requests.filter { $0.routeTemplate == kind.route }.count

                await kind.load(model)

                #expect(transport.requests.filter { $0.routeTemplate == kind.route }.count - before == reads, "age \(age)")
                #expect(kind.shown(model) == (reads == 0 ? ids.saved : ids.fresh), "age \(age)")
            }
        }
    }

    /// Updates are a recent window: a row the student has seen stays when it ages out of the window,
    /// even when the save that should have kept it failed.
    @Test func updatesShownAfterAFailedSaveSurviveTheNextWindow() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let transport = specTransport { request in
            guard request.routeTemplate == Kind.updates.route else { return nil }
            let n = reads.withLock { $0 += 1; return $0 }
            return .json("""
              {"EntityArray":[{"NotificationId":\(n),"Text":"Fixture update \(n)","PublishedDate":"2026-10-0\(n)T08:00:00Z"}],
              "Total":1,"CurrentPageIndex":0,"PageSize":30}
              """)
        }
        try await withSearchReadyModel(transport: transport) { model in
            let store = try #require(model.account?.snapshots)
            try await blockWrites(to: Kind.updates.key, in: store)

            await model.content.refreshUpdates(courseId: Kind.courseId)
            #expect(Kind.updates.shown(model) == [1])
            #expect(await Kind.updates.savedLastSuccess(store) == nil)

            await model.content.refreshUpdates(courseId: Kind.courseId)
            #expect(Kind.updates.shown(model) == [2, 1])
        }
    }

    /// Saves course 11 as the account's only course, so a search crawl reads just its plans and folders.
    private func seedOnlyCourse(_ store: SnapshotStore) async throws {
        let courses = try await ItslearningClient(transport: FixtureTransport()).allCourses().items
        let course = try #require(courses.first { $0.courseId == Kind.courseId })
        try await store.save([course], collection: "courses", coverage: .complete, checkpoint: nil, at: Date())
    }

    @Test func missingSearchDatabaseRebuildsDespiteFreshCoverage() async throws {
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model, seedOnlyCourse)
            await model.waitForSearchReadyForTesting()
            await model.search.refreshIfStale()
            try #require(model.search.indexedAt != nil)
            func notes() async -> [SearchHit] {
                await model.search.find("Notes", scope: .course(11), kinds: [.material], fileExtension: nil)
            }
            let before = await notes()
            try #require(before.contains { $0.title == "Notes.pdf" })
            let coverage = await store.fileURL(for: "search-coverage")
            let database = coverage.deletingLastPathComponent().appendingPathComponent("search.sqlite")
            await model.installVerifiedIdentityForTesting(Person(personId: 2003))
            await model.waitForSearchReadyForTesting()
            try FileManager.default.removeItem(at: database)
            try #require(FileManager.default.fileExists(atPath: coverage.path))

            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            await model.waitForSearchReadyForTesting()
            await model.search.refreshIfStale()
            let plans = await model.search.find("Week one", scope: .course(11), kinds: [.plan], fileExtension: nil)
            #expect(!plans.isEmpty)
            #expect(await notes() == before)
        }
    }

    /// Plans a search crawl read but could not save are not kept offline, so the crawl is not complete.
    @Test func searchCrawlWhosePlansSaveFailsStaysIncomplete() async throws {
        try await withSearchReadyModel { model in
            _ = try await switchToSeededAccount(model) { store in
                try await seedOnlyCourse(store)
                try await blockWrites(to: Kind.plans.key, in: store)
            }
            await model.waitForSearchReadyForTesting()

            await model.search.refreshIfStale()

            #expect(model.search.coverageIncomplete)
            #expect(model.search.indexedAt == nil)
        }
    }

    @Test func searchCrawlWhosePlansIndexWriteFailsStaysIncomplete() async throws {
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model) { store in
                try await seedOnlyCourse(store)
                _ = try await store.searchDatabase()
                try await changeIndex(of: store, """
                    CREATE TRIGGER reject_fixture_plans BEFORE INSERT ON search_records
                    WHEN NEW.collection = 'plans-11' BEGIN SELECT RAISE(ABORT, 'Fixture failure'); END;
                    """)
            }
            await model.waitForSearchReadyForTesting()

            await model.search.refreshIfStale()

            #expect(await store.saved(.plans(courseId: Kind.courseId))?.coverage == .complete)
            #expect(model.search.indexFailed)
            #expect(model.search.coverageIncomplete)
            #expect(model.search.indexedAt == nil)
        }
    }

    private func changeIndex(of store: SnapshotStore, _ sql: String) async throws {
        let snapshot = await store.fileURL(for: Kind.plans.key)
        let database = snapshot.deletingLastPathComponent().appendingPathComponent("search.sqlite")
        var db: OpaquePointer?
        let opened = sqlite3_open(database.path, &db)
        defer { sqlite3_close(db) }
        try #require(opened == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    /// Search must not advise a rebuild then, which deletes an index that still answers.
    @Test func aFullDiskLeavesTheIndexInUseAndWhatIsMissingComesLater() async throws {
        // A table that has used its last row ID answers as a full disk does.
        func fillDisk(for group: String) -> String {
            """
            CREATE TABLE IF NOT EXISTS fixture_full(id INTEGER PRIMARY KEY AUTOINCREMENT, value);
            INSERT OR IGNORE INTO fixture_full(id) VALUES (9223372036854775807);
            CREATE TRIGGER fixture_disk_full BEFORE INSERT ON search_records
            WHEN NEW.collection = '\(group)' BEGIN INSERT INTO fixture_full(value) VALUES (1); END;
            """
        }
        let freeDisk = "DROP TRIGGER fixture_disk_full;"
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model) { store in
                try await seedOnlyCourse(store)
                _ = try await store.searchDatabase()
                try await changeIndex(of: store, fillDisk(for: "plans-11"))
            }
            await model.waitForSearchReadyForTesting()
            await model.search.refreshIfStale()
            #expect(!model.search.indexFailed)
            #expect(model.search.coverageIncomplete)
            #expect(await planHits(model).isEmpty)

            try await changeIndex(of: store, freeDisk)
            await model.search.refreshIfStale()
            #expect(await !planHits(model).isEmpty)
            #expect(!model.search.coverageIncomplete)

            // The disk fills after the walk, as a screen puts in a folder it read.
            func coursePage() async -> [SearchHit] {
                await model.search.find("Course page", scope: .course(11), kinds: [.material], fileExtension: nil)
            }
            let listing = try #require(await store.saved(.folder(courseId: 11, folderId: nil))).records
            try await model.search.index?.removeGroups(prefix: "resources-11-")
            try #require(await coursePage().isEmpty)
            try await changeIndex(of: store, fillDisk(for: "resources-11-root"))
            #expect(await !model.search.indexFolder(PagedResult(items: listing, isComplete: true), courseId: 11,
                                                    folderId: nil, context: nil))
            #expect(!model.search.indexFailed)
            #expect(model.search.coverageIncomplete)
            await model.search.load()
            #expect(model.search.coverageIncomplete, "The next launch knows too")

            try await changeIndex(of: store, freeDisk)
            await model.search.refreshIfStale()
            #expect(await !coursePage().isEmpty)
            #expect(!model.search.coverageIncomplete)
        }
    }

    /// A folder a search crawl saved is the folder Materials shows: fresh, so opening it reads nothing,
    /// and saved by the same rules as a Materials read.
    @Test func folderSavedBySearchIsTheFolderMaterialsShows() async throws {
        let transport = specTransport { _ in nil }
        try await withSearchReadyModel(transport: transport) { model in
            let (store, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            await model.search.refreshIfStale()
            let reads = transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count
            try #require(reads > 0)
            let bySearch = try #require(await store.load(Resource.self, collection: Kind.folder.key))

            await Kind.folder.load(model)
            #expect(transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count == reads)
            #expect(Kind.folder.state(model)?.lastSuccess != nil)
            #expect(Kind.folder.shown(model)?.isEmpty == false)

            await model.content.refreshFolder(courseId: Kind.courseId, folderId: nil)
            let byMaterials = try #require(await store.load(Resource.self, collection: Kind.folder.key))
            #expect(byMaterials.lastSuccess > bySearch.lastSuccess)
            #expect(bySearch.coverage == byMaterials.coverage)
            #expect(bySearch.recordVersion == byMaterials.recordVersion)
            #expect(bySearch.records == byMaterials.records)
        }
    }

    @Test func searchCrawlReusesTheFreshFolderSavedByMaterials() async throws {
        let transport = specTransport { _ in nil }
        try await withSearchReadyModel(transport: transport) { model in
            let (store, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            await Kind.folder.load(model)
            let reads = transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count
            try #require(reads == 1)
            let folder = SnapshotCollection.folder(courseId: Kind.courseId, folderId: nil)
            let saved = try #require(await store.saved(folder))

            await model.search.refreshIfStale()

            #expect(transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count == reads)
            #expect(await store.saved(folder)?.lastSuccess == saved.lastSuccess)
            #expect(transport.requests.contains { $0.routeTemplate == "courses/{id}/folders/{id}/resources/v1" })
        }
    }

    @Test func aCourseWithManyFoldersIsIndexedInOneWalk() async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case Kind.folder.route:
                let folders = (9001...9030).map { #"{"ElementId":\#($0),"ElementType":"Folder","Title":"Week \#($0)"}"# }
                return .json(#"{"Resources":\#(FixtureResponses.page(folders.joined(separator: ","), count: 30))}"#)
            case "courses/{id}/folders/{id}/resources/v1" where request.path.contains("/9030/"):
                return .json(#"{"Resources":\#(FixtureResponses.page(#"{"ElementId":9100,"ElementType":"LearningToolElement","Title":"Last handout.pdf"}"#, count: 1))}"#)
            default: return nil
            }
        }
        try await withSearchReadyModel(transport: transport) { model in
            _ = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            await model.search.refreshIfStale()
            #expect(await !model.search.find("Last handout", scope: .course(11), kinds: [.material], fileExtension: nil).isEmpty)
            #expect(!model.search.coverageIncomplete)
        }
    }

    /// Its parent no longer lists it, and nothing reads it again.
    @Test func aFolderTheTeacherRemovedLeavesSearchWithEverythingInIt() async throws {
        struct Cursor: Codable, Sendable {
            struct Folder: Codable, Sendable { var id: Int?, context: String }
            var pending: [Folder], visited: Set<Int>
        }
        func folder(_ id: Int, _ title: String) -> Resource { Resource(elementId: id, elementType: "Folder", title: title) }
        func file(_ id: Int, _ title: String) -> Resource { Resource(elementId: id, elementType: "LearningToolElement", title: title) }
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            func list(_ items: [Resource], in folder: Int?) async -> Bool {
                await model.search.indexFolder(PagedResult(items: items, isComplete: true), courseId: 11, folderId: folder, context: nil)
            }
            func isFound(_ title: String) async -> Bool {
                await !model.search.find(title, scope: .course(11), kinds: [.material], fileExtension: nil).isEmpty
            }
            // An earlier walk found a folder, with another inside, that the site no longer lists.
            try #require(await list([folder(9002, "Samples"), file(9011, "Fieldwork map.pdf")], in: 9001))
            try #require(await list([file(9012, "Sampling sheet.pdf")], in: 9002))
            await model.search.refreshIfStale()
            #expect(await !isFound("Fieldwork map"))
            #expect(await !isFound("Sampling sheet"))
            #expect(await isFound("Notes"), "What the site still lists stays")

            // A walk left halfway goes on after the teacher added a folder and the student opened it.
            try #require(await list([folder(701, "Week one"), folder(9003, "Extra")], in: nil))
            try #require(await list([file(9013, "Late handout.pdf")], in: 9003))
            try await store.save([Cursor(pending: [.init(id: 701, context: "Course one")], visited: [])],
                                 collection: "search-folders-11", coverage: .incomplete, checkpoint: nil, at: Date())
            await model.search.changeCoverage()
            #expect(!model.search.coverageIncomplete)
            #expect(await isFound("Late handout"))
        }
    }

    @Test func cancellingFolderOrPlansLoadAfterFreshReadStillIndexesForSearch() async throws {
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            let courseId = Kind.courseId
            let folderKey = AppModel.folderKey(courseId: courseId, folderId: nil)

            let folderLoad = Task { await model.content.loadFolder(courseId: courseId, folderId: nil) }
            withObservationTracking {
                _ = model.content.resources[folderKey]
            } onChange: {
                folderLoad.cancel()
            }
            await folderLoad.value

            try #require(await store.saved(.folder(courseId: courseId, folderId: nil)) != nil)
            let folderHits = await model.search.find("Syllabus", scope: .course(courseId), kinds: [.material], fileExtension: nil)
            #expect(!folderHits.isEmpty)

            let plansLoad = Task { await model.content.loadPlans(courseId: courseId) }
            // The plans show twice: without their reading lists, then as read and saved.
            withObservationTracking {
                _ = model.content.plans[courseId]
            } onChange: {
                MainActor.assumeIsolated {
                    withObservationTracking { _ = model.content.plans[courseId] } onChange: { plansLoad.cancel() }
                }
            }
            await plansLoad.value

            try #require(await store.saved(.plans(courseId: courseId)) != nil)
            let planHits = await model.search.find("Week one", scope: .course(courseId), kinds: [.plan], fileExtension: nil)
            #expect(!planHits.isEmpty)
        }
    }

    @Test func conversationsShowSavedRowsBeforeRefreshAndAcceptAnEmptyResult() async throws {
        enum Answer { case replaced, unavailable, empty }
        let answer = OSAllocatedUnfairLock(initialState: Answer.replaced)
        let route = "instantmessages/messagethreads/v4"
        let transport = GatedTransport(route: route, fallback: specTransport { request in
            guard request.routeTemplate == route else { return nil }
            switch answer.withLock({ $0 }) {
            case .replaced: return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":5}]},"HasMore":false}"#)
            case .unavailable: return .json("{}", status: 403)
            case .empty: return .json(#"{"Threads":{"EntityArray":[]},"HasMore":false}"#)
            }
        })
        try await withSearchReadyModel(transport: transport) { model in
            let store = try #require(model.account?.snapshots)
            let key = "message-conversations"
            let old = try await ItslearningClient(transport: FixtureTransport()).messageThreads().threads
            try await store.save(old, collection: key, coverage: .complete, checkpoint: nil, at: Self.savedAt(600))
            let loader = ConversationLoader()
            transport.arm()
            let load = Task { await loader.load(using: model) }
            await transport.gate.waitUntilStarted()
            #expect(loader.records == old)
            transport.gate.resume()
            await load.value

            let replacement = try #require(await store.load(MessageThread.self, collection: key))
            #expect(replacement.records.map(\.threadId) == [5])
            #expect(loader.records == replacement.records)

            answer.withLock { $0 = .unavailable }
            await loader.refresh(using: model)
            guard case .failed = loader.state.phase else { Issue.record("Expected a refresh error"); return }
            #expect(loader.records == replacement.records)
            #expect(await store.load(MessageThread.self, collection: key)?.lastSuccess == replacement.lastSuccess)

            answer.withLock { $0 = .empty }
            await loader.refresh(using: model)
            #expect(loader.records.isEmpty)
            #expect(loader.state.phase == .idle)
            #expect(await store.load(MessageThread.self, collection: key)?.records == [])
        }
    }

    @Test func conversationsKeepTheLastCursorWhenTheBoundaryRepeats() async throws {
        let route = "instantmessages/messagethreads/v4"
        let transport = specTransport { request in
            guard request.routeTemplate == route else { return nil }
            let cursor = request.query.first { $0.name == "fromSortIndex" }?.value
            switch cursor {
            case nil: return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":3,"SortIndex":30}]},"HasMore":true}"#)
            case "30", "20": return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":2,"SortIndex":20}]},"HasMore":true}"#)
            default: return .json("{}", status: 403)
            }
        }
        try await withSearchReadyModel(transport: transport) { model in
            let loader = ConversationLoader()
            await loader.load(using: model)
            await loader.loadMore(using: model)
            #expect(loader.cursor == 20)
            #expect(loader.pageError == nil)
            await loader.loadMore(using: model)
            #expect(loader.records.map(\.threadId) == [3, 2])
            #expect(loader.cursor == 20)
            #expect(loader.pageError != nil)
            #expect(transport.requests.filter { $0.routeTemplate == route }.map {
                $0.query.first { $0.name == "fromSortIndex" }?.value
            } == [nil, "30", "20"])
        }
    }

    enum FolderAnswer: CaseIterable {
        case replaced, firstPageFails, laterPageFails, empty
    }

    @Test(arguments: FolderAnswer.allCases)
    func searchCrawlProtectsTheSavedFolderUntilACompleteRead(answer: FolderAnswer) async throws {
        let route = Kind.folder.route
        let read = specTransport { request in
            guard request.routeTemplate == route else { return nil }
            let page = request.query.first { $0.name == "PageIndex" }?.value
            switch answer {
            case .firstPageFails: return .json("{}", status: 403)
            case .laterPageFails where page == "1": return .json("{}", status: 403)
            case .laterPageFails, .replaced:
                let total = answer == .laterPageFails ? 2 : 1
                return .json(#"{"Resources":{"EntityArray":[{"ElementId":8,"ElementType":"LearningToolElement","Title":"Replacement"}],"Total":\#(total),"CurrentPageIndex":0}}"#)
            case .empty: return .json(#"{"Resources":{"EntityArray":[],"Total":0,"CurrentPageIndex":0}}"#)
            }
        }
        let transport = GatedTransport(route: route, fallback: read)
        try await withSearchReadyModel(transport: transport) { model in
            let id = Kind.courseId
            let folder = SnapshotCollection.folder(courseId: id, folderId: nil)
            let old = [Resource(elementId: 7, elementType: "LearningToolElement", title: "Original")]
            let oldDate = Self.savedAt(600)
            let (store, _) = try await switchToSeededAccount(model) { store in
                try await seedOnlyCourse(store)
                try await store.save(old, collection: folder.key, coverage: .complete, checkpoint: nil, at: oldDate)
            }
            await model.waitForSearchReadyForTesting()
            try #require(await model.search.indexFolder(PagedResult(items: old, isComplete: true), courseId: id,
                                                folderId: nil, context: nil))
            transport.arm()
            let crawl = Task { await model.search.refreshIfStale() }
            await transport.gate.waitUntilStarted()
            #expect(await model.search.find("Original", scope: .course(id), kinds: [.material], fileExtension: nil).count == 1)
            #expect(await store.saved(folder)?.records == old)
            transport.gate.resume()
            await crawl.value

            let after = try #require(await store.saved(folder))
            #expect(after.coverage == .complete)
            switch answer {
            case .replaced:
                #expect(after.records.map(\.elementId) == [8])
                #expect(await model.search.find("Replacement", scope: .course(id), kinds: [.material], fileExtension: nil).count == 1)
            case .empty:
                #expect(after.records.isEmpty)
                #expect(await model.search.find("Original", scope: .course(id), kinds: [.material], fileExtension: nil).isEmpty)
            case .firstPageFails, .laterPageFails:
                #expect(after.records == old)
                #expect(after.lastSuccess == oldDate)
                #expect(model.search.coverageIncomplete)
                #expect(await model.search.find("Original", scope: .course(id), kinds: [.material], fileExtension: nil).count == 1)
            }
            if answer == .laterPageFails {
                #expect(read.requests.contains { $0.routeTemplate == route && $0.query.contains { $0.name == "PageIndex" && $0.value == "1" } })
            }
        }
    }

    /// Two screens ask for one folder, and the first is left before it arrives: the second still gets it.
    @Test func aFolderIsReadForWhoeverStillWantsIt() async throws {
        let transport = GatedTransport(route: Kind.folder.route)
        try await withTestModel(transport: transport) { model in
            transport.arm()
            let left = Task { await model.content.loadFolder(courseId: Kind.courseId, folderId: nil) }
            await transport.gate.waitUntilStarted()
            let stays = Task { await model.content.loadFolder(courseId: Kind.courseId, folderId: nil) }
            await waitUntil { model.content.folderReads.waiters[Kind.folder.key]?.count == 1 }
            try #require(model.content.folderReads.waiters[Kind.folder.key]?.count == 1, "the second screen never waited on the first")
            left.cancel()
            transport.gate.resume()
            _ = await (left.value, stays.value)
            #expect(Kind.folder.shown(model)?.isEmpty == false)
        }
    }

    @Test func searchCrawlCannotSaveAnOldAccountsFolderAfterSwitching() async throws {
        let transport = GatedTransport(route: Kind.folder.route)
        try await withSearchReadyModel(transport: transport) { model in
            let (first, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            transport.arm()
            let crawl = Task { await model.search.refreshIfStale() }
            await transport.gate.waitUntilStarted()
            await model.installVerifiedIdentityForTesting(Person(personId: 2003))
            transport.gate.resume()
            await crawl.value
            let second = try #require(model.account?.snapshots)
            let folder = SnapshotCollection.folder(courseId: Kind.courseId, folderId: nil)
            #expect(await first.saved(folder) == nil)
            #expect(await second.saved(folder) == nil)
            #expect(model.search.indexedAt == nil)
        }
    }

    @Test func previousAccountsFolderCannotRetitleTheCurrentAccountsSearchDocument() async throws {
        try await withSearchReadyModel { model in
            let oldSearch = try #require(model.account?.search)
            _ = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            let courseId = Kind.courseId
            await model.content.loadFolder(courseId: courseId, folderId: nil)
            let key = AppModel.folderKey(courseId: courseId, folderId: nil)
            let current = try #require(model.content.resources[key]?.first { $0.title == "Syllabus.pdf" })
            await model.files.download(current)
            await model.waitForDocumentSearchForTesting()
            let before = await model.search.find("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            try #require(before.first { $0.document != nil }?.title == current.title)

            var previous = current
            previous.title = "Previous account document"
            let indexed = await oldSearch.indexFolder(PagedResult(items: [previous], isComplete: true), courseId: courseId,
                                                   folderId: nil, context: nil)
            #expect(!indexed)
            await model.waitForDocumentSearchForTesting()

            let after = await model.search.find("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            #expect(after.first { $0.document != nil }?.title == current.title)
        }
    }

    @Test func unchangedSearchGroupsDoNotAnnounceChanges() async throws {
        try await withSearchReadyModel { model in
            let groups = (0..<73).map { group in
                (0..<10).map { item in
                    SearchHit(id: "fixture-\(group)-\(item)", kind: .plan, title: "Week \(item)",
                              detail: String(repeating: "Seminar reading and exercises. ", count: 15))
                }
            }
            func refresh() async throws {
                for (number, hits) in groups.enumerated() {
                    let success = await model.search.indexGroup("fixture-\(number)", hits: hits, complete: true)
                    try #require(success)
                }
            }
            try await refresh()
            let revision = model.search.revision
            try await refresh()
            #expect(model.search.revision == revision)
        }
    }

    @Test func alternatingFolderAndPlanEnrichKeepsSearchRevisionUnchanged() async throws {
        try await withSearchReadyModel { model in
            _ = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            let courseId = Kind.courseId
            await model.content.loadFolder(courseId: courseId, folderId: nil)
            let key = AppModel.folderKey(courseId: courseId, folderId: nil)
            var folderResource = try #require(model.content.resources[key]?.first { $0.title == "Syllabus.pdf" })
            folderResource.courseId = courseId
            folderResource.path = "Course / Folder"
            folderResource.active = true
            folderResource.isTopicOrPlanFolder = false

            await model.files.download(folderResource)
            await model.waitForDocumentSearchForTesting()
            let asset = try #require(model.files.saved[folderResource.id])

            model.search.queueDocument(asset, resource: folderResource)
            await model.waitForDocumentSearchForTesting()
            let revision = model.search.revision

            let planResource = Resource(
                elementId: folderResource.elementId, elementType: folderResource.elementType,
                title: folderResource.title, courseId: courseId, url: folderResource.url
            )
            model.search.queueDocument(asset, resource: planResource)
            await model.waitForDocumentSearchForTesting()
            model.search.queueDocument(asset, resource: folderResource)
            await model.waitForDocumentSearchForTesting()
            #expect(model.search.revision == revision)
        }
    }

    @Test func searchCrawlKeepsRecentThreadsWhenTheBoundaryRepeats() async throws {
        let repeating = OSAllocatedUnfairLock(initialState: false)
        let route = "instantmessages/messagethreads/v4"
        let transport = specTransport { request in
            guard request.routeTemplate == route else { return nil }
            if repeating.withLock({ $0 }) {
                return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":3,"SortIndex":30}]},"HasMore":true}"#)
            }
            return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":4,"SortIndex":40,"Name":"Example thread"}]},"HasMore":false}"#)
        }
        try await withSearchReadyModel(transport: transport) { model in
            let store = try #require(model.account?.snapshots)
            let key = "search-recent-threads"
            await model.search.refreshIfStale()
            let saved = try #require(await store.load(MessageThread.self, collection: key))
            try #require(saved.records.map(\.threadId) == [4])

            repeating.withLock { $0 = true }
            await model.search.changeCoverage()

            #expect(model.search.coverageIncomplete)
            #expect(transport.requests.filter { $0.routeTemplate == route }.map {
                $0.query.first { $0.name == "fromSortIndex" }?.value
            } == [nil, nil, "30"])
            #expect(await model.search.find("Example thread", scope: .everywhere, kinds: [.message], fileExtension: nil).count == 1)
            #expect(await store.load(MessageThread.self, collection: key)?.records == saved.records)
            #expect(await model.search.savedThread(id: 4) == saved.records.first)
            #expect(await model.search.savedThread(id: 3)?.threadId == 3)

            repeating.withLock { $0 = false }
            await model.search.changeCoverage()
            #expect(await model.search.savedThread(id: 3) == nil)
        }
    }

    @Test func conversationContinuationFromPreviousAccountCannotReplaceEitherSnapshot() async throws {
        let route = "instantmessages/messagethreads/v4"
        let transport = GatedTransport(route: route, fallback: specTransport { request in
            guard request.routeTemplate == route else { return nil }
            if request.query.contains(where: { $0.name == "fromSortIndex" }) {
                return .json(#"{"Threads":{"EntityArray":[]},"HasMore":false}"#)
            }
            return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":500,"SortIndex":30}]},"HasMore":true}"#)
        })
        try await withSearchReadyModel(transport: transport) { model in
            let first = try #require(model.account?.snapshots)
            let second = SnapshotStore(rootDirectory: model.localDataRoot, accountKey: "1-2002")
            let key = "message-conversations"
            let threads = try await ItslearningClient(transport: FixtureTransport()).messageThreads().threads
            let savedAt = Self.savedAt(600)
            try await first.save(threads, collection: key, coverage: .recentWindow, checkpoint: nil, at: savedAt)
            try await second.save([MessageThread](), collection: key, coverage: .complete, checkpoint: nil, at: savedAt)
            let loader = ConversationLoader()
            await loader.load(using: model)
            try #require(loader.records.map(\.threadId) == [500])
            try #require(loader.cursor == 30)

            transport.arm()
            let continuation = Task { await loader.loadMore(using: model) }
            await transport.gate.waitUntilStarted()
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            transport.gate.resume()
            await continuation.value

            #expect(await first.load(MessageThread.self, collection: key)?.records == threads)
            let newAccount = try #require(await second.load(MessageThread.self, collection: key))
            #expect(newAccount.records.isEmpty)
            #expect(newAccount.lastSuccess == savedAt)
        }
    }

    /// A read the first account started never reaches the account that replaced it.
    @Test(arguments: Kind.allCases)
    func readFromThePreviousAccountIsDropped(kind: Kind) async throws {
        let transport = GatedTransport(route: kind.route)
        try await withSearchReadyModel(transport: transport) { model in
            let other = SnapshotStore(rootDirectory: model.localDataRoot, accountKey: "1-2002")
            transport.arm()
            let refresh = Task {
                switch kind {
                case .courses: await model.courses.refresh()
                case .tasks: await model.tasks.refresh()
                case .updates: await model.content.refreshUpdates(courseId: Kind.courseId)
                case .plans: await model.content.loadPlans(courseId: Kind.courseId, force: true)
                case .folder: await model.content.refreshFolder(courseId: Kind.courseId, folderId: nil)
                }
            }
            await transport.gate.waitUntilStarted()
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            transport.gate.resume()
            await refresh.value

            #expect(kind.shown(model) == nil)
            #expect(kind.state(model)?.phase ?? .idle == .idle)
            #expect(kind.state(model)?.lastSuccess == nil)
            #expect(await kind.savedLastSuccess(other) == nil)
        }
    }

    /// A screen that is still open reads for itself when the read it waited for is cancelled with another screen.
    @Test(arguments: [Kind.updates, .plans])
    func aCourseReadIsTakenOverByWhoeverStillWantsIt(kind: Kind) async throws {
        let transport = GatedTransport(route: kind.route)
        try await withTestModel(transport: transport) { model in
            @MainActor func read() async {
                if kind == .updates { await model.content.refreshUpdates(courseId: Kind.courseId) } else { await kind.load(model) }
            }
            transport.arm()
            let left = Task { await read() }
            await transport.gate.waitUntilStarted()
            let stays = Task { await read() }
            @MainActor func waiting() -> Int? {
                (kind == .updates ? model.content.updatesReads.waiters : model.content.plansReads.waiters)[Kind.courseId]?.count
            }
            await waitUntil { waiting() == 1 }
            try #require(waiting() == 1, "the second screen never waited on the first")
            left.cancel()
            transport.gate.resume()
            _ = await (left.value, stays.value)
            #expect(kind.state(model)?.lastSuccess != nil)
            #expect(kind.shown(model)?.isEmpty == false)
        }
    }

    /// The read finished, though its partial answer was not taken: nobody who waited reads the same again.
    @Test(arguments: [Kind.plans, .folder])
    func aPartialAnswerThatIsNotTakenServesEveryoneWhoWaited(kind: Kind) async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let partial = specTransport { request in
            guard request.routeTemplate == kind.route else { return nil }
            reads.withLock { $0 += 1 }
            return kind.partialPage
        }
        let transport = GatedTransport(route: kind.route, fallback: partial)
        try await withSearchReadyModel(transport: transport) { model in
            let (_, ids) = try await switchToSeededAccount(model) { try await kind.seed($0, at: Self.savedAt(3600)) }
            await model.waitForSearchReadyForTesting()
            @MainActor func waiting() -> Int? {
                kind == .plans ? model.content.plansReads.waiters[Kind.courseId]?.count : model.content.folderReads.waiters[kind.key]?.count
            }
            reads.withLock { $0 = 0 }
            transport.arm()
            let first = Task { await kind.load(model) }
            await transport.gate.waitUntilStarted()
            let others = (0..<3).map { _ in Task { await kind.load(model) } }
            await waitUntil { waiting() == 3 }
            try #require(waiting() == 3, "the others never waited on the first")
            transport.gate.resume()
            await first.value
            for other in others { await other.value }
            #expect(reads.withLock { $0 } == 1)
            #expect(kind.shown(model) == ids.saved)
        }
    }

    /// The person begins signing in again while a star change is out. Its 401 belongs to the session that is over.
    @Test func aStarRefusedAfterANewSignInBeganSaysNothingAboutIt() async throws {
        let site = GatedTransport(route: "courses/{id}/toggleFavorite/v1", writeStatus: 401)
        try await withTestModel(transport: site) { model in
            await model.courses.refresh()
            let courses = model.courses
            let course = try #require(courses.all.first { $0.courseId == 11 })
            site.arm()
            let toggle = Task { try await courses.toggleActive(course) }
            await site.gate.waitUntilStarted()
            _ = model.beginBrowserSignInForTesting { _ in }
            site.gate.resume()
            _ = await toggle.result
            #expect(model.sessionNotice == nil)
        }
    }

    /// A starred list read before the star was changed must not undo it.
    @Test func aStarredReadFromBeforeTheChangeIsDropped() async throws {
        let site = AnsweredThenHeldTransport(route: "courses/cards/starred/v1")
        try await withTestModel(transport: site) { model in
            await model.courses.refresh()
            await model.courses.refreshStarred()
            try #require(model.courses.starred == [12])
            let course = try #require(model.courses.all.first { $0.courseId == 11 })

            site.arm()
            let before = Task { await model.courses.refreshStarred() }
            await site.gate.waitUntilStarted()
            let toggle = Task { try await model.courses.toggleActive(course) }
            await waitUntil { model.courses.starred == [11, 12] }
            site.gate.resume()
            await before.value
            try await toggle.value
            #expect(model.courses.starred == [11, 12])
            let saved = await model.account?.snapshots.saved(SnapshotCollection<StoredId>.starred)
            #expect(Set(saved?.records.map(\.value) ?? []) == [11, 12])
        }
    }

    /// Archived courses are switched on while the crawl reads its only course.
    @Test func archivedCoursesSwitchedOnDuringTheLastReadAreIndexed() async throws {
        let key = "LaerIndexArchivedCourses"
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) } }
        defaults.set(false, forKey: key)
        let transport = GatedTransport(route: Kind.plans.route)
        try await withSearchReadyModel(transport: transport) { model in
            await model.courses.refresh()
            model.courses.starred = [12]
            transport.arm()
            let crawl = Task { await model.search.refreshIfStale() }
            await transport.gate.waitUntilStarted()
            defaults.set(true, forKey: key)
            await model.search.changeCoverage()
            transport.gate.resume()
            await crawl.value
            await waitUntil { !model.search.isIndexing && model.search.indexedAt != nil }

            #expect(await model.account?.snapshots.saved(.plans(courseId: 11)) != nil)
            let hits = await model.search.find("Week one", scope: .course(11), kinds: [.plan], fileExtension: nil)
            #expect(!hits.isEmpty)
            #expect(model.search.indexedAt != nil)
        }
    }

    @Test func aWalkWithoutACourseListIsNotComplete() async throws {
        try await withSearchReadyModel { model in
            try #require(model.courses.state.lastSuccess == nil)
            await model.search.refreshIfStale()
            #expect(model.search.coverageIncomplete)
            #expect(model.search.indexedAt == nil)
        }
    }

    /// With archived courses left out of search, starring one brings it in at once.
    @Test func aCourseStarredAfterAWalkIsIndexedRightAway() async throws {
        try await withArchivedCoursesLeftOut {
            try await withSearchReadyModel { model in
                await model.courses.refresh()
                model.courses.starred = [12]
                await model.search.refreshIfStale()
                try #require(model.search.indexedAt != nil)
                #expect(await planHits(model).isEmpty)

                try await model.courses.toggleActive(try #require(model.courses.all.first { $0.courseId == 11 }))
                await waitUntil { await !planHits(model).isEmpty }
                #expect(await !planHits(model).isEmpty)
                await waitUntil { !model.search.isIndexing }
                #expect(!model.search.coverageIncomplete)
            }
        }
    }

    /// A course the student was given while Laer stayed open.
    @Test func aCourseGainedAfterAWalkIsIndexedWithTheNextCourseList() async throws {
        let isGained = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/v4", !isGained.withLock({ $0 }) else { return nil }
            return .json(FixtureResponses.page(#"{"CourseId":12,"Title":"Course two","Url":"/Course/12"}"#, count: 1))
        }
        try await withSearchReadyModel(transport: transport) { model in
            await model.courses.refresh()
            try #require(model.courses.all.map(\.courseId) == [12])
            await model.search.refreshIfStale()
            try #require(model.search.indexedAt != nil)

            isGained.withLock { $0 = true }
            await model.courses.refresh()
            try #require(model.courses.all.contains { $0.courseId == 11 })
            await model.search.refreshIfStale()
            #expect(await !planHits(model).isEmpty)
        }
    }

    /// Laer is quit before the course has been read.
    @Test(arguments: [false, true])
    func aCourseNeverReadKeepsSearchIncompleteAtTheNextLaunch(archived: Bool) async throws {
        try await withArchivedCoursesLeftOut {
            try await withSearchReadyModel { model in
                await model.courses.refresh()
                model.courses.starred = [12]
                await model.search.refreshIfStale()
                try #require(!model.search.coverageIncomplete)
                if archived {
                    UserDefaults.standard.set(true, forKey: "LaerIndexArchivedCourses")
                } else {
                    model.courses.starred = [11, 12]
                }
                await model.search.load()
                #expect(model.search.coverageIncomplete)
            }
        }
    }

    /// Versions before this one did not save which courses they had read, and one may have come since. One walk settles it.
    @Test func coverageSavedByAnEarlierVersionIsWalkedOnce() async throws {
        struct EarlierCoverage: Codable { var hasPendingWork: Bool }
        let transport = specTransport { _ in nil }
        try await withSearchReadyModel(transport: transport) { model in
            let (store, _) = try await switchToSeededAccount(model, seedOnlyCourse)
            await model.waitForSearchReadyForTesting()
            await model.search.refreshIfStale()
            try #require(model.search.indexedAt != nil)
            try await store.save([EarlierCoverage(hasPendingWork: false)], collection: "search-coverage",
                                 coverage: .complete, checkpoint: nil, at: Date())
            await model.installVerifiedIdentityForTesting(Person(personId: 2003))
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            await model.waitForSearchReadyForTesting()
            #expect(model.search.coverageIncomplete)
            var reads = transport.requests.count
            await model.search.refreshIfStale()
            #expect(transport.requests.count > reads)
            #expect(!model.search.coverageIncomplete)
            reads = transport.requests.count
            await model.search.refreshIfStale()
            #expect(transport.requests.count == reads)
        }
    }

    /// Stars set one after another, five hours after the last full walk.
    @Test func newlyStarredCoursesAreReadAloneAndDoNotPutOffTheNextFullWalk() async throws {
        struct Coverage: Codable { var hasPendingWork: Bool, courses: Set<Int> }
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1", request.path.contains("/11/") else { return nil }
            return .json(FixtureResponses.page(#"{"LightBulletinId":501,"Text":"Answers","ResourcesCount":1}"#, count: 1))
        }
        try await withArchivedCoursesLeftOut {
            try await withSearchReadyModel(transport: transport) { model in
                await model.courses.refresh()
                model.courses.starred = [12]
                await model.search.refreshIfStale()
                let walked = Self.savedAt(5 * 60 * 60)
                try await model.account?.snapshots.save([Coverage(hasPendingWork: false, courses: [12])], collection: "search-coverage",
                                                        coverage: .complete, checkpoint: nil, at: walked)
                await model.search.load()
                try #require(model.search.indexedAt == walked && !model.search.coverageIncomplete)

                let before = transport.requests.count
                let others = model.courses.all.map(\.courseId).filter { $0 != 12 }
                try #require(others.count > 1 && others.contains(11))
                for id in others {
                    model.courses.starred.insert(id)
                    model.search.indexNewCourses()
                    await Task.yield()
                }
                await waitUntil { !model.search.isIndexing && !model.search.coverageIncomplete }
                #expect(!model.search.coverageIncomplete)
                #expect(await !planHits(model).isEmpty)
                let reads = transport.requests.dropFirst(before)
                #expect(reads.contains { $0.routeTemplate == "courses/bulletins/{id}/elements/v1" && $0.path.contains("/501/") })
                #expect(reads.filter { $0.path.contains("/12/") || !$0.routeTemplate.hasPrefix("course") }.map(\.routeTemplate) == [])
                #expect(model.search.indexedAt == walked)
                await model.search.load()
                #expect(model.search.indexedAt == walked && !model.search.coverageIncomplete)
            }
        }
    }

    /// Such a course is tried again with the next full refresh, not each time Laer looks for something stale.
    @Test func aNewCourseThatCannotBeReadIsNotAskedForOverAndOver() async throws {
        let refuses = OSAllocatedUnfairLock(initialState: true)
        let transport = specTransport { request in
            guard request.routeTemplate == Kind.plans.route, request.path.contains("/11/"), refuses.withLock({ $0 }) else { return nil }
            return .json("{}", status: 500)
        }
        try await withArchivedCoursesLeftOut {
            try await withSearchReadyModel(transport: transport) { model in
                await model.courses.refresh()
                model.courses.starred = [12]
                await model.search.refreshIfStale()
                try #require(model.search.indexedAt != nil)
                model.courses.starred = [11, 12]
                await model.search.refreshIfStale()
                #expect(model.search.coverageIncomplete)
                let reads = transport.requests.count
                model.search.indexNewCourses()
                try await Task.sleep(for: .milliseconds(50))
                #expect(transport.requests.count == reads)

                // Nor with each new star.
                let next = try #require(model.courses.all.map(\.courseId).first { ![11, 12].contains($0) })
                model.courses.starred.insert(next)
                model.search.indexNewCourses()
                await waitUntil { !model.search.isIndexing && transport.requests.count > reads }
                let asked = transport.requests.dropFirst(reads).map(\.path)
                #expect(asked.contains { $0.contains("/\(next)/") })
                #expect(asked.filter { $0.contains("/11/") } == [])
                #expect(model.search.coverageIncomplete)

                refuses.withLock { $0 = false }
                await model.search.refreshIfStale()
                #expect(!model.search.coverageIncomplete)
                #expect(await !planHits(model).isEmpty)
            }
        }
    }

    /// Work behind an earlier refresh, such as saving readings, can go on for minutes.
    @Test func aCourseGainedWhileAnEarlierRefreshIsStillWorkingIsIndexed() async throws {
        let isGained = OSAllocatedUnfairLock(initialState: false)
        let transport = GatedTransport(route: "courses/{id}/topics/v1", fallback: specTransport { request in
            // Both courses are starred.
            if request.routeTemplate == "courses/cards/starred/v1" {
                return .json(FixtureResponses.page(#"{"CourseId":11},{"CourseId":12}"#, count: 2))
            }
            guard request.routeTemplate == "courses/v4", !isGained.withLock({ $0 }) else { return nil }
            return .json(FixtureResponses.page(#"{"CourseId":12,"Title":"Course two","Url":"/Course/12"}"#, count: 1))
        })
        try await withSearchReadyModel(transport: transport) { model in
            await model.courses.refresh()
            await model.courses.refreshStarred()
            await model.search.refreshIfStale()
            try #require(model.search.indexedAt != nil)
            transport.arm()
            await model.refreshAll()
            await transport.gate.waitUntilStarted()

            isGained.withLock { $0 = true }
            await model.refreshAll()
            try #require(model.courses.active.map(\.courseId).sorted() == [11, 12])
            await waitUntil { await !planHits(model).isEmpty }
            #expect(await !planHits(model).isEmpty)
            transport.gate.resume()
        }
    }

    private func planHits(_ model: AppModel) async -> [SearchHit] {
        await model.search.find("Week one", scope: .course(11), kinds: [.plan], fileExtension: nil)
    }

    private func withArchivedCoursesLeftOut(_ body: () async throws -> Void) async throws {
        let key = "LaerIndexArchivedCourses"
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) } }
        defaults.set(false, forKey: key)
        try await body()
    }

    /// A file macOS would not let Laer read at one launch is read at the next.
    @Test func aSavedFileThatCouldNotBeReadIsSearchedOnceItCan() async throws {
        try await withSearchReadyModel { model in
            let downloads = DownloadStore(rootDirectory: model.localDataRoot, accountKey: "1-2002")
            let staged = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
            try Data("Synthetic marginalia".utf8).write(to: staged)
            let asset = try await downloads.commit(stagedFile: staged, resourceKey: "notes", suggestedName: "Notes.txt",
                                                   contentType: "text/plain", at: Date())
            let path = await downloads.fileURL(for: asset).path
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            await model.waitForSearchReadyForTesting()
            func hits() async -> [SearchHit] {
                await model.search.find("marginalia", scope: .everywhere, kinds: [], fileExtension: nil)
            }
            #expect(await hits().isEmpty)

            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            await model.search.load()
            await model.waitForDocumentSearchForTesting()
            #expect(await hits().count == 1)
        }
    }

    /// The saved file stays, but the text of a course the student lost does not come back at the next launch.
    @Test func aLostCoursesSavedFileStaysOutOfSearchAfterALaunch() async throws {
        let isLost = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/v4", isLost.withLock({ $0 }) else { return nil }
            return .json(FixtureResponses.page(#"{"CourseId":12,"Title":"Course two","Url":"/Course/12"}"#, count: 1))
        }
        try await withSearchReadyModel(transport: transport) { model in
            await model.courses.refresh()
            await model.content.loadFolder(courseId: Kind.courseId, folderId: nil)
            var file = try #require(model.content.resources[Kind.folder.key]?.first { $0.title == "Syllabus.pdf" })
            file.courseId = Kind.courseId
            await model.files.download(file)
            await model.waitForDocumentSearchForTesting()
            func hits() async -> [SearchHit] {
                await model.search.find("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            }
            try #require(await hits().contains { $0.document != nil })

            isLost.withLock { $0 = true }
            await model.courses.refresh()
            try #require(model.courses.all.map(\.courseId) == [12])
            #expect(await hits().isEmpty)

            await model.search.load()
            await model.waitForDocumentSearchForTesting()
            #expect(await hits().isEmpty)
            #expect(model.files.saved[file.id] != nil)
        }
    }
}

/// The fixture app's routes, where one armed route waits for the test before it answers.
final class GatedTransport: WriteTransport, Sendable {
    let gate = SuspendedOperation()
    private let route: String
    private let armed = OSAllocatedUnfairLock(initialState: false)
    private let base: any ReadTransport

    private let writeStatus: Int

    /// `writeStatus` answers every write.
    init(route: String, fallback: any ReadTransport = FixtureTransport(), writeStatus: Int = 200) {
        self.route = route
        self.writeStatus = writeStatus
        base = fallback
    }

    /// Holds the route's next read until `gate.resume()`.
    func arm() { armed.withLock { $0 = true } }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        await hold(request.routeTemplate)
        return try await base.send(request)
    }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        await hold(request.routeTemplate)
        return .json("{}", status: writeStatus)
    }

    private func hold(_ asked: String) async {
        let held = asked == route && armed.withLock { armed in
            defer { armed = false }
            return armed
        }
        if held { await gate.pause() }
    }
}

/// The fixture app's routes, where the armed route's next answer is made at once but held until `gate.resume()`,
/// so it says what was true before anything the test does meanwhile.
final class AnsweredThenHeldTransport: WriteTransport, Sendable {
    let gate = SuspendedOperation()
    private let route: String
    private let armed = OSAllocatedUnfairLock(initialState: false)
    let base = FixtureTransport()

    init(route: String) { self.route = route }

    func arm() { armed.withLock { $0 = true } }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        try await hold(request.routeTemplate) { try await base.send(request) }
    }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        try await hold(request.routeTemplate) { try await base.sendWrite(request) }
    }

    private func hold(_ asked: String, _ answer: () async throws -> ReadResponse) async throws -> ReadResponse {
        let held = asked == route && armed.withLock { armed in
            defer { armed = false }
            return armed
        }
        let response = try await answer()
        if held { await gate.pause() }
        return response
    }
}
