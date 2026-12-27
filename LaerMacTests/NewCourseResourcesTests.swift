import AppKit
import Foundation
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// The Resources tab kept as fresh, and as honest about what it could not read, as the site.
@MainActor
@Suite(.serialized)
struct NewCourseResourcesTests {
    private let courseId = NewCourseSnapshotFixtures.courseId

    private nonisolated static func listing(_ items: [(id: Int, title: String, folder: Bool)]) -> ReadResponse {
        let json = items.map {
            #"{"ElementId": \#($0.id), "ElementType": "\#($0.folder ? "Folder" : "LearningToolElement")", "Title": "\#($0.title)"}"#
        }
        return .json(#"{"Resources": \#(FixtureResponses.page(json.joined(separator: ","), count: json.count))}"#)
    }

    /// The course with one folder answered by `answer`; everything else as the snapshots show it.
    private func transport(folder: Int, _ answer: @escaping @Sendable () -> ReadResponse) -> RecordingTransport {
        RecordingTransport(fallback: NewCourseSnapshotFixtures.transport()) { request in
            guard request.routeTemplate == "courses/{id}/folders/{id}/resources/v1", request.path.contains("/\(folder)/") else { return nil }
            return answer()
        }
    }

    private func withResources(
        _ model: AppModel, open: Set<String> = [], query: String = "", _ body: (NSView) async throws -> Void
    ) async throws {
        await model.refreshCourses()
        let course = try #require(model.courses.first { $0.courseId == courseId })
        let suite = "LaerResources.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(defaults, suite: suite) }
        model.navigation.show(.course(courseId), tab: .materials)
        let size = CGSize(width: 900, height: 1400)
        let host = NSHostingView(rootView: NewCourseView(course: course, initialQuery: query, initialOpenFolders: open)
            .environment(model).environment(model.navigation).defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true }
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await body(host)
    }

    /// Waits for `text` to show, up to three seconds.
    private func expect(_ text: String, in host: NSView, _ place: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<150 {
            host.layoutSubtreeIfNeeded()
            if shows(text, in: host) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("“\(text)” never showed, but: \(AccessibilityTree.texts(in: host).joined(separator: " | "))", sourceLocation: place)
    }

    private func shows(_ text: String, in host: NSView) -> Bool {
        AccessibilityTree.texts(in: host).contains { $0.contains(text) }
    }

    @Test func keyboardNavigationCanTurnOnWithoutReactivatingResources() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            var enabled = false
            let course = Course(courseId: 11, title: "Example course", url: nil)
            let view = NewCourseResourcesView(course: course, account: model.accountKey, query: "", width: 700,
                                              keyboardAccess: { enabled })
                .environment(model).environment(model.navigation).frame(width: 700, height: 500)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await expect("Syllabus", in: host)
            try #require(!AccessibilityTree.texts(in: host).contains("Save"))
            enabled = true
            NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: NSApp)
            host.layoutSubtreeIfNeeded()
            #expect(AccessibilityTree.texts(in: host).contains("Save"))
        }
    }

    /// A folder left open all day is read again when the student comes back, like the list it is in.
    @Test func anOpenFolderIsReadAgainWhenItIsOld() async throws {
        let title = OSAllocatedUnfairLock(initialState: "Exercise sheet 1.pdf")
        let transport = transport(folder: 103) { Self.listing([(1031, title.withLock { $0 }, false)]) }
        try await withTestModel(transport: transport) { model in
            let store = try #require(model.snapshots)
            let old = [Resource(elementId: 1031, elementType: "LearningToolElement", title: "Exercise sheet 1.pdf", courseId: courseId)]
            try await store.save(old, collection: AppModel.folderKey(courseId: courseId, folderId: 103), coverage: .complete,
                                 checkpoint: nil, at: Date(timeIntervalSinceNow: -86_400))
            await model.restoreFolder(courseId: courseId, folderId: 103)
            title.withLock { $0 = "Exercise sheet 7.pdf" }
            try await withResources(model, open: ["Folder-103"]) { host in
                try await expect("Exercise sheet 7", in: host)
            }
        }
    }

    @Test func aFolderOpenedFromSearchIsOpenWhereItSits() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            try await withResources(model) { host in
                try await expect("Readings", in: host)
                openFolderFromSearch(model)
                try await expect("Olson 1965 excerpt", in: host)
            }
        }
    }

    /// The next thing opened from search has nothing to do with a folder opened before it.
    @Test func aFolderClosedAfterSearchStaysClosed() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            try await withResources(model) { host in
                try await expect("Readings", in: host)
                openFolderFromSearch(model)
                try await expect("Olson 1965 excerpt", in: host)
                let folder = try #require(AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains("States and power") == true
                })
                #expect(folder.accessibilityPerformPress?() == true)
                for _ in 0..<100 where shows("Olson 1965 excerpt", in: host) { try await Task.sleep(for: .milliseconds(10)) }
                try #require(!shows("Olson 1965 excerpt", in: host))
                model.navigation.openSearchResult(
                    SearchHit(id: "course", kind: .course, title: "Marine Ecology", courseId: courseId),
                    from: SearchSession().returnState(selecting: nil))
                for _ in 0..<25 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
                #expect(!shows("Olson 1965 excerpt", in: host))
            }
        }
    }

    /// By the sidebar or by Back, the course is drawn anew. The folder a search opened has no more say then than the person.
    @Test func foldersStayAsLeftUntilTheAccountChanges() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            @MainActor func press(_ title: String, in host: NSView) throws {
                let folder = try #require(AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains(title) == true
                })
                try #require(folder.accessibilityPerformPress?() == true)
            }
            try await withResources(model) { host in
                try await expect("Readings", in: host)
                openFolderFromSearch(model)
                try await expect("Olson 1965 excerpt", in: host)
                try press("Exercise sheets", in: host)
                try await expect("Exercise sheet 1", in: host)
                try press("States and power", in: host)
                for _ in 0..<100 where shows("Olson 1965 excerpt", in: host) { try await Task.sleep(for: .milliseconds(10)) }
            }
            model.navigation.show(.home)
            try await withResources(model) { host in
                try await expect("Exercise sheet 1", in: host)
                // Long enough for the folder that search opened to be opened again.
                for _ in 0..<25 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
                #expect(!shows("Olson 1965 excerpt", in: host))
            }
            #expect(model.navigation.openResourceFolders[courseId] != nil && model.navigation.openResourceFolders[12] == nil)
            await model.startIsolatedSession(person: Person(personId: 2002))
            #expect(model.navigation.openResourceFolders.isEmpty, "the next account sees which folders the last one opened")
        }
    }

    @Test func aFolderOpenedFromSearchShowsPastWhatWasTypedInTheCourse() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            try await withResources(model, query: "syllabus") { host in
                try await expect("Syllabus", in: host)
                openFolderFromSearch(model)
                try await expect("Olson 1965 excerpt", in: host)
            }
        }
    }

    private func openFolderFromSearch(_ model: AppModel) {
        let hit = SearchHit(id: "material-113", kind: .material, title: "States and power", courseId: courseId,
                            destination: .folder(courseId: courseId, folderId: 113, title: "States and power"))
        model.navigation.openSearchResult(hit, from: SearchSession().returnState(selecting: nil))
    }

    /// "No results" while a folder could not be read would send the student looking elsewhere for a file that is there.
    @Test func searchSaysWhichFoldersItCouldNotLookIn() async throws {
        let transport = transport(folder: 103) { .json("{}", status: 500) }
        try await withTestModel(transport: transport) { model in
            try await withResources(model, query: "photosynthesis") { host in
                try await expect("1 folder couldn’t be read", in: host)
            }
        }
    }

    /// Every folder that arrives used to send the search back to the one that failed.
    @Test func searchAsksForAnUnreadableFolderOnce() async throws {
        func reads(_ transport: RecordingTransport) -> Int { transport.requests.count { $0.path.contains("/folders/101/") } }
        // What one read costs, retries included.
        let single = transport(folder: 101) { .json("{}", status: 500) }
        try await withTestModel(transport: single) { model in
            await model.refreshCourses()
            await model.loadFolder(courseId: courseId, folderId: 101)
        }
        try #require(reads(single) > 0)
        let transport = transport(folder: 101) { .json("{}", status: 500) }
        try await withTestModel(transport: transport) { model in
            try await withResources(model, query: "photosynthesis") { host in
                try await expect("No results", in: host)
                #expect(model.resources[AppModel.folderKey(courseId: courseId, folderId: 114)] != nil)
                #expect(shows("1 folder couldn’t be read", in: host))
            }
        }
        #expect(reads(transport) == reads(single))
    }

    @Test func searchWaitsForTheFoldersInsideFoldersBeforeSayingNoResults() async throws {
        let base = RecordingTransport(fallback: NewCourseSnapshotFixtures.transport()) { request in
            switch request.routeTemplate {
            case "courses/{id}/resources/v1": Self.listing([(101, "Readings", true)])
            case "courses/{id}/folders/{id}/resources/v1":
                request.path.contains("/101/") ? Self.listing([(102, "Week 1", true)]) : Self.listing([(1021, "Photosynthesis.pdf", false)])
            default: nil
            }
        }
        let network = NetworkLoadTransport(base: base) { $0.path.contains("/folders/102/") }
        try await withTestModel(transport: network) { model in
            defer { network.releaseHeld() }
            try await withResources(model, query: "photosynthesis") { host in
                for _ in 0..<150 where network.heldCount == 0 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                }
                try #require(network.heldCount == 1)
                for _ in 0..<20 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(10))
                    #expect(!shows("No results", in: host), "a folder is still being read")
                }
                network.releaseHeld()
                try await expect("Photosynthesis", in: host)
                #expect(network.heldCount == 1, "the folder was asked for again")
            }
        }
    }

    /// Hidden items shown once, then none left: the next one hidden goes away as the first did.
    @Test func hidingAnItemAfterTheLastWasShownAgainHidesIt() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.refreshCourses()
            let course = try #require(model.courses.first { $0.courseId == courseId })
            await model.loadFolder(courseId: courseId, folderId: nil)
            let suite = "LaerResources.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { discardTestDefaults(defaults, suite: suite) }
            let key = CoursePreference.hiddenResources.key(courseId: courseId, account: nil)
            defaults.set(NewCourseHiddenResources.hiding("Folder-106", in: ""), forKey: key)
            let host = NSHostingView(rootView: NewCourseResourcesView(course: course, account: nil, query: "", width: 900)
                .environment(model).environment(model.navigation).defaultAppStorage(defaults)
                .transaction { $0.disablesAnimations = true })
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 1400), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await expect("Show hidden items (1)", in: host)
            try #require(!shows("Students’ files", in: host))
            let control = try #require(AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.resources.hidden" })
            try #require(control.accessibilityPerformPress?() == true)
            try await expect("Students’ files", in: host)
            defaults.set("", forKey: key)
            for _ in 0..<100 where shows("hidden items", in: host) { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
            try #require(!shows("hidden items", in: host))
            defaults.set(NewCourseHiddenResources.hiding("Folder-107", in: ""), forKey: key)
            try await expect("hidden items", in: host)
            #expect(!shows("Course information", in: host))
            #expect(shows("Show hidden items (1)", in: host))
        }
    }

    @Test func aPostsFilesOpenFromTheCoursesUpdates() async throws {
        let base = NewCourseSnapshotFixtures.transport()
        let transport = RecordingTransport(fallback: base) { request in
            switch request.routeTemplate {
            case "courses/{id}/bulletins/v1":
                .json(FixtureResponses.page(#"{"LightBulletinId": 501, "Text": "<p>The answers are attached.</p>", "ResourcesCount": 1, "PublishedBy": {"FullName": "Alex Example"}}"#, count: 1))
            case "courses/bulletins/{id}/elements/v1":
                .json(FixtureResponses.page(#"{"ElementId": 77, "ElementType": "LearningToolElement", "Title": "Answers week 9.pdf"}"#, count: 1))
            default: nil
            }
        }
        try await withTestModel(transport: transport) { model in
            try await withResources(model) { host in
                model.navigation.selectCourseTab(.updates, courseId: courseId)
                try await expect("The answers are attached", in: host)
                #expect(shows("1 file", in: host), "a closed post says it has a file")
                let post = try #require(AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains("The answers are attached") == true
                })
                #expect(post.accessibilityPerformPress?() == true)
                try await expect("Answers week 9", in: host)
            }
        }
    }

    @Test func searchFindsFilesPastAFolderTheStudentMayNotOpen() async throws {
        let transport = transport(folder: 101) { .json("{}", status: 403) }
        try await withTestModel(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            await model.refreshCourses()
            await model.refreshSearchIndexIfStale()
            let hits = await model.search("Hall Soskice", scope: .course(courseId), kinds: [.material], fileExtension: nil)
            #expect(hits.contains { $0.title == "Hall and Soskice 2001 introduction.pdf" })
        }
    }

    @Test func aDeletedPostLeavesSearch() async throws {
        let answer = OSAllocatedUnfairLock<ReadResponse?>(initialState: nil)
        let transport = RecordingTransport(fallback: NewCourseSnapshotFixtures.transport()) { request in
            request.routeTemplate == "courses/{id}/bulletins/v1" ? answer.withLock { $0 } : nil
        }
        try await withTestModel(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            @MainActor func found() async -> Int {
                await model.search("notebook", scope: .course(courseId), kinds: [.announcement], fileExtension: nil).count
            }
            try await withResources(model) { host in
                model.navigation.selectCourseTab(.updates, courseId: courseId)
                try await expect("field notebook", in: host)
            }
            for _ in 0..<100 { if await found() == 1 { break }; try await Task.sleep(for: .milliseconds(10)) }
            try #require(await found() == 1)
            // A read that stopped short of the post says nothing about it, and neither do posts from an earlier read.
            answer.withLock { $0 = .json(#"{"EntityArray":[],"Total":1,"CurrentPageIndex":1,"PageSize":100}"#) }
            let loader = CollectionLoader<Bulletin>(.bulletins(courseId: courseId))
            await loader.refresh(using: model)
            await model.indexBulletins([], courseId: courseId, complete: loader.hasReadAll, store: model.snapshots)
            #expect(await found() == 1)
            answer.withLock { $0 = .json(FixtureResponses.page("", count: 0)) }
            await loader.refresh(using: model)
            await model.indexBulletins(loader.records, courseId: courseId, complete: loader.hasReadAll, store: model.snapshots)
            #expect(await found() == 0)
        }
    }

    /// One the student may not open would otherwise keep the course from ever being "Offline ready".
    @Test(arguments: [(500, 1), (403, 0)])
    func aFolderThatCannotBeReadCostsOnlyItsOwnFiles(status: Int, unread: Int) async throws {
        let scope = OfflineFileScope(courseId: courseId)
        try await withTestModel(transport: transport(folder: 103) { .json("{}", status: status) }) { model in
            await model.refreshCourses()
            let plan = try await model.prepareOfflineFiles(scope)
            #expect(plan.files.contains { $0.title.hasPrefix("Krugman") } && !plan.files.contains { (1031...1036).contains($0.elementId) })
            #expect(plan.unread == unread)
        }
    }

    @Test func savingWithoutAConnectionSaysNothingWasRead() async throws {
        let scope = OfflineFileScope(courseId: courseId)
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport(.offline)) { model in
            await model.refreshCourses()
            await #expect(throws: (any Error).self) { try await model.prepareOfflineFiles(scope) }
        }
    }

    /// The sidebar saves a course whose Resources were not opened since Laer started.
    @Test func savingFromTheSidebarKeepsWhatEarlierSavesRecorded() async throws {
        let file = Resource(elementId: 3001, elementType: "LearningToolElement", title: "Notes.pdf", courseId: courseId)
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport(), fileFetcher: { try await Self.pdf($0, $1) }) { model in
            let folder = OfflineFileScope(courseId: courseId, folderId: 113), course = OfflineFileScope(courseId: courseId)
            let store = try #require(model.snapshots)
            try await store.save([OfflineFileSaves.Record(id: folder, keys: [file.id])], collection: "offline-files-\(courseId)",
                                 coverage: .complete, checkpoint: nil, at: Date())
            let host = NSHostingView(rootView: OfflineFilesPreview(scope: course) {}.environment(model))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await expect("Save course", in: host)
            await waitUntil { host.layoutSubtreeIfNeeded(); return model.offlineFileSaves.record(for: folder) != nil }
            #expect(model.offlineFileSaves.record(for: folder) != nil, "saving now would drop the folder's record")
            #expect(model.offlineFileSaves.progress == nil, "nothing is saved before Save")
        }
    }

    @Test func aFilePostedAfterASaveIsNotCalledOfflineReady() async throws {
        let count = OSAllocatedUnfairLock(initialState: 1)
        let transport = transport(folder: 103) {
            Self.listing((1...count.withLock { $0 }).map { (1030 + $0, "Exercise sheet \($0).pdf", false) })
        }
        try await withTestModel(transport: transport, fileFetcher: Self.pdf) { model in
            await model.refreshCourses()
            let saves = model.offlineFileSaves
            let scope = OfflineFileScope(courseId: courseId, folderId: 103)
            await model.loadFolder(courseId: courseId, folderId: 103)
            await saves.start(try await model.prepareOfflineFiles(scope), using: model)?.value
            try #require(saves.record(for: scope)?.isReady(with: saves.savedCopies(for: scope, using: model)) == true)
            #expect(!saves.hasNewFiles(in: scope, using: model))
            count.withLock { $0 = 2 }
            await model.refreshFolder(courseId: courseId, folderId: 103)
            #expect(saves.hasNewFiles(in: scope, using: model))
        }
    }

    @Test func aFilePostedInUpdatesAfterASaveIsNotCalledOfflineReady() async throws {
        let isPosted = OSAllocatedUnfairLock(initialState: false)
        let transport = RecordingTransport(fallback: NewCourseSnapshotFixtures.transport()) { request in
            guard isPosted.withLock({ $0 }), request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            return .json(FixtureResponses.page(#"{"LightBulletinId": 503, "Text": "<p>The answers are attached.</p>", "ResourcesCount": 1}"#, count: 1))
        }
        try await withTestModel(transport: transport, fileFetcher: Self.pdf) { model in
            await model.refreshCourses()
            let saves = model.offlineFileSaves
            let scope = OfflineFileScope(courseId: courseId)
            await saves.start(try await model.prepareOfflineFiles(scope), using: model)?.value
            await saves.restore(courseId: courseId, using: model)
            try #require(!saves.hasNewFiles(in: scope, using: model))
            isPosted.withLock { $0 = true }
            await CollectionLoader<Bulletin>(.bulletins(courseId: courseId)).refresh(using: model)
            await saves.restore(courseId: courseId, using: model)
            #expect(saves.hasNewFiles(in: scope, using: model))
        }
    }

    @Test func aFileDeletedInFinderNoLongerCountsTowardsOfflineReady() async throws {
        try await withTestModel(fileFetcher: Self.pdf) { model in
            let files = (1...40).map {
                Resource(elementId: 2000 + $0, elementType: "LearningToolElement", title: "Handout \($0).pdf", courseId: courseId)
            }
            let scope = OfflineFileScope(courseId: courseId)
            let saves = model.offlineFileSaves
            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: files,
                                       canSave: model.canSaveOffline)
            await saves.start(plan, using: model)?.value
            let copies = saves.savedCopies(for: scope, using: model)
            let record = try #require(saves.record(for: scope))
            try #require(record.isReady(with: copies))
            let url = try #require(model.downloads?.fileURLIfPresent(for: copies[0]))
            try FileManager.default.removeItem(at: url)
            #expect(saves.savedCopies(for: scope, using: model) == Array(copies.dropFirst()))
        }
    }

    @Test(.serializedCourseRenders) func savingACourseDoesNotRescanAllSavedCopiesPerFile() async throws {
        let count = 40
        let files = (1...count).map {
            Resource(elementId: 2000 + $0, elementType: "LearningToolElement", title: "Handout \($0).pdf", courseId: courseId)
        }
        let scope = OfflineFileScope(courseId: courseId)
        let siblingScope = OfflineFileScope(courseId: courseId, folderId: 999)
        var layoutHost: NSHostingView<AnyView>?
        try await withTestModel(fileFetcher: { resource, preview in
            await MainActor.run { layoutHost?.layoutSubtreeIfNeeded() }
            return try await Self.pdf(resource, preview)
        }) { model in
            let host = NSHostingView(rootView: AnyView(HStack {
                OfflineFilesControl(scope: scope)
                OfflineFilesControl(scope: siblingScope)
            }
            .environment(model)
            .frame(width: 480, height: 60)))
            layoutHost = host
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 60),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer {
                layoutHost = nil
                window.contentView = nil
            }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()

            NewCourseRenders.reset()
            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: files,
                                       canSave: model.canSaveOffline)
            let task = try #require(model.offlineFileSaves.start(plan, using: model))
            await task.value
            try await expect("Offline ready", in: host)

            let copyChecks = NewCourseRenders.counts[.offlineCopyCheck] ?? 0
            let controlBodies = NewCourseRenders.counts[.offlineControl] ?? 0
            #expect(copyChecks <= count * 3, "\(copyChecks) saved-copy checks while saving \(count) files")
            #expect(controlBodies <= 6, "\(controlBodies) OfflineFilesControl body evaluations while saving \(count) files")
        }
    }

    @Test func removingASavedFileDropsProgressWhileTheNextDownloadIsPending() async throws {
        let first = Resource(elementId: 3001, elementType: "LearningToolElement", title: "First.pdf", courseId: courseId)
        let second = Resource(elementId: 3002, elementType: "LearningToolElement", title: "Second.pdf", courseId: courseId)
        let paused = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        try await withTestModel(fileFetcher: { resource, preview in
            if resource.id == second.id {
                await withCheckedContinuation { continuation in paused.withLock { $0 = continuation } }
            }
            return try await Self.pdf(resource, preview)
        }) { model in
            let saves = model.offlineFileSaves
            let scope = OfflineFileScope(courseId: courseId)
            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: [first, second],
                                       canSave: model.canSaveOffline)
            let task = try #require(saves.start(plan, using: model))
            await waitUntil { paused.withLock { $0 != nil } && saves.progressSavedCount == 1 }
            let resume = try #require(paused.withLock { $0 })
            #expect(saves.progressSavedCount == 1)
            await model.removeSavedFile(first)
            #expect(model.localFileURL(for: first.id) == nil)
            await waitUntil { saves.progressSavedCount == 0 }
            #expect(saves.progressSavedCount == 0)
            resume.resume()
            await task.value
            #expect(saves.incomplete.contains(scope))
            #expect(saves.savedCopies(for: scope, using: model).map(\.id) == [second.id])
        }
    }

    /// The count follows files saved on their own and deleted in Finder, and rests while a download stalls.
    @Test(.serializedCourseRenders) func progressFollowsFilesSavedAndDeletedOutsideTheSave() async throws {
        let files = (1...5).map {
            Resource(elementId: 3100 + $0, elementType: "LearningToolElement", title: "Part \($0).pdf", courseId: courseId)
        }
        let stalls = [files[2].id, files[4].id]
        let paused = OSAllocatedUnfairLock<[String: CheckedContinuation<Void, Never>]>(initialState: [:])
        try await withTestModel(fileFetcher: { resource, preview in
            if stalls.contains(resource.id) {
                await withCheckedContinuation { continuation in paused.withLock { $0[resource.id] = continuation } }
            }
            return try await Self.pdf(resource, preview)
        }) { model in
            let saves = model.offlineFileSaves
            let plan = OfflineFilePlan(scope: OfflineFileScope(courseId: courseId), session: CollectionSession(model),
                                       candidates: files, canSave: model.canSaveOffline)
            NewCourseRenders.reset()
            let task = try #require(saves.start(plan, using: model))
            await waitUntil { paused.withLock { $0[stalls[0]] != nil } && saves.progressSavedCount == 2 }
            #expect(saves.progressSavedCount == 2)

            // A change just before the stall can still bring one more count. A timer would bring several.
            let counted = NewCourseRenders.counts[.offlineCount] ?? 0
            try await Task.sleep(for: OfflineFileSaves.countInterval * 4)
            #expect((NewCourseRenders.counts[.offlineCount] ?? 0) <= counted + 1, "a stalled download keeps counting files")

            await model.download(files[3])
            await waitUntil { saves.progressSavedCount == 3 }
            #expect(saves.progressSavedCount == 3, "a file saved on its own counts before the save reaches it")

            for file in files.prefix(2) {
                try FileManager.default.removeItem(at: #require(model.localFileURL(for: file.id)))
            }
            paused.withLock { $0.removeValue(forKey: stalls[0]) }?.resume()
            await waitUntil { paused.withLock { $0[stalls[1]] != nil } && saves.progressSavedCount == 2 }
            #expect(saves.progressSavedCount == 2, "files deleted in Finder leave the count when the next file arrives")
            paused.withLock { $0.removeValue(forKey: stalls[1]) }?.resume()
            await task.value
        }
    }

    @Test func offlineSaveProgressCountsAlreadySavedAutoPrefetchedFailedAndCancelledFiles() async throws {
        let files = (1...5).map {
            Resource(elementId: 3000 + $0, elementType: "LearningToolElement", title: "Notes \($0).pdf", courseId: courseId)
        }
        let scope = OfflineFileScope(courseId: courseId)
        let failIds = OSAllocatedUnfairLock(initialState: Set([files[2].id]))
        let pauseId = OSAllocatedUnfairLock<String?>(initialState: files[4].id)
        let paused = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
        let waiting = OSAllocatedUnfairLock(initialState: false)

        try await withTestModel(fileFetcher: { resource, preview in
            if failIds.withLock({ $0.contains(resource.id) }) {
                throw DownloadError.invalidResponse
            }
            if pauseId.withLock({ $0 == resource.id }) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        paused.withLock { $0 = continuation }
                        waiting.withLock { $0 = true }
                    }
                } onCancel: {
                    let continuation = paused.withLock { let value = $0; $0 = nil; return value }
                    continuation?.resume(throwing: CancellationError())
                }
            }
            return try await Self.pdf(resource, preview)
        }) { model in
            // Empty plan does not start a transfer.
            let emptyPlan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: [],
                                            canSave: model.canSaveOffline)
            #expect(model.offlineFileSaves.start(emptyPlan, using: model) == nil)
            #expect(model.offlineFileSaves.progress == nil)
            #expect(model.offlineFileSaves.progressSavedCount == 0)

            // File 1 is already explicitly saved; file 2 is auto-prefetched only.
            await model.download(files[0])
            await model.download(files[1], isAutoPrefetched: true)
            try #require(model.savedAssets[files[0].id]?.isAutoPrefetched == false)
            try #require(model.savedAssets[files[1].id]?.isAutoPrefetched == true)

            let host = NSHostingView(rootView: OfflineFilesControl(scope: scope)
                .environment(model)
                .frame(width: 260, height: 48))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 260, height: 48),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }

            let plan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: files,
                                       canSave: model.canSaveOffline)
            let task = try #require(model.offlineFileSaves.start(plan, using: model))
            #expect(model.offlineFileSaves.progressSavedCount == 1)

            await waitUntil { waiting.withLock { $0 } }
            // File 1 (existing) + File 2 (upgraded from auto-prefetched) + File 4 (downloaded) = 3; File 3 failed.
            try await expect("3 / 5", in: host)
            #expect(model.offlineFileSaves.progressSavedCount == 3)

            // Release file 5 to finish the partial save.
            paused.withLock { let value = $0; $0 = nil; return value }?.resume()
            await task.value
            #expect(model.offlineFileSaves.progress == nil)
            #expect(model.offlineFileSaves.progressSavedCount == 0)
            #expect(model.offlineFileSaves.incomplete.contains(scope))
            #expect(model.offlineFileSaves.savedCopies(for: scope, using: model).count == 4)

            // Remove one saved copy externally on disk; saving again starts at 3 and can be cancelled cleanly.
            let removedURL = try #require(model.localFileURL(for: files[0].id))
            try FileManager.default.removeItem(at: removedURL)
            #expect(model.offlineFileSaves.record(for: scope)?.isReady(
                with: model.offlineFileSaves.savedCopies(for: scope, using: model)
            ) == false)

            failIds.withLock { $0 = [] }
            waiting.withLock { $0 = false }
            pauseId.withLock { $0 = files[2].id }
            let cancelPlan = OfflineFilePlan(scope: scope, session: CollectionSession(model), candidates: files,
                                             canSave: model.canSaveOffline)
            let cancelTask = try #require(model.offlineFileSaves.start(cancelPlan, using: model))
            #expect(model.offlineFileSaves.progressSavedCount == 3)

            await waitUntil { waiting.withLock { $0 } }
            // File 1 was re-downloaded before pausing on file 3 -> 4 saved.
            try await expect("4 / 5", in: host)
            #expect(model.offlineFileSaves.progressSavedCount == 4)

            model.offlineFileSaves.stop(scope)
            await cancelTask.value
            #expect(model.offlineFileSaves.progress == nil)
            #expect(model.offlineFileSaves.progressSavedCount == 0)
            #expect(!model.offlineFileSaves.incomplete.contains(scope))
            #expect(model.offlineFileSaves.savedCopies(for: scope, using: model).count == 4)
        }
    }

    private static func pdf(_ resource: Resource, _: FileAcquirer.PDFPageReady?) async throws -> FileAcquirer.Staged {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FixtureFiles.pdf(title: resource.title).write(to: file)
        return .init(file: file, suggestedName: resource.title, contentType: "application/pdf")
    }

    @Test(arguments: [("okonomi", "Økonomi 2.pdf"), ("laeseplan", "Læseplan.pdf"), ("Økonomi", "Okonomi.pdf"), ("strasse", "Straße.pdf")])
    func nordicLettersAreFoundByTheirPlainOnes(query: String, title: String) {
        #expect(NewCourseText.matches(title, words: NewCourseText.words(query)))
    }
}
