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
