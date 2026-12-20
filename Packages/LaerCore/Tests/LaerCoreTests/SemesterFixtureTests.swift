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

    /// Home tells posts from file and folder notices by the stream's own shapes.
    @Test func streamHasPostsAndNoticesInTheSiteShapes() async throws {
        let client = ItslearningClient(
            transport: FixtureWorld(FixtureResponses(semester: SemesterFixtures(phase: .teaching))),
            profileTimeZone: FixtureResponses.profileTimeZone)
        let updates = try await client.updates(courseId: 31)
        #expect(updates.contains { $0.lightBulletin?.text?.isEmpty == false })
        #expect(updates.contains { $0.elementType == "LearningToolElement" })
        #expect(updates.contains { $0.contentUrl?.contains("/Resources") == true && $0.lightBulletin == nil })
    }

    /// An opened conversation shows its own messages, not another fixture's.
    @Test func conversationsHoldOnlyTheirOwnMessages() async throws {
        let client = ItslearningClient(
            transport: FixtureWorld(FixtureResponses(semester: SemesterFixtures(phase: .exams))),
            profileTimeZone: FixtureResponses.profileTimeZone)
        let group = try await client.messages(threadId: 300)
        #expect(Set(group.messages.compactMap(\.createdByName)) == ["Robin Example", "Alex Example", "Kim Example"])
        #expect(!group.hasMore)
    }
}
