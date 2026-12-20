import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// The arrow keys and Return in a course's file lists.
@Suite(.serialized)
@MainActor
struct NewCourseFileListKeysTests {
    private static let outline: [NewCourseListItem] = [
        .init(id: "closed", kind: .folder(isOpen: false)),
        .init(id: "open", kind: .folder(isOpen: true)),
        .init(id: "inner", depth: 1, kind: .folder(isOpen: true)),
        .init(id: "deep", depth: 2),
        .init(id: "child", depth: 1),
        .init(id: "last"),
    ]

    @Test(arguments: [
        ("closed", .up, nil), ("closed", .down, .select("open")), ("last", .down, nil),
        ("closed", .right, .toggle("closed")), ("open", .right, .select("inner")), ("deep", .right, nil),
        ("open", .left, .toggle("open")), ("deep", .left, .select("inner")), ("child", .left, .select("open")),
        ("last", .left, nil), ("closed", .left, nil),
        // Nothing selected, or a row since filtered away: up and down begin at the start, the others wait.
        (nil, .down, .select("child")), ("gone", .up, .select("child")), (nil, .right, nil),
    ] as [(String?, MoveCommandDirection, NewCourseListStep?)])
    func arrowsMoveAsInAFinderList(current: String?, direction: MoveCommandDirection, expected: NewCourseListStep?) {
        #expect(NewCourseListStep.step(direction, from: current, in: Self.outline, start: "child") == expected)
    }

    /// The lines that say a folder is empty or still loading are not stops.
    @Test func resourcesStopOnlyAtFoldersAndFiles() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let root = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)])
            let folders = root.filter(\.isFolder)
            try #require(!folders.isEmpty && folders.count < root.count, "the fixture needs a folder and a file at the top")
            for children in [[:], Dictionary(uniqueKeysWithValues: folders.map { ($0.id, [Resource]()) })] {
                let rows = NewCourseOutline.rows(root: root, children: children, open: Set(folders.map(\.id)), query: "")
                let items = NewCourseResourcesView.items(rows)
                #expect(rows.count == root.count + folders.count)
                #expect(items.count == root.count)
                #expect(items.filter(\.isFolder).allSatisfy { $0.kind == .folder(isOpen: true) })
            }
        }
    }

    /// The keyboard's fill is on one row at a time, and on none while the list lacks the keyboard.
    @Test func onlyTheReachedRowIsMarkedAndOnlyWithTheKeyboard() {
        let cursor = NewCourseListCursor(topInset: 0)
        func marked() -> [String] { ["a", "b"].filter { cursor.mark(for: $0).isOn } }
        cursor.move(to: "a", reveals: false)
        #expect(marked().isEmpty, "a click filled a row as the keyboard does")
        cursor.isFocused = true
        #expect(marked() == ["a"])
        cursor.move(to: "b", reveals: true)
        #expect(marked() == ["b"])
        cursor.isFocused = false
        #expect(marked().isEmpty)
        #expect(cursor.current == "b")
    }
}
