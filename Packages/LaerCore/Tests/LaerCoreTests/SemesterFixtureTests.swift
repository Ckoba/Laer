import Foundation
import LaerFixtures
import Testing
@testable import LaerCore

/// The semester fixture is read through the same client as a real account.
struct SemesterFixtureTests {
    @Test(arguments: [SemesterFixtures.Phase.teaching, .exams])
    func everyPlanFileIsServedAndListedOnce(phase: SemesterFixtures.Phase) async throws {
        let semester = SemesterFixtures(phase: phase)
        let client = ItslearningClient(
            transport: FixtureWorld(FixtureResponses(semester: semester)), profileTimeZone: FixtureResponses.profileTimeZone)
        let courses = try await client.allCourses().items
        #expect(courses.count == 5)

        let now = Date()
        for course in courses where course.courseId != 35 {
            let plans = try await client.plans(courseId: course.courseId).items
            let ids = plans.flatMap { $0.elements ?? [] }.map(\.id)
            #expect(Set(ids).isSubset(of: Set(semester.files.keys)))
            #expect(Set(plans.map(\.planId)).count == plans.count)
            let upcoming = plans.contains { ($0.start ?? .distantPast) > now }
            #expect(upcoming == (phase == .teaching), "course \(course.courseId)")
        }
    }
}
