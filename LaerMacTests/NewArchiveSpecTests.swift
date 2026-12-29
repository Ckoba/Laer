import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewArchiveSpecTests {
    static func transport() -> RecordingTransport {
        specTransport { request in
            guard request.routeTemplate == "courses/v4" else { return nil }
            return .json(FixtureResponses.page(#"""
                {"CourseId":11,"Title":"Current course"},
                {"CourseId":12,"Title":"Circuit Design, Spring 2025. Lakeside","FriendlyName":"Circuits","CourseCode":"EL-205"},
                {"CourseId":13,"Title":"Robotics project"},
                {"CourseId":14,"Title":"Écologie, Automne 24"},
                {"CourseId":15,"Title":"Signal Analysis, Spring 2025. Riverside"},
                {"CourseId":16,"Title":"Fieldwork, Lab 2"}
                """#, count: 6))
        }
    }

    @Test func groupsArchivedCoursesAndSearchesFullTitlesCodesAndProjects() async throws {
        let transport = Self.transport()
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            model.courses.starred = [11]

            let archive = model.courses.archived
            let groups = NewArchiveGroup.matching(archive, query: " ")
            #expect(groups.map(\.title) == ["Spring 2025", "Automne 24", String(localized: "Projects and other courses")])
            #expect(groups.map { $0.courses.map(\.id) } == [[12, 15], [14], [13, 16]])
            #expect(NewArchiveGroup.matching(archive, query: "  ECOLOGIE ").first?.courses.map(\.id) == [14])
            #expect(NewArchiveGroup.matching(archive, query: "lakeside el-205").first?.courses.map(\.id) == [12])
            #expect(NewArchiveGroup.matching(archive, query: "project").first?.courses.map(\.id) == [13])
            #expect(NewArchiveGroup.matching(archive, query: "current").isEmpty)
            #expect(transport.writes.isEmpty)
        }
    }

    /// With nothing starred every course counts as active, but none has been made active, so choosing adds a star.
    @Test(arguments: [
        ([], "Make active"), ([12], "Make active"), ([11], "Remove from active"), ([11, 12, 13, 14, 15, 16], "Remove from active"),
    ] as [(Set<Int>, String)])
    func theMenuSaysWhatChoosingItDoes(starred: Set<Int>, title: String) async throws {
        try await withTestModel(transport: Self.transport()) { model in
            await model.courses.refresh()
            model.courses.starred = starred
            try await withHost(ActiveMenuItem(courseId: 11, action: WriteAction()) {}, model: model) { host in
                #expect(texts(in: host).contains(title), "\(texts(in: host))")
            }
        }
    }

    @Test func arrowsAndReturnOpenTheChosenArchiveResultWithoutStarringIt() async throws {
        let transport = Self.transport()
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            model.courses.starred = [11]
            model.navigation.isArchiveOpen = true
            try await withHost(NewArchivePopover(), model: model) { host in
                let field = try #require(host.views(NewHomeSearchField.Field.self).first)
                let delegate = try #require(field.delegate as? NewHomeSearchField.Coordinator)
                let editor = NSTextView()
                field.stringValue = "Spring"
                delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                try await host.layOut(5, every: 10)
                for _ in 0..<2 {
                    try #require(delegate.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
                }
                try #require(delegate.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
                #expect(model.selection == .course(15))
                #expect(!model.navigation.isArchiveOpen)
                #expect(transport.writes.isEmpty)
            }
        }
    }

    @Test func aRefusedChangeOfActiveCoursesIsSaid() async throws {
        let transport = RecordingTransport(
            writes: ["courses/{id}/toggleFavorite/v1": .json("{}", status: 503)], reads: Self.transport()
        )
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            model.courses.starred = [11]
            let failure = "The service had a problem."
            let writes = transport.writes.count
            try await withHost(NewArchivePopover(), model: model) { host in
                #expect(!texts(in: host).contains { $0.contains(failure) })
                let button = try #require(AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Make Circuits active" }, "\(texts(in: host))")
                #expect(button.accessibilityPerformPress?() == true)
                for _ in 0..<100 where !texts(in: host).contains(where: { $0.contains(failure) }) {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(texts(in: host).contains { $0.contains(failure) }, "It says nothing: \(texts(in: host))")
            }
            #expect(transport.writes.count == writes + 1, "One press, one write")
            #expect(model.courses.starred == [11])
        }
    }

    private func texts(in host: NSView) -> [String] {
        host.layoutSubtreeIfNeeded()
        return AccessibilityTree.texts(in: host)
    }

    private func withHost(_ view: some View, model: AppModel, _ body: (NSView) async throws -> Void) async throws {
        let host = NSHostingView(rootView: view.environment(model).environment(model.navigation).frame(width: 400, height: 500))
        let window = unshownWindow(host, 400, 500)
        defer { window.contentView = nil }
        try await host.layOut(5, every: 10)
        try await body(host)
    }
}
