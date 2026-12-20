import Foundation
import LaerCore
import Testing
@testable import Laer

/// Resources shows everything the site lists. The person hides top-level items themselves; that choice is
/// kept on this Mac, per course, and writes nothing to the site.
@MainActor @Suite struct NewCourseHiddenResourcesSpecTests {
    private let courseId = NewCourseSnapshotFixtures.courseId

    private func defaults() throws -> (store: UserDefaults, suite: String) {
        let made = try makeTestDefaults("LaerSpec")
        return (made.defaults, made.suite)
    }

    private func titles(_ model: AppModel, hidden: Set<String> = [], reveal: Bool = false, query: String = "") -> [String?] {
        let root = model.resources[AppModel.folderKey(courseId: courseId, folderId: nil)] ?? []
        return NewCourseOutline.rows(
            root: root, children: [:], open: [], query: query, hidden: hidden, revealHidden: reveal
        ).map { $0.resource?.title }
    }

    @Test func everyTopLevelItemIsShownByDefaultWhateverItsName() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.loadFolder(courseId: courseId, folderId: nil)
            let shown = titles(model)
            #expect(shown.contains("Students’ files"))
            #expect(shown.contains("Course information"))
        }
        // Names in another language are shown the same way; nothing is recognised by its words.
        let root = [
            Resource(elementId: 1, elementType: "Folder", title: "Studerendes filer", courseId: 1),
            Resource(elementId: 2, elementType: "Folder", title: "Kursusinformation", courseId: 1),
            Resource(elementId: 3, elementType: "LearningToolElement", title: "Kursusbeskrivelse", courseId: 1),
        ]
        let rows = NewCourseOutline.rows(root: root, children: [:], open: [], query: "")
        #expect(rows.map { $0.resource?.title } == ["Studerendes filer", "Kursusinformation", "Kursusbeskrivelse"])
    }

    @Test func aHiddenItemLeavesTheListAndNothingElseDoes() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.loadFolder(courseId: courseId, folderId: nil)
            let all = titles(model)
            let hidden: Set<String> = ["Folder-106"]
            let shown = titles(model, hidden: hidden)
            #expect(!shown.contains("Students’ files"))
            #expect(shown == all.filter { $0 != "Students’ files" })
        }
    }

    @Test func hidingIsKeptPerCourseAndSurvivesReload() throws {
        let (store, suite) = try defaults()
        defer { discardTestDefaults(store, suite: suite) }
        let key = NewCourseHiddenResources.key(courseId: 31)
        store.set(NewCourseHiddenResources.hiding("Folder-106", in: store.string(forKey: key) ?? ""), forKey: key)
        let again = NewCourseHiddenResources.hiding("Folder-107", in: store.string(forKey: key) ?? "")
        store.set(again, forKey: key)
        // A fresh read, as after a relaunch or a reload of the course.
        #expect(NewCourseHiddenResources.ids(courseId: 31, defaults: store) == ["Folder-106", "Folder-107"])
        // Another course is untouched.
        #expect(NewCourseHiddenResources.ids(courseId: 32, defaults: store).isEmpty)
        #expect(!key.contains("."))
    }

    @Test func showingAnItemAgainRestoresIt() async throws {
        let (store, suite) = try defaults()
        defer { discardTestDefaults(store, suite: suite) }
        let key = NewCourseHiddenResources.key(courseId: courseId)
        store.set(NewCourseHiddenResources.hiding("Folder-106", in: ""), forKey: key)
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.loadFolder(courseId: courseId, folderId: nil)
            let hidden = NewCourseHiddenResources.ids(courseId: courseId, defaults: store)
            #expect(!titles(model, hidden: hidden).contains("Students’ files"))
            store.set(NewCourseHiddenResources.showing("Folder-106", in: store.string(forKey: key) ?? ""), forKey: key)
            let after = NewCourseHiddenResources.ids(courseId: courseId, defaults: store)
            #expect(after.isEmpty)
            #expect(titles(model, hidden: after).contains("Students’ files"))
        }
    }

    @Test func hiddenItemsCanBeRevealedAndAreCountedOnlyWhileTheyExist() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.loadFolder(courseId: courseId, folderId: nil)
            let root = model.resources[AppModel.folderKey(courseId: courseId, folderId: nil)] ?? []
            // "Gone-1" names an item the site no longer lists.
            let hidden: Set<String> = ["Folder-106", "Folder-107", "Gone-1"]
            #expect(NewCourseOutline.hiddenCount(root: root, hidden: hidden) == 2)
            let revealed = NewCourseOutline.rows(root: root, children: [:], open: [], query: "", hidden: hidden, revealHidden: true)
            #expect(revealed.map { $0.resource?.title } == titles(model))
            #expect(revealed.filter(\.isHiddenByPerson).map { $0.resource?.title } == ["Students’ files", "Course information"])
        }
    }

    @Test func hiddenItemsAreLeftOutOfSearchEvenWhenRevealed() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.loadFolder(courseId: courseId, folderId: nil)
            #expect(titles(model, query: "students") == ["Students’ files"])
            #expect(titles(model, hidden: ["Folder-106"], query: "students").isEmpty)
            #expect(titles(model, hidden: ["Folder-106"], reveal: true, query: "students").isEmpty)
        }
    }

    @Test func aHiddenFolderHoldingAMatchIsNotOpenedBySearch() {
        let folder = Resource(elementId: 1, elementType: "Folder", title: "Archive", courseId: 1)
        let file = Resource(elementId: 2, elementType: "LearningToolElement", title: "Needle.pdf", courseId: 1)
        let found = NewCourseOutline.rows(root: [folder], children: [folder.id: [file]], open: [], query: "needle")
        #expect(found.map { $0.resource?.title } == ["Archive", "Needle.pdf"])
        let hidden = NewCourseOutline.rows(root: [folder], children: [folder.id: [file]], open: [], query: "needle", hidden: [folder.id])
        #expect(hidden.isEmpty)
    }

    @Test func onlyTopLevelItemsCanBeHidden() {
        let nested = Resource(elementId: 2, elementType: "Folder", title: "Notes", courseId: 1)
        let top = Resource(elementId: 1, elementType: "Folder", title: "Readings", courseId: 1)
        let rows = NewCourseOutline.rows(
            root: [top], children: [top.id: [nested]], open: [top.id], query: "", hidden: [nested.id]
        )
        #expect(rows.map { $0.resource?.title } == ["Readings", "Notes"])
    }
}
