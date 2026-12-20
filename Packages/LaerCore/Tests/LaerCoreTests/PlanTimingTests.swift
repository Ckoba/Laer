import Foundation
import LaerFixtures
import Testing
@testable import LaerCore

@Suite struct PlanOrderTests {
    let now = date("2030-03-10T12:00:00Z")

    /// A room booked into the exams comes long after the last plan. A break, or a lecture whose plan is not
    /// posted yet, does not, and a course without dates never says that teaching ended.
    @Test func onlyALongGapAfterTheLastPlanMeansTeachingIsOver() async throws {
        let plans = try await planList([
            plan(1, start: "2030-03-01T10:00:00Z", stop: "2030-03-01T12:00:00Z"), plan(2, start: nil, stop: nil),
        ])
        func event(_ start: String) -> CalendarEvent { CalendarEvent(eventId: 9, title: "Lecture", fromDate: date(start)) }
        #expect(PlanOrder.isAfterTeaching(event("2030-03-25T10:00:00Z"), plans: plans))
        #expect(!PlanOrder.isAfterTeaching(event("2030-03-15T10:00:00Z"), plans: plans))
        #expect(!PlanOrder.isAfterTeaching(event("2030-02-01T10:00:00Z"), plans: plans))
        #expect(!PlanOrder.isAfterTeaching(event("2030-06-01T10:00:00Z"), plans: plans.filter { $0.planId == 2 }))
    }

    @Test(arguments: [
        ("Europe/Copenhagen", "2026-03-29", 23.0),
        ("America/New_York", "2026-11-01", 25.0),
        ("Asia/Kolkata", "2026-03-15", 24.0),
        ("Australia/Lord_Howe", "2026-10-04", 23.5),
    ])
    func planPlacementUsesTheProfileDay(timeZone: String, day: String, hours: Double) async throws {
        let calendar = scheduleCalendar(timeZone, firstWeekday: 2)
        let interval = try #require(calendar.dateInterval(of: .day, for: date("\(day)T12:00:00Z")))
        #expect(interval.duration == hours * 3600)
        let lectureStart = interval.start.addingTimeInterval(12 * 3600)
        let lectureEnd = lectureStart.addingTimeInterval(3600)
        let zone = calendar.timeZone
        let plans = try await FixturePlans.read([
            FixturePlans.plan(id: 1, start: nil, stop: nil, topic: (1, "Unit"), in: zone),
            FixturePlans.plan(id: 2, start: interval.start, stop: interval.end, topic: (1, "Unit"), in: zone),
            FixturePlans.plan(id: 3, start: nil, stop: interval.start, topic: (1, "Unit"), in: zone),
            FixturePlans.plan(id: 4, start: lectureStart.addingTimeInterval(-900), stop: lectureEnd, in: zone),
            FixturePlans.plan(id: 5, start: lectureStart.addingTimeInterval(900), stop: lectureEnd, in: zone),
            FixturePlans.plan(id: 6, start: lectureStart, stop: nil, in: zone),
            FixturePlans.plan(id: 7, start: nil, stop: nil, in: zone),
        ], courseId: 42, timeZone: zone)
        let sections = PlanOrder.sections(plans, now: lectureStart)
        #expect(sections.next?.planId == 2)
        #expect(sections.upcoming.map(\.planId) == [4, 6, 5])
        #expect(sections.previous.map(\.planId) == [3])
        #expect(sections.undated.map(\.planId) == [1, 7])

        let groups = try #require(PlanTopics.groups(plans, topics: [], excluding: 2, now: lectureEnd))
        #expect(groups.map { $0.plans.map(\.planId) } == [[3, 1], [4, 6, 5, 7]])
        #expect(groups.map(\.isCurrent) == [true, true])
        #expect(groups.map(\.containsExcludedPlan) == [true, false])

        let lecture = CalendarEvent(eventId: 1, fromDate: lectureStart, toDate: lectureEnd, courseId: 42)
        #expect(PlanOrder.plan(for: lecture, in: plans, calendar: calendar)?.planId == 6)
        let withoutExact = plans.filter { $0.planId != 6 }
        guard case .ambiguous = PlanOrder.match(for: lecture, in: withoutExact, calendar: calendar) else {
            Issue.record("The two timed overlaps should tie ahead of the whole-day plan")
            return
        }
        let wholeDayAndDateOnly = plans.filter { [1, 2, 3, 7].contains($0.planId) }
        #expect(PlanOrder.plan(for: lecture, in: wholeDayAndDateOnly, calendar: calendar)?.planId == 2)
    }

    @Test func nextIsTheCurrentOrSoonestLecture() async throws {
        let plans = try await readPlans([
            plan(1, start: "2030-01-01T10:00:00Z", stop: "2030-01-01T12:00:00Z"),
            plan(2, start: "2030-03-17T10:00:00Z", stop: "2030-03-17T12:00:00Z"),
            plan(3, start: "2030-03-10T11:00:00Z", stop: "2030-03-10T13:00:00Z"),
            plan(4, start: "2030-02-01T10:00:00Z", stop: "2030-02-01T12:00:00Z"),
            plan(5, start: nil, stop: nil),
        ])
        let sections = PlanOrder.sections((1...5).compactMap { plans[$0] }, now: now)
        #expect(sections.next?.planId == 3)
        #expect(sections.upcoming.map(\.planId) == [2])
        #expect(sections.previous.map(\.planId) == [4, 1])
        #expect(sections.undated.map(\.planId) == [5])
    }

    @Test func nextLecturesAcrossCoursesKeepTiesInCourseAndPlanOrder() async throws {
        let courses = [
            Course(courseId: 42, title: "First course"),
            Course(courseId: 43, title: "Second course"),
            Course(courseId: 44, title: "Unread course"),
        ]
        let plans = try await planList([
            plan(1, start: "2030-03-10T09:00:00Z", stop: "2030-03-10T10:00:00Z"),
            plan(2, start: nil, stop: nil),
            plan(3, start: nil, stop: "2030-03-10T14:00:00Z"),
            plan(4, start: "2030-03-10T14:00:00Z", stop: nil),
            plan(5, start: "2030-03-10T11:00:00Z", stop: "2030-03-10T12:00:00Z", course: 43),
            plan(6, start: "2030-03-10T14:00:00Z", stop: nil, course: 43),
            plan(7, start: "2030-03-10T08:00:00Z", stop: "2030-03-10T15:00:00Z", course: 45),
        ])
        let byCourse = Dictionary(grouping: plans) { $0.courseId ?? 0 }
        let next = PlanOrder.upcomingLectures(courses: courses, plansByCourse: byCourse, now: now, limit: 2)
        #expect(next.map(\.id) == [5, 3])
        #expect(next.map { $0.course.courseId } == [43, 42])
        #expect(next.map(\.start) == [date("2030-03-10T11:00:00Z"), date("2030-03-10T14:00:00Z")])
        #expect(PlanOrder.upcomingLectures(courses: courses, plansByCourse: byCourse, now: now, limit: 8).map(\.id) == [5, 3, 4, 6])
        #expect(PlanOrder.upcomingLectures(courses: courses, plansByCourse: byCourse, now: now, limit: 0).isEmpty)
    }

    @Test func matchesAPlanInTheSameCourseAndLocalDay() async throws {
        let read = try await readPlans([
            plan(
                10, start: "2030-03-11T00:00:00Z", stop: "2030-03-17T23:59:59Z",
                course: 42, title: "Week 11 overview", url: "https://example.itslearning.com/plans/10"
            ),
            plan(
                11, start: "2030-03-12T08:00:00Z", stop: "2030-03-12T10:00:00Z",
                course: 42, title: "Tuesday seminar", url: "https://example.itslearning.com/plans/11"
            ),
            plan(
                12, start: "2030-03-12T08:00:00Z", stop: "2030-03-12T09:00:00Z",
                course: 99, title: "Other course", url: "https://example.itslearning.com/plans/12"
            ),
            plan(13, start: "2030-03-12T00:00:00Z", stop: "9999-12-31T00:00:00Z", course: 42),
        ])
        let plans = [10, 11, 12, 13].compactMap { read[$0] }

        let tuesday = CalendarEvent(
            eventId: 1, title: "Seminar",
            fromDate: date("2030-03-12T08:15:00Z"), toDate: date("2030-03-12T09:45:00Z"), courseId: 42
        )
        #expect(PlanOrder.plan(for: tuesday, in: plans, calendar: utc)?.planId == 11)

        let thursday = CalendarEvent(
            eventId: 2, title: "Workshop",
            fromDate: date("2030-03-14T13:00:00Z"), toDate: date("2030-03-14T15:00:00Z"), courseId: 42
        )
        #expect(PlanOrder.plan(for: thursday, in: plans, calendar: utc)?.planId == 10)

        let outside = CalendarEvent(
            eventId: 3, title: "Next week lecture",
            fromDate: date("2030-03-19T08:15:00Z"), toDate: date("2030-03-19T09:45:00Z"), courseId: 42
        )
        #expect(PlanOrder.plan(for: outside, in: plans, calendar: utc) == nil)

        let noCourse = CalendarEvent(
            eventId: 4, title: "Open day",
            fromDate: date("2030-03-12T08:15:00Z"), toDate: date("2030-03-12T09:45:00Z"), courseId: nil
        )
        #expect(PlanOrder.plan(for: noCourse, in: plans, calendar: utc) == nil)
        #expect(PlanOrder.plan(for: noCourse, in: plans, courseId: 42, calendar: utc)?.planId == 11)
    }
    @Test func twoLecturesResolveToTheirOwnPlans() async throws {
        let first = CalendarEvent(eventId: 1, fromDate: date("2030-03-11T12:00:00Z"), courseId: 42)
        let second = CalendarEvent(eventId: 2, fromDate: date("2030-03-14T12:00:00Z"), courseId: 42)
        let read = try await readPlans([
            plan(18, start: "2030-03-11T00:00:00Z", stop: "2030-03-14T00:00:00Z", course: 42),
            plan(19, start: "2030-03-14T00:00:00Z", stop: nil, course: 42),
            plan(17, start: "2030-03-14T12:00:00Z", stop: nil, course: 99),
        ])
        let plans = [18, 19, 17].compactMap { read[$0] }
        #expect(PlanOrder.plan(for: first, in: plans, calendar: utc)?.planId == 18)
        #expect(PlanOrder.plan(for: second, in: plans, calendar: utc)?.planId == 19)
    }

    @Test func ranksSameDayPlansByTimeInTheLocalCalendar() async throws {
        var calendar = utc
        calendar.timeZone = TimeZone(secondsFromGMT: 2 * 3600)!
        let lecture = CalendarEvent(
            eventId: 1, fromDate: date("2030-03-13T23:00:00Z"), toDate: date("2030-03-14T00:00:00Z"), courseId: 42
        )
        let (dayOnly, overlapping, exact, nextDay) = (1, 2, 3, 4)
        let plans = try await readPlans([
            plan(dayOnly, start: "2030-03-13T22:00:00Z", stop: nil, course: 42),
            plan(overlapping, start: "2030-03-13T22:45:00Z", stop: "2030-03-14T00:00:00Z", course: 42),
            plan(exact, start: "2030-03-13T23:00:00Z", stop: nil, course: 42),
            plan(nextDay, start: "2030-03-14T23:00:00Z", stop: nil, course: 42),
        ])
        func match(_ ids: [Int]) -> Int? {
            PlanOrder.plan(for: lecture, in: ids.compactMap { plans[$0] }, calendar: calendar)?.planId
        }
        #expect(match([dayOnly, overlapping, exact, nextDay]) == 3)
        #expect(match([dayOnly, overlapping, nextDay]) == 2)
        #expect(match([dayOnly, nextDay]) == 1)
    }

    @Test(arguments: ["Europe/Copenhagen", "America/New_York"], [1, 2])
    func lecturePlanRankingAndTies(timeZone: String, firstWeekday: Int) async throws {
        let calendar = scheduleCalendar(timeZone, firstWeekday: firstWeekday)
        let lecture = CalendarEvent(
            eventId: 1, fromDate: date("2030-03-14T14:00:00Z"), toDate: date("2030-03-14T15:00:00Z"), courseId: 42
        )
        let (covering, unrelated, overlapping, exact, dateOnly, secondOverlap, secondDateOnly, later) = (1, 2, 3, 4, 5, 6, 7, 8)
        let dayStart = calendar.startOfDay(for: date("2030-03-14T14:00:00Z"))
        let plans = try await readPlans([
            plan(covering, start: "2030-03-11T12:00:00Z", stop: "2030-03-15T20:00:00Z", course: 42),
            plan(unrelated, start: "2030-03-14T19:00:00Z", stop: nil, course: 42),
            plan(overlapping, start: "2030-03-14T13:00:00Z", stop: "2030-03-14T14:30:00Z", course: 42),
            plan(exact, start: "2030-03-14T14:00:00Z", stop: nil, course: 42),
            plan(dateOnly, start: nil, stop: dayStart.ISO8601Format(), course: 42),
            plan(secondOverlap, start: "2030-03-14T14:15:00Z", stop: "2030-03-14T15:30:00Z", course: 42),
            plan(secondDateOnly, start: dayStart.ISO8601Format(), stop: nil, course: 42),
            plan(later, start: "2030-03-14T20:00:00Z", stop: nil, course: 42),
        ])

        func match(_ ids: [Int]) -> Int? {
            PlanOrder.plan(for: lecture, in: ids.compactMap { plans[$0] }, calendar: calendar)?.planId
        }

        #expect(match([covering, unrelated]) == 1)
        #expect(match([dateOnly, unrelated]) == 5)
        #expect(match([dateOnly, covering, unrelated]) == 1)
        #expect(match([dateOnly, covering, unrelated, overlapping]) == 3)
        #expect(match([dateOnly, covering, unrelated, overlapping, exact]) == 4)
        #expect(match([unrelated]) == 2)
        #expect(match([unrelated, later]) == nil)
        #expect(match([covering, overlapping, secondOverlap]) == nil)
        #expect(match([dateOnly, secondDateOnly]) == nil)
    }

    @Test func aTimedPlanOutranksWholeDayAndMultiDayPlans() async throws {
        let lecture = CalendarEvent(
            eventId: 1, fromDate: date("2030-03-14T14:00:00Z"), toDate: date("2030-03-14T15:00:00Z"), courseId: 42
        )
        let read = try await readPlans([
            plan(1, start: "2030-03-14T13:45:00Z", stop: "2030-03-14T15:00:00Z", course: 42),
            plan(2, start: "2030-03-14T00:00:00Z", stop: "2030-03-14T23:59:00Z", course: 42),
            plan(3, start: "2030-03-14T12:00:00Z", stop: "2030-03-15T18:00:00Z", course: 42),
        ])
        let timed = try #require(read[1])
        for id in [2, 3] {
            let broad = try #require(read[id])
            #expect(PlanOrder.plan(for: lecture, in: [broad, timed], calendar: utc)?.planId == timed.planId)
            #expect(PlanOrder.plan(for: lecture, in: [broad], calendar: utc)?.planId == broad.planId)
        }
    }

    @Test func aMultiDayPlanStartingWithTheLectureDoesNotOutrankItsTimedPlan() async throws {
        let lecture = CalendarEvent(
            eventId: 1, fromDate: date("2030-03-14T14:00:00Z"), toDate: date("2030-03-14T15:00:00Z"), courseId: 42
        )
        let read = try await readPlans([
            plan(1, start: "2030-03-14T13:45:00Z", stop: "2030-03-14T15:00:00Z", course: 42),
            plan(2, start: "2030-03-14T14:00:00Z", stop: "2030-03-14T15:00:00Z", course: 42),
            plan(3, start: "2030-03-14T14:00:00Z", stop: "2030-03-15T06:00:00Z", course: 42),
        ])
        let multiDay = try #require(read[3])
        for id in [1, 2] {
            let timed = try #require(read[id])
            #expect(PlanOrder.plan(for: lecture, in: [multiDay, timed], calendar: utc)?.planId == timed.planId)
        }
        #expect(PlanOrder.plan(for: lecture, in: [multiDay], calendar: utc)?.planId == multiDay.planId)
    }

}
