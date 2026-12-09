import Foundation
import LaerFixtures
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
            await model.refreshCourses()
            model.starredIds = [11]

            let archive = model.archivedCourses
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
}
