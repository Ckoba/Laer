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
            #expect(model.coursesState.lastSuccess != nil)
            #expect(model.tasksState.lastSuccess != nil)
            #expect(model.updatesState[Kind.courseId]?.lastSuccess != nil)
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
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
                                  backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            var texts: [String] = []
            @MainActor func says(_ text: String) -> Bool { texts.contains { $0.contains(text) } }
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                texts = AccessibilityTree.texts(in: host)
                if says("Field report"), says("Not graded") || says("had a problem") { break }
                try await Task.sleep(for: .milliseconds(20))
            }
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
            case .tasks: await model.loadTasks()
            case .updates: await model.loadUpdates(courseId: courseId)
            case .plans: await model.loadPlans(courseId: courseId)
            case .folder: await model.loadFolder(courseId: courseId, folderId: nil)
            }
        }

        /// The IDs on screen, or nil when nothing is.
        @MainActor func shown(_ model: AppModel, courseId: Int = Self.courseId) -> [Int]? {
            switch self {
            case .courses: model.courses.isEmpty ? nil : model.courses.map(\.courseId)
            case .tasks: model.tasks.isEmpty ? nil : model.tasks.map(\.taskId)
            case .updates: model.updates[courseId]?.map(\.notificationId)
            case .plans: model.plans[courseId]?.map(\.planId)
            case .folder: model.resources[AppModel.folderKey(courseId: courseId, folderId: nil)]?.map(\.elementId)
            }
        }

        @MainActor func state(_ model: AppModel, courseId: Int = Self.courseId) -> CollectionState? {
            switch self {
            case .courses: model.coursesState
            case .tasks: model.tasksState
            case .updates: model.updatesState[courseId]
            case .plans: model.plansState[courseId]
            case .folder: model.resourcesState[AppModel.folderKey(courseId: courseId, folderId: nil)]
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
            let store = try #require(model.snapshots)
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
        }
    }

    @Test func refusedPartialReadShowsTheSavedCopyOnAnEmptyScreen() async throws {
        let partial = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1", partial.withLock({ $0 }) else { return nil }
            return .json(#"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#)
        }
        try await withSearchReadyModel(transport: transport) { model in
            let store = try #require(model.snapshots)
            let key = "bulletins-\(Kind.courseId)"
            await CollectionLoader(.bulletins(courseId: Kind.courseId)).refresh(using: model)
            let saved = try #require(await store.load(Bulletin.self, collection: key))
            try #require(!saved.records.isEmpty)

            // A screen whose refresh runs before anything is restored, such as a course refresh on a new loader.
            partial.withLock { $0 = true }
            let loader = CollectionLoader(.bulletins(courseId: Kind.courseId))
            await loader.refresh(using: model)

            #expect(loader.records == saved.records)
            #expect(loader.state.lastSuccess == saved.lastSuccess)
            #expect(loader.state.phase == .idle)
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
            let store = try #require(model.snapshots)
            let id = Kind.courseId
            let key = "topics-\(id)"
            await model.loadTopics(courseId: id, force: true)
            let before = try #require(await store.load(Topic.self, collection: key))
            try #require(before.coverage == .complete)
            try #require(!before.records.isEmpty)

            partial.withLock { $0 = true }
            await model.loadTopics(courseId: id, force: true)

            #expect(await store.load(Topic.self, collection: key)?.coverage == .complete)
            #expect(await store.load(Topic.self, collection: key)?.lastSuccess == before.lastSuccess)
            #expect(model.topics[id] == before.records)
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
            let store = try #require(model.snapshots)
            try await blockWrites(to: Kind.updates.key, in: store)

            await model.refreshUpdates(courseId: Kind.courseId)
            #expect(Kind.updates.shown(model) == [1])
            #expect(await Kind.updates.savedLastSuccess(store) == nil)

            await model.refreshUpdates(courseId: Kind.courseId)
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
            await model.refreshSearchIndexIfStale()
            try #require(model.searchIndexedAt != nil)
            func notes() async -> [SearchHit] {
                await model.search("Notes", scope: .course(11), kinds: [.material], fileExtension: nil)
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
            await model.refreshSearchIndexIfStale()
            let plans = await model.search("Week one", scope: .course(11), kinds: [.plan], fileExtension: nil)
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

            await model.refreshSearchIndexIfStale()

            #expect(model.searchCoverageIncomplete)
            #expect(model.searchIndexedAt == nil)
        }
    }

    @Test func searchCrawlWhosePlansIndexWriteFailsStaysIncomplete() async throws {
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model) { store in
                try await seedOnlyCourse(store)
                _ = try await store.searchDatabase()
                let snapshot = await store.fileURL(for: Kind.plans.key)
                let database = snapshot.deletingLastPathComponent().appendingPathComponent("search.sqlite")
                var db: OpaquePointer?
                let opened = sqlite3_open(database.path, &db)
                defer { sqlite3_close(db) }
                try #require(opened == SQLITE_OK)
                let trigger = """
                    CREATE TRIGGER reject_fixture_plans BEFORE INSERT ON search_records
                    WHEN NEW.collection = 'plans-11' BEGIN SELECT RAISE(ABORT, 'Fixture failure'); END;
                    """
                try #require(sqlite3_exec(db, trigger, nil, nil, nil) == SQLITE_OK)
            }
            await model.waitForSearchReadyForTesting()

            await model.refreshSearchIndexIfStale()

            #expect(await store.saved(.plans(courseId: Kind.courseId))?.coverage == .complete)
            #expect(model.searchIndexFailed)
            #expect(model.searchCoverageIncomplete)
            #expect(model.searchIndexedAt == nil)
        }
    }

    /// A folder a search crawl saved is the folder Materials shows: fresh, so opening it reads nothing,
    /// and saved by the same rules as a Materials read.
    @Test func folderSavedBySearchIsTheFolderMaterialsShows() async throws {
        let transport = specTransport { _ in nil }
        try await withSearchReadyModel(transport: transport) { model in
            let (store, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            await model.refreshSearchIndexIfStale()
            let reads = transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count
            try #require(reads > 0)
            let bySearch = try #require(await store.load(Resource.self, collection: Kind.folder.key))

            await Kind.folder.load(model)
            #expect(transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count == reads)
            #expect(Kind.folder.state(model)?.lastSuccess != nil)
            #expect(Kind.folder.shown(model)?.isEmpty == false)

            await model.refreshFolder(courseId: Kind.courseId, folderId: nil)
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

            await model.refreshSearchIndexIfStale()

            #expect(transport.requests.filter { $0.routeTemplate == Kind.folder.route }.count == reads)
            #expect(await store.saved(folder)?.lastSuccess == saved.lastSuccess)
            #expect(transport.requests.contains { $0.routeTemplate == "courses/{id}/folders/{id}/resources/v1" })
        }
    }

    @Test func cancellingFolderOrPlansLoadAfterFreshReadStillIndexesForSearch() async throws {
        try await withSearchReadyModel { model in
            let (store, _) = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            let courseId = Kind.courseId
            let folderKey = AppModel.folderKey(courseId: courseId, folderId: nil)

            let folderLoad = Task { await model.loadFolder(courseId: courseId, folderId: nil) }
            withObservationTracking {
                _ = model.resources[folderKey]
            } onChange: {
                folderLoad.cancel()
            }
            await folderLoad.value

            try #require(await store.saved(.folder(courseId: courseId, folderId: nil)) != nil)
            let folderHits = await model.search("Syllabus", scope: .course(courseId), kinds: [.material], fileExtension: nil)
            #expect(!folderHits.isEmpty)

            let plansLoad = Task { await model.loadPlans(courseId: courseId) }
            // The plans show twice: without their reading lists, then as read and saved.
            withObservationTracking {
                _ = model.plans[courseId]
            } onChange: {
                MainActor.assumeIsolated {
                    withObservationTracking { _ = model.plans[courseId] } onChange: { plansLoad.cancel() }
                }
            }
            await plansLoad.value

            try #require(await store.saved(.plans(courseId: courseId)) != nil)
            let planHits = await model.search("Week one", scope: .course(courseId), kinds: [.plan], fileExtension: nil)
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
            let store = try #require(model.snapshots)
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
            try #require(await model.indexFolder(PagedResult(items: old, isComplete: true), courseId: id,
                                                folderId: nil, context: nil, store: model.snapshots))
            transport.arm()
            let crawl = Task { await model.refreshSearchIndexIfStale() }
            await transport.gate.waitUntilStarted()
            #expect(await model.search("Original", scope: .course(id), kinds: [.material], fileExtension: nil).count == 1)
            #expect(await store.saved(folder)?.records == old)
            transport.gate.resume()
            await crawl.value

            let after = try #require(await store.saved(folder))
            #expect(after.coverage == .complete)
            switch answer {
            case .replaced:
                #expect(after.records.map(\.elementId) == [8])
                #expect(await model.search("Replacement", scope: .course(id), kinds: [.material], fileExtension: nil).count == 1)
            case .empty:
                #expect(after.records.isEmpty)
                #expect(await model.search("Original", scope: .course(id), kinds: [.material], fileExtension: nil).isEmpty)
            case .firstPageFails, .laterPageFails:
                #expect(after.records == old)
                #expect(after.lastSuccess == oldDate)
                #expect(model.searchCoverageIncomplete)
                #expect(await model.search("Original", scope: .course(id), kinds: [.material], fileExtension: nil).count == 1)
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
            let left = Task { await model.loadFolder(courseId: Kind.courseId, folderId: nil) }
            await transport.gate.waitUntilStarted()
            let stays = Task { await model.loadFolder(courseId: Kind.courseId, folderId: nil) }
            await waitUntil { model.folderReadWaiters[Kind.folder.key]?.count == 1 }
            try #require(model.folderReadWaiters[Kind.folder.key]?.count == 1, "the second screen never waited on the first")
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
            let crawl = Task { await model.refreshSearchIndexIfStale() }
            await transport.gate.waitUntilStarted()
            await model.installVerifiedIdentityForTesting(Person(personId: 2003))
            transport.gate.resume()
            await crawl.value
            let second = try #require(model.snapshots)
            let folder = SnapshotCollection.folder(courseId: Kind.courseId, folderId: nil)
            #expect(await first.saved(folder) == nil)
            #expect(await second.saved(folder) == nil)
            #expect(model.searchIndexedAt == nil)
        }
    }

    @Test func previousAccountsFolderCannotRetitleTheCurrentAccountsSearchDocument() async throws {
        try await withSearchReadyModel { model in
            let oldStore = try #require(model.snapshots)
            _ = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            let courseId = Kind.courseId
            await model.loadFolder(courseId: courseId, folderId: nil)
            let key = AppModel.folderKey(courseId: courseId, folderId: nil)
            let current = try #require(model.resources[key]?.first { $0.title == "Syllabus.pdf" })
            await model.download(current)
            await model.waitForDocumentSearchForTesting()
            let before = await model.search("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            try #require(before.first { $0.document != nil }?.title == current.title)

            var previous = current
            previous.title = "Previous account document"
            let indexed = await model.indexFolder(PagedResult(items: [previous], isComplete: true), courseId: courseId,
                                                   folderId: nil, context: nil, store: oldStore)
            #expect(!indexed)
            await model.waitForDocumentSearchForTesting()

            let after = await model.search("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            #expect(after.first { $0.document != nil }?.title == current.title)
        }
    }

    @Test func unchangedSearchGroupsDoNotAnnounceChanges() async throws {
        try await withSearchReadyModel { model in
            let store = try #require(model.snapshots)
            let groups = (0..<73).map { group in
                (0..<10).map { item in
                    SearchHit(id: "fixture-\(group)-\(item)", kind: .plan, title: "Week \(item)",
                              detail: String(repeating: "Seminar reading and exercises. ", count: 15))
                }
            }
            func refresh() async throws {
                for (number, hits) in groups.enumerated() {
                    let success = await model.indexSearchGroup("fixture-\(number)", hits: hits, complete: true, store: store)
                    try #require(success)
                }
            }
            try await refresh()
            let revision = model.searchRevision
            try await refresh()
            #expect(model.searchRevision == revision)
        }
    }

    @Test func alternatingFolderAndPlanEnrichKeepsSearchRevisionUnchanged() async throws {
        try await withSearchReadyModel { model in
            _ = try await switchToSeededAccount(model) { try await seedOnlyCourse($0) }
            await model.waitForSearchReadyForTesting()
            let courseId = Kind.courseId
            await model.loadFolder(courseId: courseId, folderId: nil)
            let key = AppModel.folderKey(courseId: courseId, folderId: nil)
            var folderResource = try #require(model.resources[key]?.first { $0.title == "Syllabus.pdf" })
            folderResource.courseId = courseId
            folderResource.path = "Course / Folder"
            folderResource.active = true
            folderResource.isTopicOrPlanFolder = false

            await model.download(folderResource)
            await model.waitForDocumentSearchForTesting()
            let asset = try #require(model.savedAssets[folderResource.id])

            model.queueDocumentSearch(asset, resource: folderResource)
            await model.waitForDocumentSearchForTesting()
            let revision = model.searchRevision

            let planResource = Resource(
                elementId: folderResource.elementId, elementType: folderResource.elementType,
                title: folderResource.title, courseId: courseId, url: folderResource.url
            )
            model.queueDocumentSearch(asset, resource: planResource)
            await model.waitForDocumentSearchForTesting()
            model.queueDocumentSearch(asset, resource: folderResource)
            await model.waitForDocumentSearchForTesting()
            #expect(model.searchRevision == revision)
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
            let store = try #require(model.snapshots)
            let key = "search-recent-threads"
            await model.refreshSearchIndexIfStale()
            let saved = try #require(await store.load(MessageThread.self, collection: key))
            try #require(saved.records.map(\.threadId) == [4])

            repeating.withLock { $0 = true }
            await model.changeSearchCoverage()

            #expect(model.searchCoverageIncomplete)
            #expect(transport.requests.filter { $0.routeTemplate == route }.map {
                $0.query.first { $0.name == "fromSortIndex" }?.value
            } == [nil, nil, "30"])
            #expect(await model.search("Example thread", scope: .everywhere, kinds: [.message], fileExtension: nil).count == 1)
            #expect(await store.load(MessageThread.self, collection: key)?.records == saved.records)
            let session = CollectionSession(model)
            #expect(await model.savedSearchThread(id: 4, session: session) == saved.records.first)
            #expect(await model.savedSearchThread(id: 3, session: session)?.threadId == 3)

            repeating.withLock { $0 = false }
            await model.changeSearchCoverage()
            #expect(await model.savedSearchThread(id: 3, session: session) == nil)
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
            let first = try #require(model.snapshots)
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
                case .courses: await model.refreshCourses()
                case .tasks: await model.refreshTasks()
                case .updates: await model.refreshUpdates(courseId: Kind.courseId)
                case .plans: await model.loadPlans(courseId: Kind.courseId, force: true)
                case .folder: await model.refreshFolder(courseId: Kind.courseId, folderId: nil)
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
                if kind == .updates { await model.refreshUpdates(courseId: Kind.courseId) } else { await kind.load(model) }
            }
            transport.arm()
            let left = Task { await read() }
            await transport.gate.waitUntilStarted()
            let stays = Task { await read() }
            @MainActor func waiting() -> Int? {
                (kind == .updates ? model.updatesReadWaiters : model.plansReadWaiters)[Kind.courseId]?.count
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

    /// A starred list read before the star was changed must not undo it.
    @Test func aStarredReadFromBeforeTheChangeIsDropped() async throws {
        let site = AnsweredThenHeldTransport(route: "courses/cards/starred/v1")
        try await withTestModel(transport: site) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            try #require(model.starredIds == [12])
            let course = try #require(model.courses.first { $0.courseId == 11 })

            site.arm()
            let before = Task { await model.refreshStarred() }
            await site.gate.waitUntilStarted()
            let toggle = Task { try await model.toggleActive(course) }
            await waitUntil { model.starredIds == [11, 12] }
            site.gate.resume()
            await before.value
            try await toggle.value
            #expect(model.starredIds == [11, 12])
            let saved = await model.snapshots?.saved(SnapshotCollection<StoredId>.starred)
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
            await model.refreshCourses()
            model.starredIds = [12]
            transport.arm()
            let crawl = Task { await model.refreshSearchIndexIfStale() }
            await transport.gate.waitUntilStarted()
            defaults.set(true, forKey: key)
            await model.changeSearchCoverage()
            transport.gate.resume()
            await crawl.value
            await waitUntil { !model.isIndexing && model.searchIndexedAt != nil }

            #expect(await model.snapshots?.saved(.plans(courseId: 11)) != nil)
            let hits = await model.search("Week one", scope: .course(11), kinds: [.plan], fileExtension: nil)
            #expect(!hits.isEmpty)
            #expect(model.searchIndexedAt != nil)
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
            await model.refreshCourses()
            await model.loadFolder(courseId: Kind.courseId, folderId: nil)
            var file = try #require(model.resources[Kind.folder.key]?.first { $0.title == "Syllabus.pdf" })
            file.courseId = Kind.courseId
            await model.download(file)
            await model.waitForDocumentSearchForTesting()
            func hits() async -> [SearchHit] {
                await model.search("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            }
            try #require(await hits().contains { $0.document != nil })

            isLost.withLock { $0 = true }
            await model.refreshCourses()
            try #require(model.courses.map(\.courseId) == [12])
            #expect(await hits().isEmpty)

            await model.loadSearchIndex()
            await model.waitForDocumentSearchForTesting()
            #expect(await hits().isEmpty)
            #expect(model.savedAssets[file.id] != nil)
        }
    }
}

/// The fixture app's routes, where one armed route waits for the test before it answers.
final class GatedTransport: ReadTransport, Sendable {
    let gate = SuspendedOperation()
    private let route: String
    private let armed = OSAllocatedUnfairLock(initialState: false)
    private let base: any ReadTransport

    init(route: String, fallback: any ReadTransport = FixtureTransport()) {
        self.route = route
        base = fallback
    }

    /// Holds the route's next read until `gate.resume()`.
    func arm() { armed.withLock { $0 = true } }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        let held = request.routeTemplate == route && armed.withLock { armed in
            defer { armed = false }
            return armed
        }
        if held { await gate.pause() }
        return try await base.send(request)
    }
}

/// The fixture app's routes, where the armed route's next answer is made at once but held until `gate.resume()`,
/// so it says what was true before anything the test does meanwhile.
final class AnsweredThenHeldTransport: WriteTransport, Sendable {
    let gate = SuspendedOperation()
    private let route: String
    private let armed = OSAllocatedUnfairLock(initialState: false)
    private let base = FixtureTransport()

    init(route: String) { self.route = route }

    func arm() { armed.withLock { $0 = true } }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        let held = request.routeTemplate == route && armed.withLock { armed in
            defer { armed = false }
            return armed
        }
        let answer = try await base.send(request)
        if held { await gate.pause() }
        return answer
    }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse { try await base.sendWrite(request) }
}
