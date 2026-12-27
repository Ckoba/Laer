import Foundation
@testable import LaerFixtures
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
        var served: [Int] = []
        var planned: [Int] = []
        for course in courses {
            let found = try await client.searchResources(courseId: course.courseId, text: ".pdf").items
            #expect(found.allSatisfy { $0.title == semester.files[$0.elementId]?.name })
            served += found.map(\.elementId)
            let plans = try await client.plans(courseId: course.courseId).items
            let ids = plans.flatMap { $0.elements ?? [] }.map(\.id)
            planned += ids
            if course.courseId == 35 {
                #expect(plans.isEmpty)
                continue
            }
            #expect(Set(plans.map(\.planId)).count == plans.count)
            let upcoming = plans.contains { ($0.start ?? .distantPast) > now }
            #expect(upcoming == (phase == .teaching), "course \(course.courseId)")
        }
        #expect(served.sorted() == semester.files.keys.sorted())
        // These sit loose in their course, in no plan. A current course's first loose file is in its Course information.
        let loose = [329_002, 340_001, 340_002, 340_003, 340_004, 340_005, 340_006, 340_100, 340_101, 340_102, 350_001]
        #expect((planned + loose).sorted() == semester.files.keys.sorted())
    }
}

struct FixtureDateTests {
    /// Fixture days keep their wall clock when the clocks change between today and that day, or on it.
    @Test(arguments: ["2026-03-27", "2026-03-29", "2026-10-23", "2026-10-25"])
    func relativeDatesKeepTheirHourAcrossAClockChange(today: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let parts = today.split(separator: "-").compactMap { Int($0) }
        let now = try #require(calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)))
        for day in -3...5 {
            let date = FixtureResponses.relativeDate(days: day, hours: 9.75, now: now, calendar: calendar)
            let clock = calendar.dateComponents([.day, .hour, .minute], from: date)
            let expected = try #require(calendar.date(byAdding: .day, value: day, to: now))
            #expect(clock == DateComponents(day: calendar.component(.day, from: expected), hour: 9, minute: 45), "day \(day)")
        }
    }
}
