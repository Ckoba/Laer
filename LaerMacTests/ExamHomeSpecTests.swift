import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// Home once teaching is over: the courses instead of a lecture, and a room that stays booked is no lecture.
@MainActor
struct ExamHomeSpecTests {
    private func withSemester(_ phase: SemesterFixtures.Phase, _ body: (AppModel) async throws -> Void) async throws {
        let transport = FixtureWorld(FixtureResponses(semester: SemesterFixtures(phase: phase)))
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            for course in model.activeCourses { await model.loadPlans(courseId: course.courseId) }
            try await body(model)
        }
    }

    private func booking(in model: AppModel, weeksAhead: Int) async throws -> CalendarEvent {
        let week = try #require(Calendar.current.date(byAdding: .day, value: 7 * weeksAhead, to: Date()))
        return try #require(await model.events(weekContaining: week).first { $0.eventId == 31_990 })
    }

    @Test func aRoomStillBookedInTheExamsIsAPlainBooking() async throws {
        try await withSemester(.exams) { model in
            #expect(model.upcomingLectures().isEmpty)
            #expect(NewHomeCourses.replacesLecture(plans: model.upcomingPlansState, weekIsRead: true))
            let booking = try await booking(in: model, weeksAhead: 1)
            #expect(model.isPlainBooking(booking, courseId: 31))
            // A course whose plans were never read can't say that teaching has ended.
            #expect(!model.isPlainBooking(booking, courseId: 35))
        }
    }

    @Test func anEntryWithoutAPlanDuringTeachingIsStillALecture() async throws {
        try await withSemester(.teaching) { model in
            #expect(!model.upcomingLectures().isEmpty)
            let booking = try await booking(in: model, weeksAhead: 1)
            #expect(!model.isPlainBooking(booking, courseId: 31))
        }
    }

    @Test func coursesWaitUntilNoLectureIsCertain() {
        let read = CollectionState(lastSuccess: .now)
        #expect(NewHomeCourses.replacesLecture(plans: read, weekIsRead: true))
        #expect(!NewHomeCourses.replacesLecture(plans: read, weekIsRead: false))
        #expect(!NewHomeCourses.replacesLecture(plans: CollectionState(phase: .loading), weekIsRead: true))
        #expect(!NewHomeCourses.replacesLecture(plans: CollectionState(phase: .failed("Offline")), weekIsRead: true))
        #expect(!NewHomeCourses.replacesLecture(plans: CollectionState(), weekIsRead: true))
    }
}
