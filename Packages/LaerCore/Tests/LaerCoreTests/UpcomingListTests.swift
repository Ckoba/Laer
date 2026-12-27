import Foundation
import Testing
@testable import LaerCore

private func task(_ id: Int, deadline: String?, course: Int? = 1, status: String? = nil) -> StudyTask {
    var parts = ["\"TaskId\":\(id)", "\"Title\":\"Task \(id)\""]
    if let status { parts.append("\"Status\":\"\(status)\"") }
    if let deadline { parts.append("\"Deadline\":\"\(deadline)\"") }
    if let course { parts.append("\"LocationId\":\(course)") }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = APIDate.Rule.macZone.decoding
    return try! decoder.decode(StudyTask.self, from: Data("{\(parts.joined(separator: ","))}".utf8))
}

@Suite struct UpcomingListTests {
    let now = date("2030-03-12T12:00:00Z")

    @Test func groupsByDeadlineForActiveCourses() {
        let sections = UpcomingList.sections([
            task(1, deadline: "2030-03-11T12:00:00Z"),
            task(2, deadline: "2030-03-12T18:00:00Z"),
            task(3, deadline: "2030-03-15T18:00:00Z"),
            task(4, deadline: "2030-04-15T18:00:00Z"),
            task(5, deadline: nil),
            task(6, deadline: "2030-03-12T18:00:00Z", course: 2),
        ], activeCourseIds: [1], now: now, calendar: utc)
        #expect(sections.overdue.map(\.taskId) == [1])
        #expect(sections.today.map(\.taskId) == [2])
        #expect(sections.thisWeek.map(\.taskId) == [3])
        #expect(sections.later.map(\.taskId) == [4])
        #expect(sections.noDeadline.map(\.taskId) == [5])
    }

    /// Finished work is neither overdue nor due: it stands apart, the newest deadline first.
    @Test(arguments: ["Completed", "done", "Submitted", "HandedIn"])
    func finishedTasksStandUnderDone(status: String) {
        let sections = UpcomingList.sections([
            task(1, deadline: "2030-03-10T12:00:00Z", status: status),
            task(2, deadline: "2030-03-12T18:00:00Z", status: status),
            task(3, deadline: nil, status: status),
            task(4, deadline: "2030-03-11T12:00:00Z", status: "InProgress"),
        ], activeCourseIds: [], now: now, calendar: utc)
        #expect(sections.overdue.map(\.taskId) == [4])
        #expect(sections.today.isEmpty)
        #expect(sections.noDeadline.isEmpty)
        #expect(sections.done.map(\.taskId) == [2, 1, 3])
    }

    @Test func thisWeekRollsOverOnSaturdayAtNoon() {
        var calendar = utc
        calendar.firstWeekday = 2
        let tasks = [
            task(1, deadline: "2030-03-17T18:00:00Z"),
            task(2, deadline: "2030-03-18T18:00:00Z"),
            task(3, deadline: "2030-03-25T00:00:00Z"),
        ]
        let before = UpcomingList.sections(
            tasks, activeCourseIds: [], now: date("2030-03-16T11:59:59Z"), calendar: calendar
        )
        let after = UpcomingList.sections(
            tasks, activeCourseIds: [], now: date("2030-03-16T12:00:00Z"), calendar: calendar
        )
        #expect(before.thisWeek.map(\.taskId) == [1])
        #expect(after.thisWeek.map(\.taskId) == [1, 2])
        #expect(after.later.map(\.taskId) == [3])
    }

    @Test func noActiveCoursesMeansNoFilter() {
        let sections = UpcomingList.sections([task(1, deadline: nil, course: 9)], activeCourseIds: [], now: now, calendar: utc)
        #expect(sections.noDeadline.count == 1)
    }
}
